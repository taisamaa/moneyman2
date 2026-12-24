"""Aggregate net-worth-over-time endpoint: GET /api/accounts/net-worth-history.

Mirrors the dashboard's live net-worth rule: Plaid-linked accounts excluded
entirely, liabilities subtracted, everything else added.
"""

from datetime import datetime

from models.account import AccountModel
from models.balance_history import BalanceHistoryModel
from ledger_helpers import ledger_of


def _create_account(client, name="Test Checking", type_="Checking", balance=1000.0, **kwargs):
    payload = {"name": name, "type": type_, "balance": balance, **kwargs}
    resp = client.post("/api/accounts", json=payload)
    assert resp.status_code == 201, resp.text
    return resp.json()


def test_net_worth_history_empty_when_no_accounts(client):
    resp = client.get("/api/accounts/net-worth-history")
    assert resp.status_code == 200
    assert resp.json()["points"] == []


def test_net_worth_history_single_account_no_backfill_history(client):
    """No manual history rows at all — the series should still anchor to the
    account's live balance (one point)."""
    _create_account(client, name="Solo", balance=500.0)
    resp = client.get("/api/accounts/net-worth-history")
    assert resp.status_code == 200
    points = resp.json()["points"]
    assert len(points) == 1
    assert points[-1]["net_worth"] == 500.0


def test_net_worth_history_staggered_multiple_accounts(client, db, test_user_id):
    acct_a = _create_account(client, name="Acct A", balance=1000.0)
    acct_b = _create_account(client, name="Acct B", balance=2000.0)

    # Clear the auto-generated history rows from account creation/update so
    # we can hand-construct a clean, staggered timeline.
    db.query(BalanceHistoryModel).filter(
        BalanceHistoryModel.account_id.in_([acct_a["id"], acct_b["id"]])
    ).delete(synchronize_session=False)
    db.add_all([
        BalanceHistoryModel(user_id=test_user_id, account_id=acct_a["id"], balance=800.0,
                             source="manual", recorded_at=datetime(2026, 1, 1)),
        BalanceHistoryModel(user_id=test_user_id, account_id=acct_b["id"], balance=1500.0,
                             source="manual", recorded_at=datetime(2026, 2, 1)),
    ])
    db.commit()

    resp = client.get("/api/accounts/net-worth-history")
    assert resp.status_code == 200
    points = resp.json()["points"]
    dates = [p["date"] for p in points]
    assert dates == sorted(dates)

    # At 2026-01-01: only A has a recorded point (800), B contributes 0
    # (it has no history at/before this date yet).
    p_jan = next(p for p in points if p["date"].startswith("2026-01-01"))
    assert p_jan["net_worth"] == 800.0

    # At 2026-02-01: A still 800 (last known), B now 1500.
    p_feb = next(p for p in points if p["date"].startswith("2026-02-01"))
    assert p_feb["net_worth"] == 800.0 + 1500.0

    # Final (live-anchored) point reflects both accounts' current balances.
    assert points[-1]["net_worth"] == 1000.0 + 2000.0


def test_net_worth_history_subtracts_liabilities(client):
    _create_account(client, name="Checking", balance=1000.0)
    card = _create_account(client, name="Credit Card", balance=0.0, is_liability=True, opening_balance=300.0)
    # A liability's balance is derived, not set at creation (starts at 0.0
    # until recomputed) — a PUT with opening_balance triggers that recompute,
    # same pattern as test_liability_accounts.py::test_opening_balance_carries_forward.
    resp = client.put(f"/api/accounts/{card['id']}", json={"opening_balance": 300.0})
    assert resp.status_code == 200
    assert resp.json()["balance"] == 300.0

    resp = client.get("/api/accounts/net-worth-history")
    assert resp.status_code == 200
    points = resp.json()["points"]
    # Credit card owes 300 (opening_balance, no transactions), so net worth
    # is 1000 - 300 = 700.
    assert points[-1]["net_worth"] == 700.0


def test_net_worth_history_counts_a_bank_linked_cash_account(client, db, test_user_id):
    """A bank-linked cash account counts like any other (v0.13.0: there is no mode that hides it)."""
    acct = _create_account(client, name="Manual", balance=1000.0)

    plaid_acct = AccountModel(
        user_id=test_user_id, ledger_id=ledger_of(test_user_id),
        name="Plaid Checking",
        type="Checking",
        balance=9999.0,
        is_plaid_linked=True,
        plaid_account_id="plaid-acc-nw-history",  # a genuinely Plaid-synced account carries this
    )
    db.add(plaid_acct)
    db.commit()
    db.refresh(plaid_acct)

    resp = client.get("/api/accounts/net-worth-history")
    assert resp.status_code == 200
    points = resp.json()["points"]
    assert points[-1]["net_worth"] == 1000.0 + 9999.0
