"""core.prices: the market-session-aware price cache (refreshes up to 3x/day —
open, midday, close — rather than a flat once-per-day). Monkeypatches
_provider_fetch so these tests never touch the network — a call to the real
network from a test would itself be a bug (flaky, slow, and could exhaust a
real API key's quota).
"""

from datetime import date, datetime, timedelta

import core.prices as prices
from models.security_price import SecurityPriceModel


def test_fresh_within_same_session_served_without_calling_provider(db, monkeypatch, test_user_id):
    """Fetched a moment ago -> definitely still within the current session
    boundary -> must serve cache, not call the provider."""
    today = date.today()
    db.add(SecurityPriceModel(
        ticker="MSFT", price=300.0, as_of=today, kind="current",
        source="test", fetched_at=datetime.utcnow(),
    ))
    db.commit()

    def boom(*a, **k):
        raise AssertionError("provider should NOT be called — still within the session")

    monkeypatch.setattr(prices, "_provider_fetch", boom)
    out = prices.get_current_prices(db, ["MSFT"], test_user_id)
    assert out == {"MSFT": 300.0}


def test_stale_after_crossing_a_session_boundary_triggers_refetch(db, monkeypatch, test_user_id):
    """The whole point of the 3x/day feature: a price fetched during the
    'open' session must be treated as stale once we've crossed into 'midday',
    even though it's still the same calendar day."""
    today = date.today()
    open_boundary = prices._current_session_boundary(datetime(2026, 8, 4, 14, 0))  # 10am ET
    db.add(SecurityPriceModel(
        ticker="AAPL", price=200.0, as_of=today, kind="current",
        source="test", fetched_at=open_boundary + timedelta(minutes=5),
    ))
    db.commit()

    midday_boundary = prices._current_session_boundary(datetime(2026, 8, 4, 17, 0))  # 1pm ET
    monkeypatch.setattr(prices, "_current_session_boundary", lambda *a, **k: midday_boundary)
    monkeypatch.setattr(prices, "_provider_fetch", lambda provider, api_key, tickers: {"AAPL": 210.0})

    out = prices.get_current_prices(db, ["AAPL"], test_user_id)
    assert out == {"AAPL": 210.0}  # refetched, not the stale 200.0


def test_still_fresh_within_same_slot_across_two_checks(db, monkeypatch, test_user_id):
    """Two checks a few minutes apart, both still before the next boundary —
    the second must NOT re-hit the provider (this is what keeps the feature
    at 3 calls/day, not one per app open)."""
    today = date.today()
    open_boundary = prices._current_session_boundary(datetime(2026, 8, 4, 14, 0))  # 10am ET
    db.add(SecurityPriceModel(
        ticker="AAPL", price=200.0, as_of=today, kind="current",
        source="test", fetched_at=open_boundary + timedelta(minutes=5),
    ))
    db.commit()

    # Still 10:30am ET -> same 'open' boundary as when it was fetched.
    monkeypatch.setattr(prices, "_current_session_boundary", lambda *a, **k: open_boundary)

    def boom(*a, **k):
        raise AssertionError("provider should NOT be called — no new boundary crossed")

    monkeypatch.setattr(prices, "_provider_fetch", boom)
    out = prices.get_current_prices(db, ["AAPL"], test_user_id)
    assert out == {"AAPL": 200.0}


def test_force_bypasses_cache_and_calls_provider(db, monkeypatch, test_user_id):
    today = date.today()
    db.add(SecurityPriceModel(
        ticker="MSFT", price=300.0, as_of=today, kind="current",
        source="test", fetched_at=datetime.utcnow(),
    ))
    db.commit()

    calls = []

    def fake_fetch(provider, api_key, tickers):
        calls.append(tickers)
        return {t: 999.0 for t in tickers}

    monkeypatch.setattr(prices, "_provider_fetch", fake_fetch)
    out = prices.get_current_prices(db, ["MSFT"], test_user_id, force=True)
    assert out == {"MSFT": 999.0}
    assert calls == [["MSFT"]]


def test_session_boundary_is_dst_aware():
    """Confirms zoneinfo (not a hardcoded UTC offset) drives the boundary —
    market open (9:30 ET) must land on a different UTC hour in winter (EST,
    UTC-5) than in summer (EDT, UTC-4)."""
    summer = prices._current_session_boundary(datetime(2026, 8, 4, 14, 0))   # 10am EDT
    winter = prices._current_session_boundary(datetime(2026, 1, 15, 15, 0))  # 10am EST
    assert summer.hour == 13  # 9:30 EDT (UTC-4) -> 13:30 UTC
    assert winter.hour == 14  # 9:30 EST (UTC-5) -> 14:30 UTC


def test_finnhub_reads_current_price_not_previous_close(monkeypatch):
    """Regression: this used to read 'pc' (previous close), which doesn't
    change intraday — silently making the 3x/day refresh fetch the same stale
    value at open/midday/close instead of 3 genuinely different snapshots,
    and lagging a real brokerage's live figures by up to a day's movement."""
    # A realistic Finnhub /quote payload: current price and previous close
    # are deliberately different, like an ordinary day with market movement.
    fake_response = {"c": 512.34, "pc": 500.00, "h": 515.0, "l": 498.0, "o": 501.0}
    monkeypatch.setattr(prices, "_http_get_json", lambda url: fake_response)
    out = prices._finnhub_current_price(["VOO"], "fake-key")
    assert out == {"VOO": 512.34}  # the LIVE price, not the 500.00 previous close


def test_finnhub_zero_current_price_means_unknown_symbol(monkeypatch):
    monkeypatch.setattr(prices, "_http_get_json", lambda url: {"c": 0, "pc": 0})
    out = prices._finnhub_current_price(["FAKESYMBOL"], "fake-key")
    assert out == {}


def test_premarket_falls_back_to_previous_close_boundary():
    """Before today's open (e.g. 6am ET), the applicable boundary is
    yesterday's close — nothing should have changed since then."""
    boundary = prices._current_session_boundary(datetime(2026, 8, 4, 10, 0))  # 6am ET
    from core.prices import _MARKET_TZ
    from datetime import timezone
    boundary_et = boundary.replace(tzinfo=timezone.utc).astimezone(_MARKET_TZ)
    assert boundary_et.date() == date(2026, 8, 3)  # yesterday
    assert (boundary_et.hour, boundary_et.minute) == (16, 0)  # yesterday's close


def test_missing_ticker_falls_back_to_latest_cached(db, monkeypatch, test_user_id):
    """When the provider can't quote a ticker today, the last known cached
    price stands in rather than showing nothing."""
    yesterday = date.today() - timedelta(days=1)
    db.add(SecurityPriceModel(
        ticker="OLDCO", price=42.0, as_of=yesterday, kind="current",
        source="test", fetched_at=datetime.utcnow() - timedelta(days=1),
    ))
    db.commit()

    monkeypatch.setattr(prices, "_provider_fetch", lambda *a, **k: {})
    out = prices.get_current_prices(db, ["OLDCO"], test_user_id)
    assert out == {"OLDCO": 42.0}


def test_probe_quotes_bypasses_cache_and_backfill(db, monkeypatch, test_user_id):
    """probe_quotes must not report a stale/cached price as if it were a live
    validation of the current key — that would let a bad key look valid."""
    today = date.today()
    db.add(SecurityPriceModel(
        ticker="AAPL", price=111.0, as_of=today, kind="current",
        source="test", fetched_at=datetime.utcnow(),
    ))
    db.commit()

    calls = []

    def fake_fetch(provider, api_key, tickers):
        calls.append(tickers)
        return {}  # simulates a bad/expired key: provider returns nothing

    monkeypatch.setattr(prices, "_provider_fetch", fake_fetch)
    out = prices.probe_quotes(db, ["AAPL"], test_user_id)
    assert out == {}  # NOT the stale 111.0 — the whole point of probing directly
    assert calls == [["AAPL"]]


def test_get_historical_close_exact_cache_hit_skips_provider(db, monkeypatch, test_user_id):
    target = date(2026, 1, 1)
    db.add(SecurityPriceModel(
        ticker="B", price=44.08, as_of=target, kind="historical",
        source="manual_seed", fetched_at=datetime.utcnow(),
    ))
    db.commit()

    def boom(*a, **k):
        raise AssertionError("should not hit any provider for an exact cache hit")

    monkeypatch.setattr(prices, "_twelvedata_historical", boom)
    close = prices.get_historical_close(db, "b", target, test_user_id)  # lowercase input, should uppercase
    assert close == 44.08
