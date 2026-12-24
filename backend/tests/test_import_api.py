"""Import endpoints end-to-end: multipart upload -> preview (apply=false) vs.
commit (apply=true), for both the bank-statement importer and the Fidelity
investment importer."""

import io

from core import config


def _account(client, name="Import Target", balance=100.0, type_="Checking"):
    resp = client.post("/api/accounts", json={"name": name, "type": type_, "balance": balance})
    assert resp.status_code == 201, resp.text
    return resp.json()


def _upload(client, path, form, filename, content):
    files = {"file": (filename, io.BytesIO(content.encode()), "text/csv")}
    return client.post(path, data=form, files=files)


# ---------------------------------------------------------------------------
# Bank statement import
# ---------------------------------------------------------------------------

def test_statement_import_preview_does_not_change_balance(client):
    acct = _account(client, balance=100.0)
    csv_content = "Date,Description,Amount,Balance\n01/15/2026,Coffee,-5.25,994.75\n"
    resp = _upload(
        client, "/api/import/statement",
        {"account_id": acct["id"], "apply": "false"},
        "statement.csv", csv_content,
    )
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body["applied"] is False
    assert body["statement_balance"] == 994.75
    assert body["previous_balance"] == 100.0

    accts = client.get("/api/accounts").json()
    updated = next(a for a in accts if a["id"] == acct["id"])
    assert updated["balance"] == 100.0  # unchanged — preview only


def test_statement_import_apply_updates_balance(client):
    acct = _account(client, balance=100.0)
    csv_content = "Date,Description,Amount,Balance\n01/15/2026,Coffee,-5.25,994.75\n"
    resp = _upload(
        client, "/api/import/statement",
        {"account_id": acct["id"], "apply": "true"},
        "statement.csv", csv_content,
    )
    assert resp.status_code == 200, resp.text
    assert resp.json()["applied"] is True
    assert resp.json()["balance_updated"] is True

    accts = client.get("/api/accounts").json()
    updated = next(a for a in accts if a["id"] == acct["id"])
    assert updated["balance"] == 994.75


def test_a_hand_kept_account_can_always_take_a_statement_import_there_is_no_global_mode(client):
    acct = _account(client, balance=100.0)
    csv_content = "Date,Description,Amount,Balance\n01/15/2026,Coffee,-5.25,994.75\n"
    resp = _upload(
        client, "/api/import/statement",
        {"account_id": acct["id"], "apply": "false"},
        "statement.csv", csv_content,
    )
    assert resp.status_code in (200, 201), resp.text


def test_statement_import_unsupported_format_rejected(client):
    """_detect_format is deliberately tolerant (it'll treat anything with a
    comma/tab/semicolon on its first line as CSV), so this needs content with
    none of those delimiters to actually hit the unsupported-format path."""
    acct = _account(client)
    resp = _upload(
        client, "/api/import/statement",
        {"account_id": acct["id"], "apply": "false"},
        "notes.txt", "just some plain text with no delimiters at all",
    )
    assert resp.status_code == 400


def test_statement_import_missing_account_404(client):
    resp = _upload(
        client, "/api/import/statement",
        {"account_id": 999999, "apply": "false"},
        "statement.csv", "Date,Amount,Balance\n01/15/2026,-5,100\n",
    )
    assert resp.status_code == 404


# ---------------------------------------------------------------------------
# Fidelity investment import
# ---------------------------------------------------------------------------

_FIDELITY_CSV = (
    "\"Symbol\",\"Description\",\"Quantity\",\"Last Price\",\"Current Value\","
    "\"Cost Basis\",\"Cost Basis Per Share\"\n"
    "\"AAPL\",\"APPLE INC\",\"10\",\"$200.00\",\"$2,000.00\",\"$1,000.00\",\"$100.00\"\n"
    "\"VTI\",\"VANGUARD TOTAL STOCK\",\"5\",\"$300.00\",\"$1,500.00\",\"$1,250.00\",\"$250.00\"\n"
)


def test_investment_import_preview_creates_nothing(client, db):
    from models.holding import HoldingModel

    acct = _account(client, name="Brokerage")
    resp = _upload(
        client, f"/api/investments/{acct['id']}/import",
        {"apply": "false"}, "positions.csv", _FIDELITY_CSV,
    )
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body["position_count"] == 2
    assert db.query(HoldingModel).filter_by(account_id=acct["id"]).count() == 0


def test_investment_import_apply_seeds_holdings_and_marks_investment(client, db):
    from models.holding import HoldingModel

    acct = _account(client, name="Brokerage2")
    resp = _upload(
        client, f"/api/investments/{acct['id']}/import",
        {"apply": "true"}, "positions.csv", _FIDELITY_CSV,
    )
    assert resp.status_code == 200, resp.text
    assert resp.json()["created_lots"] == 2

    holdings = db.query(HoldingModel).filter_by(account_id=acct["id"]).all()
    assert {h.ticker for h in holdings} == {"AAPL", "VTI"}

    accts = client.get("/api/accounts").json()
    updated = next(a for a in accts if a["id"] == acct["id"])
    assert updated["is_investment"] is True


def test_investment_import_missing_account_404(client):
    resp = _upload(
        client, "/api/investments/999999/import",
        {"apply": "false"}, "positions.csv", _FIDELITY_CSV,
    )
    assert resp.status_code == 404
