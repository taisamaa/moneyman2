"""Recurring-charge detection: GET /api/expenses/recurring and dismissal.

Dates are built relative to date.today() throughout — the detector's
"still active" rule depends on how long ago the last occurrence was, so a
hardcoded date would silently stop passing as the app's fictitious "today"
moves forward between sessions.
"""
from datetime import date, timedelta
from ledger_helpers import ledger_of


def _account(client, name="Recurring Card"):
    resp = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": 0})
    assert resp.status_code == 201
    return resp.json()


def _txn(client, account_id, day: date, desc, amount, kind="expense"):
    resp = client.post("/api/expenses/transactions", json={
        "account_id": account_id, "date": day.isoformat(), "amount": amount, "description": desc, "kind": kind,
    })
    assert resp.status_code == 201, resp.text
    return resp.json()


def _monthly_charges(client, account_id, desc, amount, months, start_months_ago):
    """[months] occurrences of the same charge, ~30 days apart, most recent
    [start_months_ago - months*30 ... ] ending near start_months_ago."""
    today = date.today()
    for i in range(months):
        day = today - timedelta(days=start_months_ago + (months - 1 - i) * 30)
        _txn(client, account_id, day, desc, amount)


def _recurring(client, kind="expense"):
    resp = client.get("/api/expenses/recurring", params={"kind": kind})
    assert resp.status_code == 200, resp.text
    return resp.json()


def test_a_consistent_monthly_charge_is_detected(client):
    account = _account(client)
    _monthly_charges(client, account["id"], "StreamPlus", 15.99, months=4, start_months_ago=0)

    rows = _recurring(client)
    row = next(r for r in rows if r["merchant_normalized"] == "streamplus")
    assert row["frequency"] == "monthly"
    assert row["average_amount"] == 15.99
    assert row["occurrences"] == 4
    assert row["annual_total"] == round(15.99 * 12, 2)


def test_a_single_occurrence_is_not_recurring(client):
    account = _account(client)
    _txn(client, account["id"], date.today(), "One Time Purchase", 40.0)
    assert _recurring(client) == []


def test_wildly_varying_amounts_are_not_treated_as_recurring(client):
    account = _account(client)
    today = date.today()
    for i, amount in enumerate([10.0, 85.0, 22.0, 60.0]):
        _txn(client, account["id"], today - timedelta(days=(3 - i) * 30), "Variable Merchant", amount)
    assert _recurring(client) == []


def test_irregular_spacing_is_not_treated_as_recurring(client):
    account = _account(client)
    today = date.today()
    for offset in [0, 9, 55, 61]:  # no consistent gap
        _txn(client, account["id"], today - timedelta(days=offset), "Irregular Merchant", 20.0)
    assert _recurring(client) == []


def test_weekly_and_yearly_frequencies_are_classified(client):
    account = _account(client)
    today = date.today()
    for i in range(4):
        _txn(client, account["id"], today - timedelta(days=(3 - i) * 7), "Weekly Cleaner", 25.0)
    for i in range(2):
        _txn(client, account["id"], today - timedelta(days=(1 - i) * 365), "Annual Renewal", 120.0)

    rows = {r["merchant_normalized"]: r for r in _recurring(client)}
    assert rows["weekly cleaner"]["frequency"] == "weekly"
    assert rows["annual renewal"]["frequency"] == "yearly"
    assert rows["annual renewal"]["annual_total"] == 120.0


def test_a_charge_that_stopped_long_ago_is_not_shown(client):
    account = _account(client)
    today = date.today()
    # Monthly charges that stopped ~200 days ago — long lapsed for a ~30-day cadence.
    for i in range(4):
        _txn(client, account["id"], today - timedelta(days=200 + (3 - i) * 30), "Cancelled Gym", 44.0)
    assert _recurring(client) == []


def test_next_expected_extrapolates_from_the_last_occurrence(client):
    account = _account(client)
    today = date.today()
    _monthly_charges(client, account["id"], "Phone Bill", 60.0, months=3, start_months_ago=2)
    row = next(r for r in _recurring(client) if r["merchant_normalized"] == "phone bill")
    expected_next = date.fromisoformat(row["last_seen"]) + timedelta(days=30)
    assert date.fromisoformat(row["next_expected"]) == expected_next


def test_most_common_category_is_reported(client):
    account = _account(client)
    today = date.today()
    groceries = next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": "expense"}).json() if c["name"] == "Groceries")
    for i in range(3):
        day = today - timedelta(days=(2 - i) * 30)
        client.post("/api/expenses/transactions", json={
            "account_id": account["id"], "date": day.isoformat(), "amount": 30.0,
            "description": "Recurring With Category", "kind": "expense", "category_id": groceries,
        })
    row = next(r for r in _recurring(client) if r["merchant_normalized"] == "recurring with category")
    assert row["category_name"] == "Groceries"


def test_income_is_scoped_separately_from_expense(client):
    account = _account(client)
    today = date.today()
    for i in range(3):
        _txn(client, account["id"], today - timedelta(days=(2 - i) * 14), "Payroll Co", 2500.0, kind="income")
    assert _recurring(client, kind="expense") == []
    income_rows = _recurring(client, kind="income")
    assert income_rows[0]["merchant_normalized"] == "payroll co"
    assert income_rows[0]["frequency"] == "biweekly"


def test_dismiss_hides_a_merchant_and_undismiss_restores_it(client):
    account = _account(client)
    _monthly_charges(client, account["id"], "False Positive Co", 20.0, months=3, start_months_ago=0)
    assert any(r["merchant_normalized"] == "false positive co" for r in _recurring(client))

    resp = client.post("/api/expenses/recurring/dismiss", json={"merchant_normalized": "false positive co", "kind": "expense"})
    assert resp.status_code == 201
    assert not any(r["merchant_normalized"] == "false positive co" for r in _recurring(client))

    # dismissing again is a harmless no-op, not an error
    assert client.post("/api/expenses/recurring/dismiss", json={"merchant_normalized": "false positive co", "kind": "expense"}).status_code == 201

    resp = client.delete("/api/expenses/recurring/dismiss", params={"merchant_normalized": "false positive co", "kind": "expense"})
    assert resp.status_code == 200
    assert any(r["merchant_normalized"] == "false positive co" for r in _recurring(client))


def test_dismissal_is_scoped_by_kind(client):
    account = _account(client)
    today = date.today()
    for i in range(3):
        day = today - timedelta(days=(2 - i) * 30)
        _txn(client, account["id"], day, "Same Name Co", 20.0, kind="expense")
        _txn(client, account["id"], day, "Same Name Co", 500.0, kind="income")

    client.post("/api/expenses/recurring/dismiss", json={"merchant_normalized": "same name co", "kind": "expense"})
    assert _recurring(client, kind="expense") == []
    assert len(_recurring(client, kind="income")) == 1


def test_recurring_only_includes_this_ledgers_accounts(client, db):
    from models.account import AccountModel
    from models.transaction import TransactionModel
    from ledger_helpers import user_in_new_ledger
    _c, other_uid, other_lid = user_in_new_ledger("recurringother")
    other_account = AccountModel(user_id=other_uid, ledger_id=other_lid, name="Not Mine", type="Checking", balance=0)
    db.add(other_account); db.flush()
    today = date.today()
    for i in range(3):
        db.add(TransactionModel(
            user_id=other_uid, account_id=other_account.id, date=today - timedelta(days=(2 - i) * 30),
            description="Secret Subscription", amount=-9.99, kind="expense", source="manual",
            merchant_normalized="secret subscription",
        ))
    db.commit()

    assert not any(r["merchant_normalized"] == "secret subscription" for r in _recurring(client))


def test_rejects_an_invalid_kind(client):
    assert client.get("/api/expenses/recurring", params={"kind": "billpay"}).status_code == 400
    assert client.post("/api/expenses/recurring/dismiss", json={"merchant_normalized": "x", "kind": "billpay"}).status_code == 400
