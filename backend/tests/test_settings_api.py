"""Settings API: price-key configuration and the live-diagnostic 'test'
endpoint. The provider call is always monkeypatched — this must never hit a
real price API from a test."""

from datetime import date

import core.prices as prices


def test_prices_unconfigured_by_default(client):
    resp = client.get("/api/settings/prices")
    assert resp.status_code == 200
    assert resp.json()["configured"] is False


def test_set_price_settings_valid_key(client, monkeypatch):
    monkeypatch.setattr(prices, "_provider_fetch", lambda *a, **k: {"AAPL": 250.0})
    resp = client.put("/api/settings/prices", json={"provider": "finnhub", "api_key": "good-key"})
    assert resp.status_code == 200
    body = resp.json()
    assert body["configured"] is True
    assert body["valid"] is True
    assert body["sample"] == 250.0

    status_resp = client.get("/api/settings/prices")
    assert status_resp.json()["configured"] is True
    assert status_resp.json()["provider"] == "finnhub"


def test_set_price_settings_bad_key_reports_invalid_not_error(client, monkeypatch):
    """A bad key must not crash the app — it should surface as valid: false."""
    monkeypatch.setattr(prices, "_provider_fetch", lambda *a, **k: {})
    resp = client.put("/api/settings/prices", json={"provider": "finnhub", "api_key": "bad-key"})
    assert resp.status_code == 200
    body = resp.json()
    assert body["configured"] is True  # key IS saved even if it doesn't work yet
    assert body["valid"] is False
    assert body["sample"] is None


def test_price_settings_always_normalized_to_finnhub(client, monkeypatch):
    """The app is Finnhub-only now; any provider the client sends is
    normalized server-side rather than trusted."""
    monkeypatch.setattr(prices, "_provider_fetch", lambda *a, **k: {"AAPL": 1.0})
    client.put("/api/settings/prices", json={"provider": "twelvedata", "api_key": "x"})
    assert client.get("/api/settings/prices").json()["provider"] == "finnhub"


def test_test_endpoint_reports_per_ticker_results(client, db, monkeypatch):
    acct = client.post(
        "/api/accounts", json={"name": "Diag Acct", "type": "Roth IRA", "balance": 0},
    ).json()
    client.post(f"/api/investments/{acct['id']}/tracking", json={"is_investment": True})
    client.post(
        f"/api/investments/{acct['id']}/lots",
        json={"ticker": "AAPL", "shares": 1, "price_per_share": 100, "acquired_on": date(2024, 1, 1).isoformat()},
    )
    client.post(
        f"/api/investments/{acct['id']}/lots",
        json={"ticker": "UNQUOTABLEFUND", "shares": 1, "price_per_share": 100, "acquired_on": date(2024, 1, 1).isoformat()},
    )

    monkeypatch.setattr(prices, "_provider_fetch", lambda *a, **k: {"AAPL": 200.0})
    # First set a key so 'configured' is true for the diagnostic.
    monkeypatch.setattr(prices, "_provider_fetch", lambda *a, **k: {"AAPL": 200.0})
    client.put("/api/settings/prices", json={"provider": "finnhub", "api_key": "k"})

    resp = client.get("/api/settings/prices/test")
    assert resp.status_code == 200
    body = resp.json()
    assert body["valid"] is True
    assert body["sample_price"] == 200.0
    assert body["quoted"] == 1
    assert body["total"] == 2
    tickers_with_prices = {r["ticker"]: r["price"] for r in body["results"]}
    assert tickers_with_prices["AAPL"] == 200.0
    assert tickers_with_prices["UNQUOTABLEFUND"] is None


def test_test_endpoint_without_any_key_configured(client):
    resp = client.get("/api/settings/prices/test")
    assert resp.status_code == 200
    body = resp.json()
    assert body["configured"] is False
    assert body["valid"] is False
    assert body["total"] == 0
