"""GET /api/expenses/export(/count) — your own transactions as a CSV file,
same filters as the Expenses tab."""
import csv
import io
from ledger_helpers import ledger_of


def _account(client, name):
    resp = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": 0})
    assert resp.status_code == 201
    return resp.json()


def _category_id(client, name, kind="expense"):
    return next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": kind}).json() if c["name"] == name)


def _txn(client, account_id, day, desc, amount=10.0, kind="expense", category_id=None):
    body = {"account_id": account_id, "date": day, "amount": amount, "description": desc, "kind": kind}
    if category_id:
        body["category_id"] = category_id
    resp = client.post("/api/expenses/transactions", json=body)
    assert resp.status_code == 201, resp.text
    return resp.json()


def _parse(csv_text):
    return list(csv.DictReader(io.StringIO(csv_text)))


def test_export_produces_a_csv_matching_the_transactions(client):
    account = _account(client, "Export Card")
    _txn(client, account["id"], "2026-08-01", "Bistro 44", amount=28.6, category_id=_category_id(client, "Groceries"))
    _txn(client, account["id"], "2026-08-02", "Payroll", amount=-2000.0, kind="income")

    resp = client.get("/api/expenses/export")
    assert resp.status_code == 200
    assert resp.headers["content-type"].startswith("text/csv")
    assert "attachment" in resp.headers["content-disposition"]
    assert ".csv" in resp.headers["content-disposition"]

    rows = _parse(resp.text)
    assert len(rows) == 2
    assert rows[0]["Date"] == "2026-08-01" and rows[0]["Description"] == "Bistro 44"
    assert rows[0]["Amount"] == "-28.60" and rows[0]["Kind"] == "expense" and rows[0]["Category"] == "Groceries"
    assert rows[0]["Account"] == "Export Card"
    assert rows[1]["Description"] == "Payroll" and rows[1]["Amount"] == "2000.00"


def test_export_respects_the_same_filters_as_the_transaction_list(client):
    account = _account(client, "Filter Card")
    other = _account(client, "Other Card")
    _txn(client, account["id"], "2026-08-05", "In range", category_id=_category_id(client, "Groceries"))
    _txn(client, account["id"], "2026-01-05", "Out of range")
    _txn(client, other["id"], "2026-08-06", "Wrong account")

    resp = client.get("/api/expenses/export", params={
        "account_id": account["id"], "start": "2026-08-01", "end": "2026-08-31"})
    rows = _parse(resp.text)
    assert [r["Description"] for r in rows] == ["In range"]


def test_export_count_matches_the_csv_row_count(client):
    account = _account(client, "Count Card")
    for i in range(5):
        _txn(client, account["id"], f"2026-08-{i + 1:02d}", f"Txn {i}")

    count = client.get("/api/expenses/export/count").json()["count"]
    rows = _parse(client.get("/api/expenses/export").text)
    assert count == 5 == len(rows)


def test_export_only_includes_this_ledgers_accounts(client, db):
    from datetime import date as date_cls
    from ledger_helpers import user_in_new_ledger
    from models.account import AccountModel
    from models.transaction import TransactionModel
    _c, other_uid, other_lid = user_in_new_ledger("exportother")
    other_account = AccountModel(user_id=other_uid, ledger_id=other_lid, name="Not Mine", type="Checking", balance=0)
    db.add(other_account); db.flush()
    db.add(TransactionModel(user_id=other_uid, account_id=other_account.id, date=date_cls(2026, 8, 1),
                            description="Secret", amount=-5.0, kind="expense", source="manual"))
    db.commit()

    rows = _parse(client.get("/api/expenses/export").text)
    assert not any(r["Description"] == "Secret" for r in rows)


def test_export_handles_no_transactions(client):
    resp = client.get("/api/expenses/export")
    assert resp.status_code == 200
    rows = _parse(resp.text)
    assert rows == []
    assert client.get("/api/expenses/export/count").json()["count"] == 0


def test_export_neutralizes_formula_injection_in_free_text_fields(client):
    """A description (user-entered or a synced Plaid merchant name) starting
    with =, +, -, @ would run as a formula if opened in Excel/Sheets — must
    come out prefixed with a leading quote so it's read as literal text."""
    account = _account(client, "=SUM(1,1)")  # account name itself is a payload too
    _txn(client, account["id"], "2026-08-01", "=cmd|'/c calc'!A0")
    _txn(client, account["id"], "2026-08-02", "@import('evil.com')")
    _txn(client, account["id"], "2026-08-03", "+1+1")
    _txn(client, account["id"], "2026-08-04", "Regular description")

    rows = _parse(client.get("/api/expenses/export").text)
    assert rows[0]["Description"] == "'=cmd|'/c calc'!A0"
    assert rows[1]["Description"] == "'@import('evil.com')"
    assert rows[2]["Description"] == "'+1+1"
    assert rows[3]["Description"] == "Regular description"  # untouched
    assert all(r["Account"] == "'=SUM(1,1)" for r in rows)
    # Amount stays a real negative number, never quote-prefixed even though
    # it starts with "-" for an expense.
    assert rows[3]["Amount"] == "-10.00"
