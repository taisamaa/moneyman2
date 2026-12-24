"""Accounts: CRUD, deposits, rename cascade, balance history, and the
month/YTD/year/total analysis breakdown."""

from datetime import date, datetime, timedelta

from core import config
from core.database import SessionLocal
from models.account import AccountModel
from models.balance_history import BalanceHistoryModel
from models.bucket import BucketAllocationModel


def _create_account(client, name="Test Checking", type_="Checking", balance=1000.0):
    resp = client.post("/api/accounts", json={"name": name, "type": type_, "balance": balance})
    assert resp.status_code == 201, resp.text
    return resp.json()


def test_create_account(client):
    acct = _create_account(client, name="New Savings", balance=500.0)
    assert acct["name"] == "New Savings"
    assert acct["balance"] == 500.0
    assert acct["is_investment"] is False


def test_create_account_duplicate_name_rejected(client):
    _create_account(client, name="Dup")
    resp = client.post("/api/accounts", json={"name": "Dup", "type": "Checking", "balance": 0})
    assert resp.status_code == 400


def test_update_balance_writes_history(client, db):
    acct = _create_account(client, name="Hist Test", balance=100.0)
    resp = client.put(f"/api/accounts/{acct['id']}", json={"balance": 250.0})
    assert resp.status_code == 200
    assert resp.json()["balance"] == 250.0

    rows = db.query(BalanceHistoryModel).filter_by(account_id=acct["id"]).all()
    assert len(rows) == 1
    assert rows[0].balance == 250.0
    assert rows[0].source == "manual"


def test_update_balance_allows_decrease(client):
    """Regression: a decrease used to be silently rejected unless routed
    through a bucket. Direct balance edits must always work either direction —
    a stock/brokerage balance can fall."""
    acct = _create_account(client, name="Can Decrease", balance=1000.0)
    resp = client.put(f"/api/accounts/{acct['id']}", json={"balance": 400.0})
    assert resp.status_code == 200
    assert resp.json()["balance"] == 400.0


def test_rename_account_cascades_to_bucket_allocations(client, db):
    """Bucket allocations reference the account by id now, not name — so a
    rename should be visible immediately through the account_id join without
    any explicit cascade being needed."""
    acct = _create_account(client, name="Old Name", balance=1000.0)
    bresp = client.post(
        "/api/buckets",
        json={
            "name": "Cascade Bucket",
            "is_split_routing": False,
            "global_weight": 0,
            "allocations": [{"account_name": "Old Name", "percentage": 50}],
        },
    )
    assert bresp.status_code == 201, bresp.text

    resp = client.put(f"/api/accounts/{acct['id']}", json={"balance": 1000.0, "name": "New Name"})
    assert resp.status_code == 200
    assert resp.json()["name"] == "New Name"

    allocs = db.query(BucketAllocationModel).filter_by(bucket_id=bresp.json()["id"]).all()
    assert [a.account_id for a in allocs] == [acct["id"]]

    bucket_resp = client.get("/api/buckets").json()
    bucket = next(b for b in bucket_resp if b["id"] == bresp.json()["id"])
    assert [a["account_name"] for a in bucket["allocations"]] == ["New Name"]


def test_rename_to_existing_name_rejected(client):
    _create_account(client, name="Taken")
    acct = _create_account(client, name="Mover")
    resp = client.put(f"/api/accounts/{acct['id']}", json={"balance": 0, "name": "Taken"})
    assert resp.status_code == 400


def test_deposit_with_no_allocations_just_adds_balance(client):
    acct = _create_account(client, name="No Buckets", balance=100.0)
    resp = client.post(f"/api/accounts/{acct['id']}/deposit", json={"amount": 50.0})
    assert resp.status_code == 200
    assert resp.json()["balance"] == 150.0


def test_delete_account_blocked_when_allocations_exist(client):
    acct = _create_account(client, name="Linked")
    client.post(
        "/api/buckets",
        json={
            "name": "Blocks Delete",
            "is_split_routing": False,
            "global_weight": 0,
            "allocations": [{"account_name": "Linked", "percentage": 100}],
        },
    )
    resp = client.delete(f"/api/accounts/{acct['id']}")
    assert resp.status_code == 400


def test_delete_account_without_allocations_succeeds(client):
    acct = _create_account(client, name="Deletable")
    resp = client.delete(f"/api/accounts/{acct['id']}")
    assert resp.status_code == 200


def test_account_history_and_analysis(client, db, test_user_id):
    """YTD/total/specific-year % change, hand-computed against seeded
    balance_history rows spanning two years."""
    acct = _create_account(client, name="Analysis Acct", balance=1750.0)
    aid = acct["id"]
    db.query(BalanceHistoryModel).filter_by(account_id=aid).delete()
    for dt, bal in [
        (datetime(2025, 1, 15), 1000.0),
        (datetime(2025, 6, 10), 1500.0),
        (datetime(2025, 12, 20), 1200.0),
        (datetime(2026, 1, 5), 1300.0),
        (datetime(2026, 3, 10), 1100.0),
        (datetime(2026, 7, 1), 1800.0),
    ]:
        db.add(BalanceHistoryModel(
            user_id=test_user_id, account_id=aid, balance=bal, source="manual", recorded_at=dt
        ))
    db.commit()

    hist = client.get(f"/api/accounts/{aid}/history").json()
    assert len(hist["points"]) >= 6

    analysis = client.get(f"/api/accounts/{aid}/analysis", params={"year": 2026}).json()
    assert analysis["ytd"]["start"] == 1200.0
    assert analysis["ytd"]["current"] == 1750.0
    assert analysis["ytd"]["change_pct"] == round(550 / 1200 * 100, 2)
    assert analysis["total"]["start"] == 1000.0
    assert analysis["total"]["change_pct"] == 75.0

    analysis_2025 = client.get(f"/api/accounts/{aid}/analysis", params={"year": 2025}).json()
    assert analysis_2025["year"]["start"] == 1000.0
    assert analysis_2025["year"]["end"] == 1200.0
    assert analysis_2025["year"]["change_pct"] == 20.0


def test_add_backdated_balance_entry_does_not_touch_live_balance(client, db):
    """Backfilling an earlier month's balance (e.g. a HYSA statement from
    March) should only add a history point for the chart — the account's
    current balance must stay exactly what it was."""
    acct = _create_account(client, name="HYSA", balance=5000.0)
    aid = acct["id"]

    resp = client.post(
        f"/api/accounts/{aid}/history",
        json={"balance": 4200.0, "recorded_at": "2026-03-15T00:00:00"},
    )
    assert resp.status_code == 201, resp.text
    entry = resp.json()
    assert entry["balance"] == 4200.0
    assert entry["recorded_at"].startswith("2026-03-15")
    assert entry["source"] == "manual"

    live = db.query(AccountModel).filter_by(id=aid).first()
    assert live.balance == 5000.0

    hist = client.get(f"/api/accounts/{aid}/history").json()
    points = hist["points"]
    backfilled = next(p for p in points if p["id"] == entry["id"])
    assert backfilled["balance"] == 4200.0
    # The synthetic "current" point (anchoring the live balance) is untouched.
    current_point = next(p for p in points if p["source"] == "current")
    assert current_point["balance"] == 5000.0
    assert current_point["id"] is None


def test_update_backdated_balance_entry(client):
    acct = _create_account(client, name="401k", balance=10000.0)
    aid = acct["id"]
    entry = client.post(
        f"/api/accounts/{aid}/history",
        json={"balance": 8000.0, "recorded_at": "2026-02-01T00:00:00"},
    ).json()

    resp = client.put(
        f"/api/accounts/{aid}/history/{entry['id']}",
        json={"balance": 8500.0, "recorded_at": "2026-02-05T00:00:00"},
    )
    assert resp.status_code == 200
    updated = resp.json()
    assert updated["balance"] == 8500.0
    assert updated["recorded_at"].startswith("2026-02-05")


def test_delete_backdated_balance_entry(client, db):
    acct = _create_account(client, name="Deletable Hist", balance=100.0)
    aid = acct["id"]
    entry = client.post(
        f"/api/accounts/{aid}/history",
        json={"balance": 90.0, "recorded_at": "2026-01-01T00:00:00"},
    ).json()

    resp = client.delete(f"/api/accounts/{aid}/history/{entry['id']}")
    assert resp.status_code == 200

    assert db.query(BalanceHistoryModel).filter_by(id=entry["id"]).first() is None


def test_backdated_balance_entry_404s_for_wrong_account_or_entry(client):
    acct = _create_account(client, name="Owner Acct", balance=100.0)
    other = _create_account(client, name="Other Acct", balance=200.0)
    entry = client.post(
        f"/api/accounts/{acct['id']}/history",
        json={"balance": 90.0, "recorded_at": "2026-01-01T00:00:00"},
    ).json()

    # Right entry id, wrong account id in the path.
    resp = client.put(
        f"/api/accounts/{other['id']}/history/{entry['id']}",
        json={"balance": 5.0},
    )
    assert resp.status_code == 404

    resp = client.delete(f"/api/accounts/{acct['id']}/history/999999")
    assert resp.status_code == 404

    resp = client.post(f"/api/accounts/999999/history", json={"balance": 1.0, "recorded_at": "2026-01-01T00:00:00"})
    assert resp.status_code == 404


def test_backdated_balance_entry_rejects_far_future_date(client):
    """A backfill entry is meant to record a *past* balance — a meaningfully
    future recorded_at (e.g. a typo'd year) must be rejected outright."""
    acct = _create_account(client, name="Future Typo Acct", balance=100.0)
    far_future = (datetime.utcnow() + timedelta(days=30)).isoformat()

    resp = client.post(
        f"/api/accounts/{acct['id']}/history",
        json={"balance": 90.0, "recorded_at": far_future},
    )
    assert resp.status_code == 422

    # A near-future date (within the timezone-skew tolerance) is still fine.
    near_future = (datetime.utcnow() + timedelta(hours=6)).isoformat()
    resp = client.post(
        f"/api/accounts/{acct['id']}/history",
        json={"balance": 91.0, "recorded_at": near_future},
    )
    assert resp.status_code == 201


def test_update_backdated_balance_entry_rejects_far_future_date(client):
    acct = _create_account(client, name="Update Future Typo Acct", balance=100.0)
    entry = client.post(
        f"/api/accounts/{acct['id']}/history",
        json={"balance": 90.0, "recorded_at": "2026-01-01T00:00:00"},
    ).json()

    far_future = (datetime.utcnow() + timedelta(days=30)).isoformat()
    resp = client.put(
        f"/api/accounts/{acct['id']}/history/{entry['id']}",
        json={"recorded_at": far_future},
    )
    assert resp.status_code == 422


# -----------------------------------------------------------------------
# expense_mode gating — a non-investment account can't be created manually
# while in Plaid ("automated") mode; investment accounts are unaffected in
# either mode. See services/plaid_service.py's expense_mode and
# services/account_service.py's create_account.
# -----------------------------------------------------------------------


def test_any_account_can_be_added_by_hand_there_is_no_global_mode(client):
    """v0.13.0: syncing is chosen per account, so adding a hand-kept account never depends on a ledger-wide switch."""
    resp = client.post("/api/accounts", json={"name": "New Checking", "type": "Checking Acc", "balance": 0})
    assert resp.status_code == 201, resp.text


def test_create_investment_account_allowed_in_plaid_mode(client, monkeypatch):
    monkeypatch.setattr(config, "PLAID_CLIENT_ID", "instance-client-id")
    monkeypatch.setattr(config, "PLAID_SECRET", "instance-secret")
    client.put("/api/plaid/expense-mode", json={"mode": "plaid"})
    resp = client.post("/api/accounts", json={
        "name": "New 401k", "type": "401k", "balance": 0, "is_investment": True,
    })
    assert resp.status_code == 201, resp.text


def test_create_expense_account_allowed_in_manual_mode(client):
    client.put("/api/plaid/expense-mode", json={"mode": "manual"})
    resp = client.post("/api/accounts", json={"name": "Manual Checking", "type": "Checking Acc", "balance": 0})
    assert resp.status_code == 201, resp.text
