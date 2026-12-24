"""v0.10.3 — stop hiding real money. Inbound transfers/deposits are income; inbound Zelle/Venmo are credits (offset
spend, not income); Fidelity brokerage moves (FID BKG SVC = the HYSA) are From/To HYSA and never touch Net saved, only
the carry-over. Covers the classifier (statement + Plaid paths), the summary and budget-snapshot totals, and the
reclassification migration. See docs/planned/v0.10.3.md."""
import os
import shutil
import tempfile
from datetime import date

import pytest
from cryptography.fernet import Fernet
from sqlalchemy import create_engine

from alembic import command
from alembic.config import Config
from core import config, config as core_config, plaid_crypto
from models.account import AccountModel
from models.plaid_item import PlaidItemModel
from models.transaction import TransactionModel
from services import plaid_sync_service
from services.expense_import_service import _infer_kind
from services.plaid_sync_service import _classify_kind
from ledger_helpers import ledger_of


# ── the classifier, statement-import path ────────────────────────────────────

@pytest.mark.parametrize("desc,amount,expected", [
    ("FID BKG SVC LLC DES:MONEYLINE", 2000.0, "hysa_from"),
    ("FID BKG SVC LLC******1234", -1500.0, "hysa_to"),
    ("fid bkg svc llc", 10.0, "hysa_from"),
    ("Zelle payment from Mom 12345", 80.0, "credit"),
    ("VENMO CASHOUT 9988", 35.5, "credit"),
    ("Zelle payment to Landlord", -900.0, "expense"),   # outbound P2P is a normal expense
    ("VENMO PAYMENT 77", -20.0, "expense"),
    ("MSPBNA ACH TRANSFER", 7800.0, "income"),
    ("ATM CASH DEPOSIT", 300.0, "income"),
    ("ATM DEBIT 1234 MAIN ST", -200.0, "uncategorized"),
    ("ATM WITHDRAWAL 55 ELM", -100.0, "uncategorized"),
])
def test_bank_account_kinds(desc, amount, expected):
    assert _infer_kind(desc, amount, is_credit_card=False) == expected


def test_card_statements_are_unaffected_by_the_bank_rules():
    # On a card, a positive non-payment line is a "credit" and a payment is billpay, whatever the wording.
    assert _infer_kind("FID BKG SVC LLC", 50.0, is_credit_card=True) == "credit"
    assert _infer_kind("Zelle thing", 50.0, is_credit_card=True) == "credit"
    assert _infer_kind("CAPITAL ONE MOBILE PYMT", 500.0, is_credit_card=True) == "billpay"


# ── the Plaid path ───────────────────────────────────────────────────────────

def _plaid(name, primary):
    return {"name": name, "merchant_name": None, "personal_finance_category": {"primary": primary} if primary else None}


@pytest.mark.parametrize("desc,primary,amount,card,expected", [
    ("MSPBNA ACH TRANSFER", "TRANSFER_IN", 7800.0, False, "income"),
    ("ATM CASH DEPOSIT", "TRANSFER_IN", 300.0, False, "income"),
    ("ONLINE TRANSFER TO SAV", "TRANSFER_OUT", -500.0, False, "uncategorized"),   # can't place it: shown, user decides
    ("MORTGAGE PAYMENT", "LOAN_PAYMENTS", -2000.0, False, "uncategorized"),
    ("ATM DEBIT 1234 MAIN ST", "TRANSFER_OUT", -200.0, False, "uncategorized"),
    ("ATM CASH DEPOSIT", None, 300.0, False, "income"),
    ("ATM DEBIT 1234 MAIN ST", None, -200.0, False, "uncategorized"),
    ("AUTOPAY CHASE CARD", "TRANSFER_OUT", -900.0, False, "billpay"),            # card-payment wording stays hidden
    ("FID BKG SVC LLC", "TRANSFER_IN", 2000.0, False, "hysa_from"),         # our wording beats Plaid's generic label
    ("FID BKG SVC LLC", "TRANSFER_OUT", -1500.0, False, "hysa_to"),
    ("Zelle payment from Mom", "TRANSFER_IN", 80.0, False, "credit"),
    ("Zelle payment to Landlord", "TRANSFER_OUT", -900.0, False, "expense"),  # paying someone is spending
    ("PAYMENT THANK YOU", "TRANSFER_IN", 400.0, True, "billpay"),            # a card payment, as before
    ("Payroll", "INCOME", 3000.0, False, "income"),
    ("Starbucks", None, -4.5, False, "expense"),
])
def test_plaid_classification(desc, primary, amount, card, expected):
    assert _classify_kind(_plaid(desc, primary), amount, card) == expected


def _make_item_account(db, user_id):
    item = PlaidItemModel(user_id=user_id, ledger_id=ledger_of(user_id), item_id="i-1", institution_name="Bank",
                          access_token_encrypted=plaid_crypto.encrypt_token("tok"), status="active", cursor=None)
    db.add(item)
    db.commit()
    acct = AccountModel(user_id=user_id, ledger_id=ledger_of(user_id), name="Plaid Checking", type="checking", balance=0.0,
                        is_plaid_linked=True, plaid_item_id=item.id, plaid_account_id="acc-1")
    db.add(acct)
    db.commit()
    return item, acct


def test_sync_stores_the_new_kinds_end_to_end(db, fake_plaid_client, test_user_id, monkeypatch):
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())
    fake_plaid_client.accounts_get = lambda req: {"accounts": []}
    item, acct = _make_item_account(db, test_user_id)

    def t(tid, amount, name, primary):
        return {"account_id": "acc-1", "transaction_id": tid, "amount": amount, "name": name, "merchant_name": None,
                "date": date(2026, 9, 3), "personal_finance_category": {"primary": primary}}

    # Plaid: negative amount = money IN.
    fake_plaid_client.transactions_sync = lambda req: {"added": [
        t("a", -7800.0, "MSPBNA ACH TRANSFER", "TRANSFER_IN"),
        t("b", -300.0, "ATM CASH DEPOSIT", "TRANSFER_IN"),
        t("c", -80.0, "Zelle payment from Mom", "TRANSFER_IN"),
        t("d", -2000.0, "FID BKG SVC LLC", "TRANSFER_IN"),
        t("e", 1500.0, "FID BKG SVC LLC", "TRANSFER_OUT"),
        t("f", 500.0, "ONLINE TRANSFER TO SAV", "TRANSFER_OUT"),
    ], "modified": [], "removed": [], "has_more": False, "next_cursor": "c1"}
    plaid_sync_service.sync_item(db, item)

    kinds = {r.external_id: (r.kind, r.amount) for r in db.query(TransactionModel).all()}
    assert kinds == {
        "a": ("income", 7800.0), "b": ("income", 300.0), "c": ("credit", 80.0),
        "d": ("hysa_from", 2000.0), "e": ("hysa_to", -1500.0), "f": ("uncategorized", -500.0),
    }


# ── totals ───────────────────────────────────────────────────────────────────

def _bank_account(client, name="Checking"):
    resp = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": 0})
    assert resp.status_code == 201, resp.text
    return resp.json()["id"]


def _insert(db, user_id, account_id, day, amount, kind, desc="t"):
    db.add(TransactionModel(user_id=user_id, account_id=account_id, date=day, description=desc, amount=amount, kind=kind,
                            source="plaid", external_id=f"{kind}-{desc}-{day}-{amount}"))
    db.commit()


def _seed_month(client, db, test_user_id):
    acct = _bank_account(client)
    d = date(2026, 9, 10)
    _insert(db, test_user_id, acct, d, 7800.0, "income", "MSPBNA")
    _insert(db, test_user_id, acct, d, 120.0, "credit", "Zelle mom")
    _insert(db, test_user_id, acct, d, -1000.0, "expense", "Rent")
    _insert(db, test_user_id, acct, d, 2000.0, "hysa_from", "FID BKG SVC")
    _insert(db, test_user_id, acct, d, -500.0, "hysa_to", "FID BKG SVC")
    _insert(db, test_user_id, acct, d, -50.0, "billpay", "hidden")
    return acct


def test_expense_summary_net_includes_credits_and_reports_hysa_separately(client, db, test_user_id):
    _seed_month(client, db, test_user_id)
    s = client.get("/api/expenses/summary").json()
    assert s["total_income"] == 7800.0 and s["total_expense"] == 1000.0 and s["total_credits"] == 120.0
    assert s["net"] == 6920.0                       # income + credits - expenses; HYSA and billpay excluded
    assert s["hysa_from"] == 2000.0 and s["hysa_to"] == 500.0


def test_budget_snapshot_net_saved_and_next_month_start(client, db, test_user_id):
    _seed_month(client, db, test_user_id)
    totals = client.get("/api/expenses/budgets/snapshot", params={"month": "2026-09", "view": "month"}).json()["totals"]
    assert totals["income"] == 7800.0 and totals["credits"] == 120.0
    assert totals["net_saved"] == 6920.0            # 7800 + 120 - 1000
    assert totals["hysa_from"] == 2000.0 and totals["hysa_to"] == 500.0
    assert totals["next_month_start"] == 8420.0     # saved + from HYSA - to HYSA


def test_hysa_lines_are_listed_by_kind_and_other_months_do_not_leak(client, db, test_user_id):
    acct = _seed_month(client, db, test_user_id)
    _insert(db, test_user_id, acct, date(2026, 10, 2), -999.0, "hysa_to", "FID BKG SVC")
    rows = client.get("/api/expenses/transactions", params={"kind": "hysa_to"}).json()
    assert sorted(r["amount"] for r in rows) == [-999.0, -500.0]
    sept = client.get("/api/expenses/budgets/snapshot", params={"month": "2026-09", "view": "month"}).json()["totals"]
    assert sept["hysa_to"] == 500.0


def test_a_transaction_can_be_moved_into_and_out_of_the_new_kinds(client, db, test_user_id):
    acct = _bank_account(client)
    _insert(db, test_user_id, acct, date(2026, 9, 1), 80.0, "income", "Zelle from Dad")
    txn = client.get("/api/expenses/transactions").json()[0]
    resp = client.patch(f"/api/expenses/transactions/{txn['id']}", json={"kind": "credit"})
    assert resp.status_code == 200 and resp.json()["kind"] == "credit"
    assert client.patch(f"/api/expenses/transactions/{txn['id']}", json={"kind": "bogus"}).status_code == 400


# ── the migration ────────────────────────────────────────────────────────────

def _run(db_url, monkeypatch, fn, revision):
    monkeypatch.setattr(core_config, "DATABASE_URL", db_url)
    cfg = Config("alembic.ini")
    cfg.attributes["configure_logger"] = False
    fn(cfg, revision)


@pytest.fixture
def migrated_url(monkeypatch):
    monkeypatch.delenv("PLAID_CLIENT_ID", raising=False)
    monkeypatch.delenv("PLAID_SECRET", raising=False)
    tmp = tempfile.mkdtemp(prefix="moneyman-reclass-")
    url = f"sqlite:///{os.path.join(tmp, 'm.db')}"
    _run(url, monkeypatch, command.upgrade, "c5d6e7f8a9b0")
    yield url
    shutil.rmtree(tmp, ignore_errors=True)


def test_migration_reclassifies_existing_rows_and_downgrades(migrated_url, monkeypatch):
    e = create_engine(migrated_url)
    with e.begin() as c:
        x = c.exec_driver_sql
        uid = x("INSERT INTO users (username, hashed_password, is_admin, is_active, must_change_password, mfa_enabled, plaid_env) "
                "VALUES ('u', 'x', 0, 1, 0, 0, 'sandbox')").lastrowid
        lid = x("SELECT id FROM ledgers LIMIT 1").fetchone()
        lid = lid[0] if lid else x("INSERT INTO ledgers (name, is_default) VALUES ('Default', 1)").lastrowid
        bank = x(f"INSERT INTO accounts (name, type, balance, user_id, ledger_id) VALUES ('Chk', 'checking', 0, {uid}, {lid})").lastrowid
        card = x(f"INSERT INTO accounts (name, type, balance, user_id, ledger_id) VALUES ('Card', 'credit card', 0, {uid}, {lid})").lastrowid
        cat = x(f"INSERT INTO categories (user_id, ledger_id, name, kind, is_system) VALUES ({uid}, {lid}, 'Zzz Test Income', 'income', 0)").lastrowid

        def ins(acct, amount, kind, desc, source="plaid", primary=None, category=None):
            return x(
                "INSERT INTO transactions (user_id, account_id, date, description, amount, kind, source, category_id, "
                "plaid_category_primary, external_id) VALUES (?,?,?,?,?,?,?,?,?,?)",
                (uid, acct, "2026-09-01", desc, amount, kind, source, category, primary, f"{desc}{amount}{acct}{source}"),
            ).lastrowid

        ids = {
            "ach": ins(bank, 7800.0, "billpay", "MSPBNA ACH TRANSFER", primary="TRANSFER_IN"),
            "atm": ins(bank, 300.0, "billpay", "ATM CASH DEPOSIT", primary="TRANSFER_IN"),
            "zelle_in": ins(bank, 80.0, "income", "Zelle from Mom", category=cat),
            "zelle_out": ins(bank, -900.0, "expense", "Zelle to Landlord"),
            "fid_in": ins(bank, 2000.0, "billpay", "FID BKG SVC LLC", primary="TRANSFER_IN"),
            "fid_out": ins(bank, -1500.0, "expense", "FID BKG SVC LLC"),
            "payroll": ins(bank, 3000.0, "income", "ACME PAYROLL"),
            "manual": ins(bank, 5.0, "income", "Zelle by hand", source="manual"),
            "card_payment": ins(card, 400.0, "billpay", "PAYMENT THANK YOU", primary="TRANSFER_IN"),
            "card_fid": ins(card, 9.0, "credit", "FID BKG SVC LLC"),
        }

    _run(migrated_url, monkeypatch, command.upgrade, "d6e7f8a9b0c1")
    with e.connect() as c:
        got = {n: c.exec_driver_sql("SELECT kind, category_id FROM transactions WHERE id = ?", (i,)).fetchone() for n, i in ids.items()}
    assert got["ach"][0] == "income" and got["atm"][0] == "income"
    assert got["zelle_in"] == ("credit", None)                     # income -> credit, category dropped
    assert got["zelle_out"][0] == "expense"                        # outbound P2P untouched
    assert got["fid_in"][0] == "hysa_from" and got["fid_out"] == ("hysa_to", None)
    assert got["payroll"][0] == "income"
    assert got["manual"][0] == "income"                            # hand-entered rows are never reclassified
    assert got["card_payment"][0] == "billpay" and got["card_fid"][0] == "credit"   # card accounts untouched

    _run(migrated_url, monkeypatch, command.downgrade, "c5d6e7f8a9b0")
    with e.connect() as c:
        assert {r[0] for r in c.exec_driver_sql("SELECT kind FROM transactions WHERE description LIKE 'FID BKG%' AND account_id = (SELECT id FROM accounts WHERE name = 'Chk')").fetchall()} == {"billpay"}
