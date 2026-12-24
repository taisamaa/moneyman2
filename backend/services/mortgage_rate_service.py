"""Weekly average mortgage rates for the Home planner (v0.11.0).

Source: Freddie Mac's Primary Mortgage Market Survey, published weekly (Thursdays) and mirrored by FRED as the series
MORTGAGE30US and MORTGAGE15US. FRED's public CSV needs no API key. Freddie Mac asks that the data be cited, so the API says
where it came from. There is no published 20-year average; the app shows the midpoint of the 30- and 15-year averages and marks it
as an estimate.

The latest values are cached in instance_settings (key `mortgage_rates`) so the planner works offline and the server asks FRED at
most once every few hours. If FRED cannot be reached the last good values are returned (marked stale); with none cached the
response has no rates and the app asks the user to type their own. We never invent a number.
"""
import csv
import io
import json
import logging
import urllib.request
from datetime import datetime, timedelta, timezone
from typing import Dict, Optional

from sqlalchemy.orm import Session

from services import instance_settings_service

log = logging.getLogger(__name__)

CACHE_KEY = "mortgage_rates"
SERIES = {"30": "MORTGAGE30US", "15": "MORTGAGE15US"}
URL = "https://fred.stlouisfed.org/graph/fredgraph.csv?id={series}"
SOURCE = "Freddie Mac Primary Mortgage Market Survey, via FRED"
REFRESH_AFTER = timedelta(hours=12)   # how old the cache may get before we ask again
RETRY_AFTER = timedelta(hours=1)      # after a failed attempt, wait this long before trying again
TIMEOUT_SECONDS = 6


def _fetch_csv(series: str) -> str:
    with urllib.request.urlopen(URL.format(series=series), timeout=TIMEOUT_SECONDS) as resp:  # noqa: S310 (fixed https URL)
        return resp.read().decode("utf-8")


def parse_latest(text: str) -> Optional[tuple]:
    """(date string, rate) of the newest row that has a number. FRED marks a missing week with "."."""
    latest = None
    for row in csv.reader(io.StringIO(text)):
        if len(row) < 2 or not row[0][:1].isdigit():
            continue
        try:
            latest = (row[0], float(row[1]))
        except ValueError:
            continue
    return latest


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _load(db: Session) -> Optional[dict]:
    raw = instance_settings_service.get_setting(db, CACHE_KEY)
    try:
        return json.loads(raw) if raw else None
    except ValueError:
        return None


def _save(db: Session, data: dict) -> None:
    instance_settings_service.set_setting(db, CACHE_KEY, json.dumps(data))
    db.commit()  # set_setting only stages the row


def refresh(db: Session) -> Optional[dict]:
    """Ask FRED for both series. Returns the new cache, or None when it could not be reached."""
    rates: Dict[str, float] = {}
    as_of = None
    try:
        for term, series in SERIES.items():
            latest = parse_latest(_fetch_csv(series))
            if latest is None:
                return None
            rates[term], as_of = latest[1], max(as_of or latest[0], latest[0])
    except Exception as exc:  # network down, DNS, timeout, a bad body: the planner must still work
        log.warning("mortgage rate refresh failed: %s", exc)
        return None
    data = {"as_of": as_of, "rates": rates, "fetched_at": _now().isoformat()}
    _save(db, data)
    return data


def get_rates(db: Session) -> dict:
    cache = _load(db)
    now = _now()
    stale_cache = True
    if cache and cache.get("fetched_at"):
        age = now - datetime.fromisoformat(cache["fetched_at"])
        stale_cache = age >= REFRESH_AFTER
    last_try = datetime.fromisoformat(cache["last_attempt"]) if cache and cache.get("last_attempt") else None
    if stale_cache and (last_try is None or now - last_try >= RETRY_AFTER):
        fresh = refresh(db)
        if fresh is not None:
            cache = fresh
        else:
            cache = {**(cache or {}), "last_attempt": now.isoformat()}
            if cache.get("rates"):
                _save(db, cache)
            else:  # remember the failed attempt so an offline server is not asked again on every request
                _save(db, {"last_attempt": now.isoformat()})
    if not cache or not cache.get("rates"):
        return {"rates": None, "as_of": None, "source": SOURCE, "estimated": [], "stale": True}
    r30, r15 = cache["rates"]["30"], cache["rates"]["15"]
    fetched = datetime.fromisoformat(cache["fetched_at"])
    return {
        "rates": {"30": r30, "20": round((r30 + r15) / 2.0, 2), "15": r15},
        "as_of": cache["as_of"], "source": SOURCE, "estimated": ["20"],
        "stale": (now - fetched) >= timedelta(days=9),  # a survey week is missing, or we have been offline a while
    }
