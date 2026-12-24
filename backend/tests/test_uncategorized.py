"""v0.10.3 — nothing real is hidden. Bank lines the app can't place (an ATM withdrawal, a Plaid "transfer" it has no wording
for) land in kind `uncategorized` (the Uncategorized tab) instead of the invisible `billpay`; the user then picks what each is.
Card payments stay hidden. Changing a transaction's kind drops a category that no longer fits. See docs/planned/v0.10.3.md."""
import os
import shutil
import tempfile
from datetime import date

import pytest
from cryptography.fernet import Fernet
from sqlalchemy import create_engine

from alembic import command
from alembic.config import Config
from core import config, config as core_config
from models.transaction import TransactionModel
from services import plaid_sync_service
from test_income_credits_hysa import _make_item_account  # noqa: E402


def _bank(client, name="Checking"):
    resp = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": 0})
    assert resp.status_code == 201, resp.text
    return resp.json()["id"]


def _insert(db, user_id, account_id, amount, kind, desc, day=date(2026, 9, 10), category_id=None):
    t = TransactionModel(user_id=user_id, account_id=account_id, date=day, description=desc, amount=amount, kind=kind,
                         source="plaid", external_id=f"{kind}-{desc}-{amount}", category_id=category_id)
    db.add(t)
    db.commit()
    db.refresh(t)
    return t


def _cat(client, name, kind):
    return next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": kind}).json() if c["name"] == name)


# ── sync: what lands where ───────────────────────────────────────────────────

def test_sync_surfaces_what_it_cannot_place_and_still_hides_card_payments(db, fake_plaid_client, test_user_id, monkeypatch, client):
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())
    fake_plaid_client.accounts_get = lambda req: {"accounts": []}
    item, _ = _make_item_account(db, test_user_id)

    def t(tid, amount, name, primary):
        return {"account_id": "acc-1", "transaction_id": tid, "amount": amount, "name": name, "merchant_name": None,
                "date": date(2026, 9, 3), "personal_finance_category": {"primary": primary}}

    fake_plaid_client.transactions_sync = lambda req: {"added": [
        t("atm_out", 200.0, "ATM DEBIT 1234 MAIN ST", "TRANSFER_OUT"),
        t("atm_in", -300.0, "ATM CASH DEPOSIT", "TRANSFER_IN"),
        t("mystery", 75.0, "SOME ODD TRANSFER", "TRANSFER_OUT"),
        t("autopay", 900.0, "AUTOPAY CHASE CARD", "TRANSFER_OUT"),
    ], "modified": [], "removed": [], "has_more": False, "next_cursor": "c"}
    plaid_sync_service.sync_item(db, item)
    kinds = {r.external_id: r.kind for r in db.query(TransactionModel).all()}
    assert kinds == {"atm_out": "uncategorized", "atm_in": "income", "mystery": "uncategorized", "autopay": "billpay"}

    shown = client.get("/api/expenses/transactions", params={"kind": "uncategorized"}).json()
    assert sorted(r["description"] for r in shown) == ["ATM Debit 1234 Main St", "Some Odd Transfer"]


# ── totals ───────────────────────────────────────────────────────────────────

def test_uncategorized_is_counted_but_never_in_the_totals(client, db, test_user_id):
    acct = _bank(client)
    _insert(db, test_user_id, acct, -200.0, "uncategorized", "ATM DEBIT 1")
    _insert(db, test_user_id, acct, -75.0, "uncategorized", "ODD")
    _insert(db, test_user_id, acct, -1000.0, "expense", "Rent")
    _insert(db, test_user_id, acct, 5000.0, "income", "Pay")
    _insert(db, test_user_id, acct, -50.0, "billpay", "Autopay")
    s = client.get("/api/expenses/summary").json()
    assert s["total_expense"] == 1000.0 and s["total_income"] == 5000.0 and s["net"] == 4000.0
    assert s["uncategorized_count"] == 2 and s["uncategorized_total"] == 275.0 and s["hidden_payments_count"] == 1
    snap = client.get("/api/expenses/budgets/snapshot", params={"month": "2026-09", "view": "month"}).json()["totals"]
    assert snap["actual"] == 1000.0 and snap["net_saved"] == 4000.0


# ── the user decides ─────────────────────────────────────────────────────────

@pytest.mark.parametrize("to_kind", ["expense", "income", "credit", "hysa_to", "billpay"])
def test_the_user_can_turn_an_uncategorized_line_into_any_kind(client, db, test_user_id, to_kind):
    acct = _bank(client)
    t = _insert(db, test_user_id, acct, -200.0, "uncategorized", "ATM DEBIT 1")
    resp = client.patch(f"/api/expenses/transactions/{t.id}", json={"kind": to_kind})
    assert resp.status_code == 200 and resp.json()["kind"] == to_kind
    s = client.get("/api/expenses/summary").json()
    assert s["uncategorized_count"] == 0
    assert (s["total_expense"] == 200.0) == (to_kind == "expense")


def test_a_kind_change_drops_a_category_that_no_longer_fits_or_takes_a_fitting_one(client, db, test_user_id):
    acct = _bank(client)
    groceries = _cat(client, "Groceries", "expense")
    paycheck = _cat(client, "Paycheck", "income")
    t = _insert(db, test_user_id, acct, 120.0, "expense", "Odd", category_id=groceries)
    # expense -> credit: the expense category goes
    assert client.patch(f"/api/expenses/transactions/{t.id}", json={"kind": "credit"}).json()["category_id"] is None
    # uncategorized -> income AND a matching category in one request
    u = _insert(db, test_user_id, acct, 300.0, "uncategorized", "Deposit?")
    resp = client.patch(f"/api/expenses/transactions/{u.id}", json={"kind": "income", "category_id": paycheck})
    assert resp.status_code == 200 and resp.json()["kind"] == "income" and resp.json()["category_id"] == paycheck
    # a category of the wrong kind is still refused
    v = _insert(db, test_user_id, acct, -9.0, "uncategorized", "Thing")
    bad = client.patch(f"/api/expenses/transactions/{v.id}", json={"kind": "expense", "category_id": paycheck})
    assert bad.status_code == 400


# ── migration ────────────────────────────────────────────────────────────────

def _run(url, monkeypatch, fn, rev):
    monkeypatch.setattr(core_config, "DATABASE_URL", url)
    cfg = Config("alembic.ini")
    cfg.attributes["configure_logger"] = False
    fn(cfg, rev)


def test_migration_surfaces_buried_rows_and_downgrades(monkeypatch):
    tmp = tempfile.mkdtemp(prefix="moneyman-uncat-")
    url = f"sqlite:///{os.path.join(tmp, 'm.db')}"
    try:
        monkeypatch.delenv("PLAID_CLIENT_ID", raising=False)
        monkeypatch.delenv("PLAID_SECRET", raising=False)
        _run(url, monkeypatch, command.upgrade, "e7f8a9b0c1d2")
        e = create_engine(url)
        with e.begin() as c:
            x = c.exec_driver_sql
            uid = x("INSERT INTO users (username, hashed_password, is_admin, is_active, must_change_password, mfa_enabled, plaid_env) "
                    "VALUES ('u', 'x', 0, 1, 0, 0, 'sandbox')").lastrowid
            lid = x("SELECT id FROM ledgers LIMIT 1").fetchone()[0]
            bank = x(f"INSERT INTO accounts (name, type, balance, user_id, ledger_id) VALUES ('Chk', 'checking', 0, {uid}, {lid})").lastrowid
            card = x(f"INSERT INTO accounts (name, type, balance, user_id, ledger_id) VALUES ('Card', 'credit card', 0, {uid}, {lid})").lastrowid
            cat = x(f"INSERT INTO categories (user_id, ledger_id, name, kind, is_system) VALUES ({uid}, {lid}, 'Zzz Cash', 'expense', 0)").lastrowid

            def ins(acct, amount, kind, desc, source="plaid", primary=None, category=None):
                return x("INSERT INTO transactions (user_id, account_id, date, description, amount, kind, source, category_id, "
                         "plaid_category_primary, external_id) VALUES (?,?,?,?,?,?,?,?,?,?)",
                         (uid, acct, "2026-09-01", desc, amount, kind, source, category, primary, f"{desc}{amount}{acct}{source}")).lastrowid

            ids = {
                "xfer": ins(bank, -500.0, "billpay", "ONLINE TRANSFER TO SAV", primary="TRANSFER_OUT"),
                "loan": ins(bank, -2000.0, "billpay", "MORTGAGE PAYMENT", primary="LOAN_PAYMENTS"),
                "zelle_out": ins(bank, -900.0, "billpay", "Zelle to Landlord", primary="TRANSFER_OUT"),
                "autopay": ins(bank, -900.0, "billpay", "AUTOPAY CHASE CARD", primary="TRANSFER_OUT"),
                "atm": ins(bank, -200.0, "expense", "ATM DEBIT 1234 MAIN"),
                "atm_filed": ins(bank, -40.0, "expense", "ATM DEBIT 99 ELM", category=cat),
                "manual": ins(bank, -10.0, "billpay", "odd", source="manual", primary="TRANSFER_OUT"),
                "card": ins(card, 400.0, "billpay", "PAYMENT THANK YOU", primary="TRANSFER_IN"),
            }
        _run(url, monkeypatch, command.upgrade, "f8a9b0c1d2e3")
        with e.connect() as c:
            got = {n: c.exec_driver_sql("SELECT kind FROM transactions WHERE id = ?", (i,)).fetchone()[0] for n, i in ids.items()}
        assert got == {"xfer": "uncategorized", "loan": "uncategorized", "zelle_out": "expense", "autopay": "billpay",
                       "atm": "uncategorized", "atm_filed": "expense", "manual": "billpay", "card": "billpay"}
        _run(url, monkeypatch, command.downgrade, "e7f8a9b0c1d2")
        with e.connect() as c:
            assert c.exec_driver_sql("SELECT kind FROM transactions WHERE id = ?", (ids["xfer"],)).fetchone()[0] == "billpay"
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
