"""Investment tracking: gain math, ST/LT split, YTD anchor accuracy (both the
full/approximate and partial-fallback paths), by-purchase-year aggregation
(per-account and portfolio-wide), ticker rename/merge, and the lot_driven
itemizing-transition workflow. This module had several real bugs found and
fixed during manual verification this session — these tests lock in the
corrected behavior so they can't silently regress.

Prices are always seeded directly into security_prices (never a real network
call) to simulate what a daily Finnhub refresh would have cached.
"""

from datetime import date, datetime, timedelta

from models.holding import HoldingModel
from models.investment_lot import InvestmentLotModel
from models.security_price import SecurityPriceModel


def _account(client, name="Invest Acct", balance=0.0, type_="Roth IRA"):
    resp = client.post("/api/accounts", json={"name": name, "type": type_, "balance": balance})
    assert resp.status_code == 201, resp.text
    return resp.json()


def _enable_tracking(client, account_id):
    resp = client.post(f"/api/investments/{account_id}/tracking", json={"is_investment": True})
    assert resp.status_code == 200, resp.text


def _add_lot(client, account_id, ticker, shares, price, acquired_on=None):
    body = {"ticker": ticker, "shares": shares, "price_per_share": price}
    if acquired_on is not None:
        body["acquired_on"] = acquired_on.isoformat()
    resp = client.post(f"/api/investments/{account_id}/lots", json=body)
    assert resp.status_code == 201, resp.text
    return resp.json()


def _seed_price(db, ticker, price, as_of=None, kind="current", fetched_at=None):
    as_of = as_of or date.today()
    db.add(SecurityPriceModel(
        ticker=ticker, price=price, as_of=as_of, kind=kind,
        source="test", fetched_at=fetched_at or datetime.utcnow(),
    ))
    db.commit()


# ---------------------------------------------------------------------------
# Basic gain math + ST/LT split
# ---------------------------------------------------------------------------

def test_cost_basis_gain_and_st_lt_split(client, db):
    acct = _account(client)
    _enable_tracking(client, acct["id"])
    today = date.today()
    old_date = today - timedelta(days=400)   # > 365d -> long-term
    new_date = today - timedelta(days=30)    # <= 365d -> short-term

    _add_lot(client, acct["id"], "AAPL", 10, 100, old_date)   # long-term
    _add_lot(client, acct["id"], "AAPL", 5, 150, new_date)    # short-term
    _add_lot(client, acct["id"], "AAPL", 2, 120, None)        # undated

    holding = db.query(HoldingModel).filter_by(account_id=acct["id"]).first()
    _seed_price(db, "AAPL", 200.0)

    detail = client.get(f"/api/investments/{acct['id']}").json()
    # cost basis = 10*100 + 5*150 + 2*120 = 1990; value = 17*200 = 3400
    assert detail["cost_basis"] == 1990.0
    assert detail["itemized_value"] == 3400.0
    assert detail["gain"] == 1410.0
    assert detail["gain_pct"] == round(1410 / 1990 * 100, 2)
    assert detail["long_term_gain"] == 1000.0   # 10*(200-100)
    assert detail["short_term_gain"] == 250.0   # 5*(200-150)
    assert detail["undated_gain"] == 160.0      # 2*(200-120)
    assert holding.ticker == "AAPL"


def test_not_lot_driven_current_value_is_manual_balance(client, db):
    """While an account is still 'itemizing', current_value shows the user's
    own tracked total, not the holdings' live value — a price refresh must
    never silently overwrite that manual number."""
    acct = _account(client, balance=8030.65)
    _enable_tracking(client, acct["id"])
    _add_lot(client, acct["id"], "VOO", 5, 500)
    _seed_price(db, "VOO", 600.0)

    detail = client.get(f"/api/investments/{acct['id']}").json()
    assert detail["lot_driven"] is False
    assert detail["tracked_total"] == 8030.65
    assert detail["current_value"] == 8030.65
    assert detail["itemized_value"] == 3000.0  # 5*600, tracked but not surfaced as balance


def test_refresh_prices_preserves_manual_balance_when_not_lot_driven(client, db):
    acct = _account(client, balance=8030.65)
    _enable_tracking(client, acct["id"])
    _add_lot(client, acct["id"], "VOO", 5, 500)
    _seed_price(db, "VOO", 600.0)

    client.post("/api/investments/refresh-prices")
    accts = client.get("/api/accounts").json()
    updated = next(a for a in accts if a["id"] == acct["id"])
    assert updated["balance"] == 8030.65


def test_set_lot_driven_recomputes_balance_immediately(client, db):
    acct = _account(client, balance=8030.65)
    _enable_tracking(client, acct["id"])
    _add_lot(client, acct["id"], "VOO", 5, 500)
    _seed_price(db, "VOO", 600.0)

    resp = client.post(f"/api/investments/{acct['id']}/lot-driven", json={"lot_driven": True})
    assert resp.status_code == 200
    assert resp.json()["lot_driven"] is True
    assert resp.json()["balance"] == 3000.0  # 5*600

    detail = client.get(f"/api/investments/{acct['id']}").json()
    assert detail["current_value"] == 3000.0


def test_disable_tracking_resets_lot_driven(client):
    acct = _account(client, balance=1000.0)
    _enable_tracking(client, acct["id"])
    client.post(f"/api/investments/{acct['id']}/lot-driven", json={"lot_driven": True})
    client.post(f"/api/investments/{acct['id']}/tracking", json={"is_investment": False})

    accts = client.get("/api/accounts").json()
    updated = next(a for a in accts if a["id"] == acct["id"])
    assert updated["is_investment"] is False


# ---------------------------------------------------------------------------
# Price "last updated" timestamps — lets the user verify the once-a-day
# auto-refresh is actually running rather than taking it on faith.
# ---------------------------------------------------------------------------

def test_holding_shows_most_recent_api_fetch_time(client, db):
    acct = _account(client)
    _enable_tracking(client, acct["id"])
    _add_lot(client, acct["id"], "AAPL", 10, 100, date(2024, 1, 1))

    older = datetime(2026, 8, 1, 7, 0, 0)
    newer = datetime(2026, 8, 2, 7, 0, 0)
    # Two cached rows for the same ticker on different days — must pick the
    # more recent fetch, not just whichever row happens to be seeded last.
    _seed_price(db, "AAPL", 195.0, as_of=date(2026, 8, 1), fetched_at=older)
    _seed_price(db, "AAPL", 200.0, as_of=date(2026, 8, 2), fetched_at=newer)

    detail = client.get(f"/api/investments/{acct['id']}").json()
    holding = detail["holdings"][0]
    assert holding["price_source"] == "api"
    assert holding["price_updated_at"] == newer.isoformat()
    assert detail["prices_last_updated"] == newer.isoformat()


def test_manual_price_shows_as_manual_source(client, db):
    acct = _account(client)
    _enable_tracking(client, acct["id"])
    _add_lot(client, acct["id"], "FXAIX", 10, 100, date(2024, 1, 1))  # no live quote available
    detail = client.get(f"/api/investments/{acct['id']}").json()
    holding_id = detail["holdings"][0]["id"]

    resp = client.post(f"/api/investments/holdings/{holding_id}/manual-price", json={"price": 150.0})
    assert resp.status_code == 200
    assert resp.json()["price_source"] == "manual"
    assert resp.json()["price_updated_at"] is not None

    detail2 = client.get(f"/api/investments/{acct['id']}").json()
    holding2 = detail2["holdings"][0]
    assert holding2["price_source"] == "manual"
    assert holding2["price_updated_at"] is not None


def test_account_level_prices_last_updated_is_max_across_holdings(client, db):
    acct = _account(client)
    _enable_tracking(client, acct["id"])
    _add_lot(client, acct["id"], "AAPL", 10, 100, date(2024, 1, 1))
    _add_lot(client, acct["id"], "VOO", 5, 500, date(2024, 1, 1))

    earlier = datetime(2026, 8, 1, 7, 0, 0)
    later = datetime(2026, 8, 3, 7, 0, 0)
    _seed_price(db, "AAPL", 200.0, as_of=date(2026, 8, 1), fetched_at=earlier)
    _seed_price(db, "VOO", 600.0, as_of=date(2026, 8, 3), fetched_at=later)

    detail = client.get(f"/api/investments/{acct['id']}").json()
    assert detail["prices_last_updated"] == later.isoformat()


def test_no_price_at_all_gives_null_timestamp(client, db):
    acct = _account(client)
    _enable_tracking(client, acct["id"])
    _add_lot(client, acct["id"], "UNKNOWNTICKER", 1, 100, date(2024, 1, 1))

    detail = client.get(f"/api/investments/{acct['id']}").json()
    holding = detail["holdings"][0]
    assert holding["price_updated_at"] is None
    assert holding["price_source"] is None
    assert detail["prices_last_updated"] is None


# ---------------------------------------------------------------------------
# YTD anchor: full/approximate (near-anchor snapshot) vs. partial fallback
# ---------------------------------------------------------------------------

def test_ytd_partial_fallback_without_any_anchor(client, db):
    """No historical or near-anchor price at all -> falls back to counting
    only this year's purchases (documented UNDERSTATEMENT for older lots)."""
    acct = _account(client)
    _enable_tracking(client, acct["id"])
    today = date.today()
    _add_lot(client, acct["id"], "NVDA", 10, 100, date(2023, 5, 1))
    _add_lot(client, acct["id"], "NVDA", 5, 140, date(today.year, 3, 1))
    _seed_price(db, "NVDA", 180.0)

    detail = client.get(f"/api/investments/{acct['id']}").json()
    assert detail["period_gain_basis"] == "partial"
    assert detail["period_gain"] == 200.0  # only the this-year lot: 5*(180-140)


def test_ytd_approximate_with_near_anchor_snapshot(client, db):
    """A daily-cache snapshot within 21 days of Jan 1 stands in for a true
    historical close, correctly capturing movement on lots bought in prior
    years (the bug this session's YTD-accuracy fix addressed)."""
    acct = _account(client)
    _enable_tracking(client, acct["id"])
    today = date.today()
    jan1 = date(today.year, 1, 1)
    near_anchor = jan1 + timedelta(days=10)

    _add_lot(client, acct["id"], "NVDA", 10, 100, date(2023, 5, 1))
    _add_lot(client, acct["id"], "NVDA", 5, 140, date(today.year, 3, 1))
    _seed_price(db, "NVDA", 150.0, as_of=near_anchor)
    _seed_price(db, "NVDA", 180.0, as_of=today)

    detail = client.get(f"/api/investments/{acct['id']}").json()
    assert detail["period_gain_basis"] == "approximate"
    assert detail["period_start_value"] == 1500.0  # 10 pre-2026 shares * 150
    # market_value(15*180=2700) - start_value(1500) - this-year-contrib(5*140=700) = 500
    assert detail["period_gain"] == 500.0


def test_ytd_stale_snapshot_beyond_tolerance_falls_back_to_partial(client, db):
    acct = _account(client)
    _enable_tracking(client, acct["id"])
    today = date.today()
    jan1 = date(today.year, 1, 1)
    far_snapshot = jan1 + timedelta(days=40)  # beyond the 21-day tolerance

    _add_lot(client, acct["id"], "NVDA", 10, 100, date(2023, 5, 1))
    _add_lot(client, acct["id"], "NVDA", 5, 140, date(today.year, 3, 1))
    _seed_price(db, "NVDA", 160.0, as_of=far_snapshot)
    _seed_price(db, "NVDA", 180.0, as_of=today)

    detail = client.get(f"/api/investments/{acct['id']}").json()
    assert detail["period_gain_basis"] == "partial"
    assert detail["period_gain"] == 200.0


# ---------------------------------------------------------------------------
# By-purchase-year breakdown: per-account and portfolio aggregation
# ---------------------------------------------------------------------------

def test_year_breakdown_buckets_and_ordering(client, db):
    acct = _account(client)
    _enable_tracking(client, acct["id"])
    today = date.today()
    _add_lot(client, acct["id"], "AAPL", 10, 100, date(today.year - 1, 5, 1))
    _add_lot(client, acct["id"], "AAPL", 5, 150, date(today.year, 3, 1))
    _add_lot(client, acct["id"], "AAPL", 2, 120, None)  # undated
    _seed_price(db, "AAPL", 200.0)

    yb = client.get(f"/api/investments/{acct['id']}/by-year").json()
    years = {y["year"]: y for y in yb["years"]}
    assert years["Undated"]["invested"] == 240.0
    assert years["Undated"]["value"] == 400.0
    assert yb["years"][-1]["year"] == "Undated"  # always last
    assert yb["years"][0]["year"] == str(today.year)  # newest first


def test_portfolio_by_year_matches_sum_of_accounts(client, db):
    a1 = _account(client, name="Acct One")
    a2 = _account(client, name="Acct Two")
    _enable_tracking(client, a1["id"])
    _enable_tracking(client, a2["id"])

    _add_lot(client, a1["id"], "VOO", 2, 500, date(2025, 3, 1))
    _add_lot(client, a1["id"], "VOO", 1, 600, date(2026, 2, 1))
    _add_lot(client, a2["id"], "VTI", 3, 300, date(2025, 7, 1))
    _add_lot(client, a2["id"], "VTI", 4, 320, date(2026, 1, 15))
    _seed_price(db, "VOO", 630.0)
    _seed_price(db, "VTI", 340.0)

    per1 = client.get(f"/api/investments/{a1['id']}/by-year").json()
    per2 = client.get(f"/api/investments/{a2['id']}/by-year").json()
    portfolio = client.get("/api/investments/by-year").json()

    for year in ("2025", "2026"):
        row1 = next((y for y in per1["years"] if y["year"] == year), {"invested": 0, "value": 0})
        row2 = next((y for y in per2["years"] if y["year"] == year), {"invested": 0, "value": 0})
        prow = next(y for y in portfolio["years"] if y["year"] == year)
        assert prow["invested"] == round(row1["invested"] + row2["invested"], 2)
        assert prow["value"] == round(row1["value"] + row2["value"], 2)

    assert portfolio["account_id"] is None
    assert portfolio["name"] == "Portfolio"


# ---------------------------------------------------------------------------
# Ticker rename / merge
# ---------------------------------------------------------------------------

def test_rename_ticker_merges_lots_into_existing_holding(client, db):
    """Regression: an earlier version of this cascade-deleted the lots being
    merged instead of preserving them."""
    acct = _account(client)
    _enable_tracking(client, acct["id"])
    _add_lot(client, acct["id"], "AAPL", 1, 100, date(2024, 1, 1))
    bad = _add_lot(client, acct["id"], "APPL", 2, 150, date(2025, 1, 1))
    _add_lot(client, acct["id"], "APPL", 3, 160, date(2026, 1, 1))

    bad_holding_id = bad["holding_id"] if "holding_id" in bad else None
    # Fetch the APPL holding id via the detail endpoint if not returned directly.
    detail = client.get(f"/api/investments/{acct['id']}").json()
    appl_holding = next(h for h in detail["holdings"] if h["ticker"] == "APPL")

    resp = client.post(f"/api/investments/holdings/{appl_holding['id']}/ticker", json={"ticker": "aapl"})
    assert resp.status_code == 200
    assert resp.json()["ticker"] == "AAPL"
    assert resp.json()["merged"] is True

    holdings = db.query(HoldingModel).filter_by(account_id=acct["id"]).all()
    assert len(holdings) == 1
    assert holdings[0].ticker == "AAPL"
    assert len(holdings[0].lots) == 3


def test_rename_ticker_no_existing_target_just_renames(client, db):
    acct = _account(client)
    _enable_tracking(client, acct["id"])
    lot = _add_lot(client, acct["id"], "AAPL", 1, 100, date(2024, 1, 1))
    detail = client.get(f"/api/investments/{acct['id']}").json()
    holding_id = detail["holdings"][0]["id"]

    resp = client.post(f"/api/investments/holdings/{holding_id}/ticker", json={"ticker": "MSFT"})
    assert resp.status_code == 200
    assert resp.json()["merged"] is False
    holdings = db.query(HoldingModel).filter_by(account_id=acct["id"]).all()
    assert holdings[0].ticker == "MSFT"


def test_rename_ticker_empty_rejected(client):
    acct = _account(client)
    _enable_tracking(client, acct["id"])
    _add_lot(client, acct["id"], "AAPL", 1, 100, date(2024, 1, 1))
    detail = client.get(f"/api/investments/{acct['id']}").json()
    holding_id = detail["holdings"][0]["id"]
    resp = client.post(f"/api/investments/holdings/{holding_id}/ticker", json={"ticker": "  "})
    assert resp.status_code == 400


# ---------------------------------------------------------------------------
# Contributions (dollars + date + % split -> lots)
# ---------------------------------------------------------------------------

def test_contribution_single_ticker(client, db):
    acct = _account(client)
    _seed_price(db, "VTI", 250.0, as_of=date(2026, 1, 15), kind="historical")
    resp = client.post(
        f"/api/investments/{acct['id']}/contributions",
        json={"amount": 1000.0, "on": "2026-01-15", "splits": [{"ticker": "VTI", "pct": 100.0}]},
    )
    assert resp.status_code == 201, resp.text
    holding = db.query(HoldingModel).filter_by(account_id=acct["id"], ticker="VTI").first()
    lot = holding.lots[0]
    assert abs(lot.shares * lot.price_per_share - 1000.0) < 0.01
    assert lot.acquired_on == date(2026, 1, 15)


def test_contribution_split_across_tickers(client, db):
    acct = _account(client)
    _seed_price(db, "VTI", 250.0, as_of=date(2026, 2, 1), kind="historical")
    _seed_price(db, "BND", 80.0, as_of=date(2026, 2, 1), kind="historical")
    resp = client.post(
        f"/api/investments/{acct['id']}/contributions",
        json={
            "amount": 500.0,
            "on": "2026-02-01",
            "splits": [
                {"ticker": "VTI", "pct": 60.0},
                {"ticker": "BND", "pct": 40.0},
            ],
        },
    )
    assert resp.status_code == 201, resp.text
    vti = db.query(HoldingModel).filter_by(account_id=acct["id"], ticker="VTI").first()
    bnd = db.query(HoldingModel).filter_by(account_id=acct["id"], ticker="BND").first()
    assert abs(vti.lots[0].shares * vti.lots[0].price_per_share - 300.0) < 0.01
    assert abs(bnd.lots[0].shares * bnd.lots[0].price_per_share - 200.0) < 0.01


def test_contribution_split_not_summing_to_100_rejected(client):
    acct = _account(client)
    resp = client.post(
        f"/api/investments/{acct['id']}/contributions",
        json={"amount": 100.0, "on": "2026-03-01", "splits": [{"ticker": "VTI", "pct": 50.0}]},
    )
    assert resp.status_code == 400


# ---------------------------------------------------------------------------
# Lots CRUD + manual price
# ---------------------------------------------------------------------------

def test_update_and_delete_lot(client, db):
    acct = _account(client)
    _enable_tracking(client, acct["id"])
    lot = _add_lot(client, acct["id"], "AAPL", 10, 100, date(2024, 1, 1))
    lot_id = lot["id"] if "id" in lot else None
    detail = client.get(f"/api/investments/{acct['id']}").json()
    lot_id = detail["holdings"][0]["lots"][0]["id"]

    resp = client.put(f"/api/investments/lots/{lot_id}", json={"shares": 20})
    assert resp.status_code == 200

    resp2 = client.delete(f"/api/investments/lots/{lot_id}")
    assert resp2.status_code == 200
    assert resp2.json()["holding_removed"] is True  # last lot -> empty holding is cleaned up too
    detail2 = client.get(f"/api/investments/{acct['id']}").json()
    assert detail2["holdings"] == []


def test_manual_price_fallback_for_unquotable_ticker(client, db):
    acct = _account(client)
    _enable_tracking(client, acct["id"])
    _add_lot(client, acct["id"], "FXAIX", 10, 100, date(2024, 1, 1))  # a 401k fund, no live quote
    detail = client.get(f"/api/investments/{acct['id']}").json()
    holding_id = detail["holdings"][0]["id"]

    resp = client.post(f"/api/investments/holdings/{holding_id}/manual-price", json={"price": 150.0})
    assert resp.status_code == 200

    detail2 = client.get(f"/api/investments/{acct['id']}").json()
    assert detail2["itemized_value"] == 1500.0  # 10*150 via the manual price


# ---------------------------------------------------------------------------
# Ticker validation (entry-time typo check)
# ---------------------------------------------------------------------------

def test_validate_ticker_without_configured_key_is_unverified(client):
    resp = client.get("/api/investments/validate-ticker", params={"symbol": "AAPL"})
    assert resp.status_code == 200
    body = resp.json()
    assert body["configured"] is False
    assert body["valid"] is None  # can't verify without a price key
