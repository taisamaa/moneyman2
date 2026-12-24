"""S&P 500, Dow and Nasdaq daily closes to compare a portfolio against (v0.11.1).

Source: the Federal Reserve Bank of St. Louis' FRED, which republishes the three indexes as the series SP500, DJIA and NASDAQCOM and
serves them as a public CSV that needs no API key (the same source and approach as the mortgage rates). Things the app must say, because
they decide how the numbers may be read:

* these are **price indexes**: dividends are not included, so a portfolio that reinvests dividends will look a little better against them;
* FRED carries about ten years of the S&P 500; this service keeps five, which is more than a portfolio chart here needs;
* "Nasdaq" is the **Nasdaq Composite**, not the Nasdaq-100;
* the data runs one trading day behind.

Only closes are kept, cached in instance_settings (key `market_indices`) so the chart works offline and FRED is asked at most a few times
a day. If FRED cannot be reached the last good values are returned (marked stale); with none cached the response has no series and the app
says so. We never invent a number.
"""
import csv
import io
import json
import logging
import urllib.request
from datetime import date, datetime, timedelta, timezone
from typing import Dict, List, Optional

from sqlalchemy.orm import Session

from services import instance_settings_service

log = logging.getLogger(__name__)

CACHE_KEY = "market_indices"
SERIES = {
    "sp500": {"fred_id": "SP500", "name": "S&P 500"},
    "dow": {"fred_id": "DJIA", "name": "Dow Jones Industrial Average"},
    "nasdaq": {"fred_id": "NASDAQCOM", "name": "Nasdaq Composite"},
}
URL = "https://fred.stlouisfed.org/graph/fredgraph.csv?id={series}&cosd={start}"
SOURCE = "Federal Reserve Bank of St. Louis (FRED): SP500, DJIA, NASDAQCOM"
NOTES = [
    "Price indexes: dividends are not included.",
    "Closing values, one trading day behind.",
    "Nasdaq is the Nasdaq Composite.",
]
KEEP_YEARS = 5
REFRESH_AFTER = timedelta(hours=6)    # how old the cache may get before FRED is asked again
RETRY_AFTER = timedelta(hours=1)      # after a failed attempt, wait this long before trying again
STALE_AFTER = timedelta(days=5)       # past this the data is shown as out of date (a long weekend plus a missed refresh)
TIMEOUT_SECONDS = 8


def _fetch_csv(series: str, start: date) -> str:
    with urllib.request.urlopen(URL.format(series=series, start=start.isoformat()), timeout=TIMEOUT_SECONDS) as resp:  # noqa: S310 (fixed https URL)
        return resp.read().decode("utf-8")


def parse_series(text: str) -> List[List]:
    """[[date, close], ...] oldest first. FRED marks a day with no close (a holiday) with "."; those rows are dropped."""
    points = []
    for row in csv.reader(io.StringIO(text)):
        if len(row) < 2 or not row[0][:1].isdigit():
            continue
        try:
            value = float(row[1])
        except ValueError:
            continue
        if value > 0:
            points.append([row[0], value])
    return points


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _load(db: Session) -> Optional[dict]:
    raw = instance_settings_service.get_setting(db, CACHE_KEY)
    try:
        return json.loads(raw) if raw else None
    except ValueError:
        return None


def _save(db: Session, data: dict) -> None:
    instance_settings_service.set_setting(db, CACHE_KEY, json.dumps(data, separators=(",", ":")))
    db.commit()  # set_setting only stages the row


def refresh(db: Session) -> Optional[dict]:
    """Ask FRED for all three series. Returns the new cache, or None if any could not be read (a partial cache would mislead a comparison)."""
    start = (_now() - timedelta(days=365 * KEEP_YEARS)).date()
    series: Dict[str, List[List]] = {}
    try:
        for key, meta in SERIES.items():
            points = parse_series(_fetch_csv(meta["fred_id"], start))
            if len(points) < 2:
                return None
            series[key] = points
    except Exception as exc:  # network down, DNS, timeout, a bad body: the chart must still work
        log.warning("market index refresh failed: %s", exc)
        return None
    data = {"series": series, "fetched_at": _now().isoformat()}
    _save(db, data)
    return data


def _current_cache(db: Session) -> Optional[dict]:
    cache = _load(db)
    now = _now()
    due = True
    if cache and cache.get("fetched_at"):
        due = now - datetime.fromisoformat(cache["fetched_at"]) >= REFRESH_AFTER
    last_try = datetime.fromisoformat(cache["last_attempt"]) if cache and cache.get("last_attempt") else None
    if due and (last_try is None or now - last_try >= RETRY_AFTER):
        fresh = refresh(db)
        if fresh is not None:
            return fresh
        marked = {**(cache or {}), "last_attempt": now.isoformat()}
        _save(db, marked)  # remember the failed attempt so an offline server is not asked again on every request
        cache = marked
    return cache if cache and cache.get("series") else None


def get_indices(db: Session, start: Optional[date] = None, end: Optional[date] = None) -> dict:
    """Closes from ``start`` (default: the whole cache) to ``end``. ``series`` is null when there is no data at all."""
    cache = _current_cache(db)
    base = {"source": SOURCE, "notes": NOTES}
    if cache is None:
        return {**base, "series": None, "as_of": None, "stale": True}
    out = []
    as_of = None
    earliest_cached = None
    for key, meta in SERIES.items():
        points = cache["series"].get(key) or []
        if points:
            earliest_cached = max(earliest_cached or points[0][0], points[0][0])
        kept = [p for p in points if (start is None or p[0] >= start.isoformat()) and (end is None or p[0] <= end.isoformat())]
        if kept:
            as_of = max(as_of or kept[-1][0], kept[-1][0])
        out.append({"key": key, "name": meta["name"], "fred_id": meta["fred_id"], "points": kept})
    fetched = datetime.fromisoformat(cache["fetched_at"]) if cache.get("fetched_at") else None
    return {
        **base,
        "series": out,
        "as_of": as_of,
        "stale": fetched is None or (_now() - fetched) >= STALE_AFTER,
        # The member asked for more history than is kept: the lines start later than the portfolio does.
        "truncated": bool(start is not None and earliest_cached is not None and start.isoformat() < earliest_cached),
    }
