"""Market-price service for investment holdings.

Fetches current and historical closing prices for tickers from a free provider
(Twelve Data by default, Alpha Vantage fallback) and caches every point in the
``security_prices`` table so the rate-limited free tiers aren't hit twice for
the same data. Network access uses the standard library only (``urllib``) — no
extra dependency.

Design notes
------------
- All fetches are best-effort: on any error (no API key, rate limit, unknown
  ticker) the function returns ``None`` and the caller falls back to the
  holding's manual price / last cached quote. Investment valuation therefore
  degrades gracefully rather than failing a request.
- The cache is authoritative for historical closes (a past close never
  changes). Current quotes are cached with a short freshness window.
"""

import json
import urllib.parse
import urllib.request
from datetime import date, datetime, timedelta, timezone
from typing import Dict, Iterable, List, Optional
from zoneinfo import ZoneInfo

from sqlalchemy.orm import Session

from core.config import PRICE_API_KEY_FALLBACK
from models.security_price import SecurityPriceModel
from services import settings_service
from core import clock

_HTTP_TIMEOUT = 8  # seconds

# Refresh prices up to 3x/day, aligned to the US market session (Eastern Time,
# DST-aware via zoneinfo) rather than a flat once-per-day: at open, midday, and
# close. A cached price is "fresh" once it's been fetched at or after the most
# recent of these boundaries; crossing into a new one makes it stale again.
_MARKET_TZ = ZoneInfo("America/New_York")
_SESSION_TIMES = [(9, 30), (12, 30), (16, 0)]  # (hour, minute) ET: open, midday, close


def _current_session_boundary(now_utc: Optional[datetime] = None) -> datetime:
    """The most recent of today's/yesterday's three session boundaries at or
    before ``now`` (default: now), returned as a naive UTC datetime — matching
    how SecurityPriceModel.fetched_at is stored. A cached price fetched at or
    after this boundary counts as fresh for the current session."""
    now_utc = (now_utc or datetime.utcnow()).replace(tzinfo=timezone.utc)
    now_et = now_utc.astimezone(_MARKET_TZ)

    candidates = []
    for day_offset in (0, -1):  # today's boundaries, plus yesterday's as a
        day = now_et.date() + timedelta(days=day_offset)  # fallback before today's open
        for hh, mm in _SESSION_TIMES:
            candidates.append(datetime(day.year, day.month, day.day, hh, mm, tzinfo=_MARKET_TZ))

    passed = [c for c in candidates if c <= now_et]
    boundary_et = max(passed) if passed else min(candidates)
    return boundary_et.astimezone(timezone.utc).replace(tzinfo=None)


def _http_get_json(url: str) -> Optional[dict]:
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "modular-ledger/1.0"})
        with urllib.request.urlopen(req, timeout=_HTTP_TIMEOUT) as resp:
            return json.loads(resp.read().decode("utf-8"))
    except Exception:
        return None


# ---------------------------------------------------------------------------
# Cache helpers
# ---------------------------------------------------------------------------

def _cache_get(db: Session, ticker: str, kind: str, as_of: date) -> Optional[SecurityPriceModel]:
    return (
        db.query(SecurityPriceModel)
        .filter(
            SecurityPriceModel.ticker == ticker,
            SecurityPriceModel.kind == kind,
            SecurityPriceModel.as_of == as_of,
        )
        .first()
    )


def _cache_put(
    db: Session, ticker: str, price: float, as_of: date, kind: str, source: str
) -> None:
    row = _cache_get(db, ticker, kind, as_of)
    if row:
        row.price = price
        row.source = source
        row.fetched_at = datetime.utcnow()
    else:
        db.add(
            SecurityPriceModel(
                ticker=ticker,
                price=price,
                as_of=as_of,
                kind=kind,
                source=source,
                fetched_at=datetime.utcnow(),
            )
        )


def latest_cached_current(db: Session, ticker: str) -> Optional[float]:
    """Most recent cached *current* quote for a ticker, ignoring freshness."""
    row = (
        db.query(SecurityPriceModel)
        .filter(
            SecurityPriceModel.ticker == ticker,
            SecurityPriceModel.kind == "current",
        )
        .order_by(SecurityPriceModel.fetched_at.desc())
        .first()
    )
    return row.price if row else None


def get_price_timestamps(db: Session, tickers: Iterable[str]) -> Dict[str, datetime]:
    """Most recent fetch time for each ticker's cached current-kind price —
    lets the UI show "prices last updated at HH:MM" so the once-a-day refresh
    cadence can actually be verified rather than taken on faith."""
    wanted = sorted({t.strip().upper() for t in tickers if t and t.strip()})
    if not wanted:
        return {}
    rows = (
        db.query(SecurityPriceModel)
        .filter(SecurityPriceModel.ticker.in_(wanted), SecurityPriceModel.kind == "current")
        .all()
    )
    out: Dict[str, datetime] = {}
    for r in rows:
        if r.fetched_at is None:
            continue
        if r.ticker not in out or r.fetched_at > out[r.ticker]:
            out[r.ticker] = r.fetched_at
    return out


# ---------------------------------------------------------------------------
# Provider calls (Twelve Data primary, Alpha Vantage fallback)
# ---------------------------------------------------------------------------

def _twelvedata_quotes(tickers: List[str], key: str) -> Dict[str, float]:
    if not key or not tickers:
        return {}
    symbol = ",".join(tickers)
    url = "https://api.twelvedata.com/price?" + urllib.parse.urlencode(
        {"symbol": symbol, "apikey": key}
    )
    data = _http_get_json(url)
    if not data:
        return {}
    out: Dict[str, float] = {}
    # Single symbol → {"price": "123.45"}; multiple → {"AAPL": {"price": ...}}
    if "price" in data and len(tickers) == 1:
        try:
            out[tickers[0]] = float(data["price"])
        except (TypeError, ValueError):
            pass
    else:
        for t in tickers:
            node = data.get(t)
            if isinstance(node, dict) and "price" in node:
                try:
                    out[t] = float(node["price"])
                except (TypeError, ValueError):
                    continue
    return out


def _twelvedata_prev_close(tickers: List[str], key: str) -> Dict[str, float]:
    """Previous-close price per ticker via Twelve Data /quote (batched).

    We value holdings off the *previous close* (like Fidelity's "as of" price)
    rather than an intraday quote, so a day's valuation is stable and only needs
    to be fetched once per day.
    """
    if not key or not tickers:
        return {}
    symbol = ",".join(tickers)
    url = "https://api.twelvedata.com/quote?" + urllib.parse.urlencode(
        {"symbol": symbol, "apikey": key}
    )
    data = _http_get_json(url)
    if not data:
        return {}

    def _extract(node: dict) -> Optional[float]:
        # Prefer previous_close; fall back to close if that field is absent.
        for field_name in ("previous_close", "close"):
            v = node.get(field_name)
            if v is not None:
                try:
                    return float(v)
                except (TypeError, ValueError):
                    continue
        return None

    out: Dict[str, float] = {}
    # Single symbol → the quote object directly; multiple → keyed by symbol.
    if len(tickers) == 1 and "symbol" in data:
        p = _extract(data)
        if p is not None:
            out[tickers[0]] = p
    else:
        for t in tickers:
            node = data.get(t)
            if isinstance(node, dict):
                p = _extract(node)
                if p is not None:
                    out[t] = p
    return out


def _alphavantage_quote(ticker: str, key: str) -> Optional[float]:
    if not key:
        return None
    url = "https://www.alphavantage.co/query?" + urllib.parse.urlencode(
        {"function": "GLOBAL_QUOTE", "symbol": ticker, "apikey": key}
    )
    data = _http_get_json(url)
    if not data:
        return None
    q = data.get("Global Quote") if isinstance(data, dict) else None
    if not isinstance(q, dict):
        return None
    # Prefer the live price (matches the Finnhub path); previous close is the
    # fallback only if a live price isn't present in the response.
    for field_name in ("05. price", "08. previous close"):
        v = q.get(field_name)
        if v is not None:
            try:
                return float(v)
            except (TypeError, ValueError):
                continue
    return None


def _finnhub_current_price(tickers: List[str], key: str) -> Dict[str, float]:
    """Live/last-traded price per ticker via Finnhub /quote (one call each).
    Finnhub's free tier allows 60 calls/min — plenty for a personal portfolio.

    Uses the ``c`` (current price) field, NOT ``pc`` (previous close). Those
    are different numbers that only happen to match right after a fresh
    market close — using ``pc`` here previously meant the 3x/day session
    refresh (open/midday/close) fetched the *same* stale previous-close value
    at all three checkpoints, since ``pc`` doesn't change until the next
    day's rollover. That silently made the app's holding values lag a real
    brokerage's live figures by up to a day's market movement. ``c`` updates
    continuously during market hours, so each of the 3 daily checkpoints now
    captures a genuinely different, current snapshot.
    """
    if not key or not tickers:
        return {}
    out: Dict[str, float] = {}
    for t in tickers:
        url = "https://finnhub.io/api/v1/quote?" + urllib.parse.urlencode(
            {"symbol": t, "token": key}
        )
        data = _http_get_json(url)
        if not isinstance(data, dict):
            continue
        c = data.get("c")
        try:
            v = float(c)
        except (TypeError, ValueError):
            continue
        if v > 0:  # a 0 means Finnhub doesn't recognize the symbol
            out[t] = v
    return out


def _provider_fetch(provider: str, api_key: str, tickers: List[str]) -> Dict[str, float]:
    """Fetch {ticker: price} from whichever provider is configured, with an
    Alpha Vantage single-symbol fallback. Shared by the cached path and the
    direct probe so both support every provider."""
    provider = (provider or "").lower()
    fetched: Dict[str, float] = {}
    if provider == "twelvedata":
        fetched = _twelvedata_prev_close(tickers, api_key)
        missing = [t for t in tickers if t not in fetched]
        if missing:
            fetched.update(_twelvedata_quotes(missing, api_key))
    elif provider == "finnhub":
        fetched = _finnhub_current_price(tickers, api_key)

    remaining = [t for t in tickers if t not in fetched]
    av_key = api_key if provider == "alphavantage" else PRICE_API_KEY_FALLBACK
    for t in remaining:
        p = _alphavantage_quote(t, av_key)
        if p is not None:
            fetched[t] = p
    return fetched


def _twelvedata_historical(ticker: str, on: date, key: str) -> Optional[float]:
    if not key:
        return None
    # Pull a small window ending on the target date and take the last close on
    # or before it (handles weekends/holidays where markets are closed).
    start = (on - timedelta(days=7)).isoformat()
    url = "https://api.twelvedata.com/time_series?" + urllib.parse.urlencode(
        {
            "symbol": ticker,
            "interval": "1day",
            "start_date": start,
            "end_date": on.isoformat(),
            "apikey": key,
            "order": "DESC",
        }
    )
    data = _http_get_json(url)
    if not data or "values" not in data:
        return None
    for v in data["values"]:
        try:
            return float(v["close"])
        except (KeyError, TypeError, ValueError):
            continue
    return None


# ---------------------------------------------------------------------------
# Public API
# ---------------------------------------------------------------------------

def get_current_prices(
    db: Session, tickers: Iterable[str], user_id: int, force: bool = False
) -> Dict[str, float]:
    """Return {ticker: current price} for the given tickers, fetched at most
    3x/day — at market open, midday, and close (Eastern Time, DST-aware).

    Still just one cache row per (ticker, calendar day): each of the up-to-3
    refreshes that day upserts the same row, advancing its price and
    fetched_at. This preserves the existing YTD-anchor "near-anchor snapshot"
    behavior (services/investment_service.py:_anchor_price), which depends on
    there being exactly one 'current' row per ticker per day to fall back on.
    ``force`` always bypasses freshness and hits the provider directly (used
    by manual refresh / key validation). Missing/unquotable tickers are absent
    from the returned dict (caller falls back to manual price).
    """
    wanted = sorted({t.strip().upper() for t in tickers if t and t.strip()})
    out: Dict[str, float] = {}
    today = clock.today()
    boundary = _current_session_boundary()
    to_fetch: List[str] = []

    for t in wanted:
        row = _cache_get(db, t, "current", today)
        fresh = row is not None and row.fetched_at is not None and row.fetched_at >= boundary
        if fresh and not force:
            out[t] = row.price
        else:
            to_fetch.append(t)

    if to_fetch:
        provider, api_key = settings_service.get_price_credentials(db, user_id)
        fetched = _provider_fetch(provider, api_key, to_fetch)
        for t, p in fetched.items():
            _cache_put(db, t, p, today, "current", provider.lower())
            out[t] = p
        if fetched:
            db.commit()

    # Backfill any still-missing tickers from the last known cached quote.
    for t in wanted:
        if t not in out:
            last = latest_cached_current(db, t)
            if last is not None:
                out[t] = last
    return out


def probe_quotes(db: Session, tickers: Iterable[str], user_id: int) -> Dict[str, float]:
    """Ask the provider directly for these tickers, bypassing the cache AND the
    last-known-price backfill, so callers can tell whether the key *actually*
    works right now. Successful results are still cached to warm the day."""
    wanted = sorted({t.strip().upper() for t in tickers if t and t.strip()})
    if not wanted:
        return {}
    provider, api_key = settings_service.get_price_credentials(db, user_id)
    fetched = _provider_fetch(provider, api_key, wanted)
    today = clock.today()
    for t, p in fetched.items():
        _cache_put(db, t, p, today, "current", provider.lower())
    if fetched:
        db.commit()
    return fetched


def get_historical_close(db: Session, ticker: str, on: date, user_id: int) -> Optional[float]:
    """Closing price for ``ticker`` on ``on`` (or the last close before it).

    Cached permanently once known — a historical close doesn't change.
    """
    t = ticker.strip().upper()
    row = _cache_get(db, t, "historical", on)
    if row:
        return row.price

    provider, api_key = settings_service.get_price_credentials(db, user_id)
    provider = provider.lower()
    price = None
    if provider == "twelvedata":
        price = _twelvedata_historical(t, on, api_key)
    if price is None and PRICE_API_KEY_FALLBACK:
        # Alpha Vantage has no single-day endpoint on the free GLOBAL_QUOTE;
        # historical fallback is left to Twelve Data. Return None gracefully.
        price = None
    if price is not None:
        _cache_put(db, t, price, on, "historical", provider)
        db.commit()
    return price
