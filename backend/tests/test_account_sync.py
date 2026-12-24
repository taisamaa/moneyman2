"""Syncing is chosen per account (v0.13.0): a bank-linked account is Synced or By hand, switchable either way.

Pausing is instant and reversible; a paused account is skipped by the sync job and can be edited like a hand-kept one. Resuming asks the
bank for what happened meanwhile, offers to merge typed lines that match bank lines, and only flips back once the bank has answered."""
import os
import shutil
import tempfile
from datetime import date, timedelta

import pytest
from cryptography.fernet import Fernet
from sqlalchemy import create_engine

from alembic import command
from alembic.config import Config
from core import config, config as core_config, plaid_crypto
from models.account import AccountModel
from models.plaid_item import PlaidExcludedTransactionModel, PlaidItemModel
from models.transaction import TransactionModel
from services import plaid_sync_service
from ledger_helpers import ledger_of, user_in_new_ledger

TODAY = date.today()


@pytest.fixture(autouse=True)
def _encryption_key(monkeypatch):
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())


@pytest.fixture(autouse=True)
def _no_balance_refresh(fake_plaid_client):
    fake_plaid_client.accounts_get = lambda req: {"accounts": []}


def _item(db, user_id, item_id="item-s", purpose="expenses"):
    item = PlaidItemModel(user_id=user_id, ledger_id=ledger_of(user_id), item_id=item_id,
                          access_token_encrypted=plaid_crypto.encrypt_token("tok"), institution_name="Platypus Bank", status="active",
                          cursor=None, purpose=purpose)
    db.add(item)
    db.commit()
    db.refresh(item)
    return item


def _linked(db, item, plaid_id="acc-s", name="Linked Checking", type_="checking", is_investment=False):
    a = AccountModel(user_id=item.user_id, ledger_id=ledger_of(item.user_id), name=name, type=type_, balance=100.0,
                     is_plaid_linked=not is_investment, is_investment=is_investment, plaid_item_id=item.id, plaid_account_id=plaid_id)
    db.add(a)
    db.commit()
    db.refresh(a)
    return a


def _bank(account, tid, amount, name, days_ago=1, **extra):
    t = {"account_id": account.plaid_account_id, "transaction_id": tid, "amount": amount, "name": name, "merchant_name": None,
         "date": TODAY - timedelta(days=days_ago), "personal_finance_category": None, "counterparties": [], "location": {}, "pending": False}
    t.update(extra)
    return t


def _sync_returns(fake, added=None):
    fake.transactions_sync = lambda req: {"added": added or [], "modified": [], "removed": [], "has_more": False, "next_cursor": "c"}


def _history_returns(fake, lines):
    calls = []

    def get(req):
        calls.append(req)
        return {"transactions": lines, "total_transactions": len(lines)}

    fake.transactions_get = get
    return calls


def _typed(db, user_id, account, desc, amount, days_ago=1, category_id=None):
    t = TransactionModel(user_id=user_id, account_id=account.id, date=TODAY - timedelta(days=days_ago), description=desc, amount=-abs(amount),
                         kind="expense", source="manual", category_id=category_id)
    db.add(t)
    db.commit()
    db.refresh(t)
    return t


# ── pausing ──────────────────────────────────────────────────────────────────

def test_pausing_switches_to_by_hand_instantly_and_is_idempotent(client, db, test_user_id):
    a = _linked(db, _item(db, test_user_id))
    r = client.post(f"/api/accounts/{a.id}/sync/pause")
    assert r.status_code == 200, r.text
    body = r.json()
    assert (body["sync_enabled"], body["is_actively_synced"], body["is_plaid_synced"]) == (False, False, True)   # still linked, no longer syncing
    assert body["sync_paused_at"] == TODAY.isoformat()
    assert body["institution_name"] == "Platypus Bank"
    again = client.post(f"/api/accounts/{a.id}/sync/pause")
    assert again.status_code == 200 and again.json()["sync_paused_at"] == TODAY.isoformat()


def test_an_account_with_no_bank_link_cannot_be_paused_or_resumed(client):
    acct = client.post("/api/accounts", json={"name": "Cash", "type": "Checking", "balance": 0}).json()["id"]
    assert client.post(f"/api/accounts/{acct}/sync/pause").status_code == 400
    assert client.get(f"/api/accounts/{acct}/sync/resume-preview").status_code == 400
    assert client.post(f"/api/accounts/{acct}/sync/resume", json={"decisions": {}}).status_code == 400


def test_a_linked_account_lists_as_synced_with_its_bank(client, db, test_user_id):
    item = _item(db, test_user_id)
    a = _linked(db, item)
    row = next(x for x in client.get("/api/accounts").json() if x["id"] == a.id)
    assert (row["sync_enabled"], row["is_actively_synced"], row["institution_name"]) == (True, True, "Platypus Bank")


# ── a paused account is skipped by the sync, and can be edited ───────────────

def test_the_sync_skips_a_paused_account_but_keeps_feeding_the_others(client, db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    paused = _linked(db, item, "acc-p", "Paused One")
    live = _linked(db, item, "acc-l", "Live One")
    client.post(f"/api/accounts/{paused.id}/sync/pause")
    _sync_returns(fake_plaid_client, [_bank(paused, "p1", 5.0, "Coffee"), _bank(live, "l1", 6.0, "Tea")])
    plaid_sync_service.sync_item(db, item)
    assert db.query(TransactionModel).filter_by(account_id=paused.id).count() == 0
    assert db.query(TransactionModel).filter_by(account_id=live.id).count() == 1


def test_a_paused_account_can_be_typed_into_a_synced_one_cannot(client, db, test_user_id):
    a = _linked(db, _item(db, test_user_id))
    body = {"account_id": a.id, "date": TODAY.isoformat(), "description": "Cash tip", "amount": 5, "kind": "expense"}
    blocked = client.post("/api/expenses/transactions", json=body)
    assert blocked.status_code == 400 and "Switch it to By hand" in blocked.json()["detail"]
    client.post(f"/api/accounts/{a.id}/sync/pause")
    assert client.post("/api/expenses/transactions", json=body).status_code == 201


def test_a_paused_account_can_be_renamed_and_imported_into(client, db, test_user_id):
    a = _linked(db, _item(db, test_user_id))
    assert client.put(f"/api/accounts/{a.id}", json={"name": "Renamed"}).status_code == 400
    client.post(f"/api/accounts/{a.id}/sync/pause")
    assert client.put(f"/api/accounts/{a.id}", json={"name": "Renamed"}).status_code == 200
    csv = b"Date,Description,Amount,Balance\n01/15/2026,SQ *BLUE BOTTLE COFFEE,-6.50,100\n"
    r = client.post("/api/expenses/import", data={"account_id": a.id, "apply": "true"}, files={"file": ("s.csv", csv, "text/csv")})
    assert r.status_code in (200, 201), r.text


def test_there_is_no_global_mode_any_more(client, db, test_user_id):
    """Adding a hand-kept account never depends on a ledger-wide switch, and the old endpoint says where the setting went."""
    _linked(db, _item(db, test_user_id))
    assert client.post("/api/accounts", json={"name": "By hand", "type": "Checking", "balance": 0}).status_code == 201
    r = client.put("/api/plaid/expense-mode", json={"mode": "manual"})
    assert r.status_code == 400 and "per account" in r.json()["detail"]
    assert client.get("/api/plaid/expense-mode").json()["mode"] == "plaid"      # derived: a linked account is syncing


# ── resuming ─────────────────────────────────────────────────────────────────

def _paused_with_typed_line(client, db, test_user_id, fake):
    item = _item(db, test_user_id)
    a = _linked(db, item)
    client.post(f"/api/accounts/{a.id}/sync/pause")
    typed = _typed(db, test_user_id, a, "Blue Bottle Coffee", 14.50, days_ago=1)
    lines = [_bank(a, "b1", 14.50, "SQ *BLUE BOTTLE COFFEE 800555", days_ago=1, merchant_name="Blue Bottle Coffee"),
             _bank(a, "b2", 11.99, "SPOTIFY USA", days_ago=1), _bank(a, "b3", 18.40, "UBER *TRIP", days_ago=2)]
    calls = _history_returns(fake, lines)
    return a, typed, calls


def test_preview_shows_what_the_bank_recorded_and_which_typed_lines_match_and_writes_nothing(client, db, fake_plaid_client, test_user_id):
    a, typed, calls = _paused_with_typed_line(client, db, test_user_id, fake_plaid_client)
    r = client.get(f"/api/accounts/{a.id}/sync/resume-preview")
    assert r.status_code == 200, r.text
    p = r.json()
    assert len(p["incoming"]) == 3 and p["new_count"] == 2
    assert [(m["typed"]["id"], m["bank"]["id"]) for m in p["matches"]] == [(typed.id, "b1")]
    assert p["matches"][0]["bank"]["description"] == "Blue Bottle Coffee"
    # asked only for this account, from shortly before the pause
    opts = calls[0].options
    assert opts.account_ids == ["acc-s"]
    db.expire_all()
    assert db.get(AccountModel, a.id).sync_enabled is False
    assert db.query(TransactionModel).filter_by(account_id=a.id).count() == 1


def test_resuming_merges_a_matching_typed_line_by_default_and_adds_the_rest(client, db, fake_plaid_client, test_user_id):
    a, typed, _ = _paused_with_typed_line(client, db, test_user_id, fake_plaid_client)
    r = client.post(f"/api/accounts/{a.id}/sync/resume", json={"decisions": {}})
    assert r.status_code == 200, r.text
    assert (r.json()["sync_enabled"], r.json()["is_actively_synced"], r.json()["sync_paused_at"]) == (True, True, None)
    db.expire_all()
    rows = {t.external_id or "typed": t for t in db.query(TransactionModel).filter_by(account_id=a.id)}
    assert len(rows) == 3                                   # the typed line became the bank's; two new ones came in
    merged = rows["b1"]
    assert merged.id == typed.id and merged.source == "plaid"
    assert merged.description == "Blue Bottle Coffee"       # the member's name is kept
    assert merged.original_description == "SQ *BLUE BOTTLE COFFEE 800555"   # and the bank's wording, so rename rules still match
    assert {rows["b2"].description, rows["b3"].description} == {"Spotify", "Uber"}


def test_keep_both_leaves_the_typed_line_and_adds_the_banks(client, db, fake_plaid_client, test_user_id):
    a, typed, _ = _paused_with_typed_line(client, db, test_user_id, fake_plaid_client)
    r = client.post(f"/api/accounts/{a.id}/sync/resume", json={"decisions": {str(typed.id): "keep"}})
    assert r.status_code == 200
    db.expire_all()
    assert db.query(TransactionModel).filter_by(account_id=a.id).count() == 4
    assert db.get(TransactionModel, typed.id).source == "manual"


def test_a_merge_keeps_the_members_category(client, db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    a = _linked(db, item)
    client.post(f"/api/accounts/{a.id}/sync/pause")
    cat = next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": "expense"}).json() if c["name"] == "Groceries")
    typed = _typed(db, test_user_id, a, "Corner market", 22.0, category_id=cat)
    _history_returns(fake_plaid_client, [_bank(a, "m1", 22.0, "CORNER MKT #88")])
    client.post(f"/api/accounts/{a.id}/sync/resume", json={"decisions": {}})
    db.expire_all()
    assert db.get(TransactionModel, typed.id).category_id == cat


def test_only_same_amount_within_a_few_days_counts_as_a_match(client, db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    a = _linked(db, item)
    client.post(f"/api/accounts/{a.id}/sync/pause")
    _typed(db, test_user_id, a, "Lunch", 12.00, days_ago=1)
    _typed(db, test_user_id, a, "Dinner", 30.00, days_ago=1)
    _history_returns(fake_plaid_client, [_bank(a, "x1", 12.50, "DIFFERENT AMOUNT", days_ago=1), _bank(a, "x2", 30.00, "TOO FAR APART", days_ago=9)])
    p = client.get(f"/api/accounts/{a.id}/sync/resume-preview").json()
    assert p["matches"] == [] and p["new_count"] == 2


def test_one_bank_line_is_never_matched_to_two_typed_lines(client, db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    a = _linked(db, item)
    client.post(f"/api/accounts/{a.id}/sync/pause")
    _typed(db, test_user_id, a, "Coffee A", 5.0, days_ago=1)
    _typed(db, test_user_id, a, "Coffee B", 5.0, days_ago=1)
    _history_returns(fake_plaid_client, [_bank(a, "c1", 5.0, "COFFEE")])
    assert len(client.get(f"/api/accounts/{a.id}/sync/resume-preview").json()["matches"]) == 1


def test_lines_already_stored_or_deleted_before_are_not_brought_back(client, db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    a = _linked(db, item)
    db.add(TransactionModel(user_id=test_user_id, account_id=a.id, date=TODAY, description="Already here", amount=-3.0, kind="expense", source="plaid", external_id="old1"))
    db.add(PlaidExcludedTransactionModel(user_id=test_user_id, account_id=a.id, plaid_transaction_id="gone1"))
    db.commit()
    client.post(f"/api/accounts/{a.id}/sync/pause")
    _history_returns(fake_plaid_client, [_bank(a, "old1", 3.0, "ALREADY HERE", days_ago=0), _bank(a, "gone1", 4.0, "DELETED", days_ago=1), _bank(a, "new1", 5.0, "NEW ONE", days_ago=1)])
    p = client.get(f"/api/accounts/{a.id}/sync/resume-preview").json()
    assert [i["id"] for i in p["incoming"]] == ["new1"]


def test_resuming_is_idempotent_and_the_next_sync_does_not_duplicate(client, db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    a = _linked(db, item)
    client.post(f"/api/accounts/{a.id}/sync/pause")
    line = _bank(a, "z1", 7.0, "ONE LINE")
    _history_returns(fake_plaid_client, [line])
    client.post(f"/api/accounts/{a.id}/sync/resume", json={"decisions": {}})
    assert client.post(f"/api/accounts/{a.id}/sync/resume", json={"decisions": {}}).status_code == 200   # already syncing: nothing to do
    _sync_returns(fake_plaid_client, [line])                                                                # the cursor delivers it too
    plaid_sync_service.sync_item(db, item)
    assert db.query(TransactionModel).filter_by(account_id=a.id).count() == 1


def test_a_bank_that_cannot_be_reached_leaves_the_account_by_hand_and_says_what_to_do(client, db, fake_plaid_client, test_user_id):
    a = _linked(db, _item(db, test_user_id))
    client.post(f"/api/accounts/{a.id}/sync/pause")
    _typed(db, test_user_id, a, "Typed", 3.0)

    def boom(req):
        raise ConnectionError("bank is down")

    fake_plaid_client.transactions_get = boom
    for call in (lambda: client.get(f"/api/accounts/{a.id}/sync/resume-preview"), lambda: client.post(f"/api/accounts/{a.id}/sync/resume", json={"decisions": {}})):
        r = call()
        assert r.status_code == 502
        assert "not changed" in r.json()["detail"] and "bank is down" not in r.json()["detail"]    # never Plaid's raw text
    db.expire_all()
    assert db.get(AccountModel, a.id).sync_enabled is False
    assert db.query(TransactionModel).filter_by(account_id=a.id).count() == 1


def test_an_investment_account_resumes_without_any_transactions_to_fetch(client, db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id, "item-inv", purpose="investments")
    a = _linked(db, item, "inv-1", "Brokerage", "brokerage", is_investment=True)
    client.post(f"/api/accounts/{a.id}/sync/pause")

    def never(req):
        raise AssertionError("an investment account has no transactions to backfill")

    fake_plaid_client.transactions_get = never
    assert client.get(f"/api/accounts/{a.id}/sync/resume-preview").json() == {"since": (TODAY - timedelta(days=7)).isoformat(), "incoming": [], "new_count": 0, "matches": []}
    r = client.post(f"/api/accounts/{a.id}/sync/resume", json={"decisions": {}})
    assert r.status_code == 200 and r.json()["is_actively_synced"] is True


def test_a_decision_must_be_merge_or_keep(client, db, test_user_id):
    a = _linked(db, _item(db, test_user_id))
    client.post(f"/api/accounts/{a.id}/sync/pause")
    assert client.post(f"/api/accounts/{a.id}/sync/resume", json={"decisions": {"1": "delete"}}).status_code == 400


def test_a_removed_bank_connection_cannot_be_resumed(client, db, test_user_id):
    a = _linked(db, _item(db, test_user_id))
    client.post(f"/api/accounts/{a.id}/sync/pause")
    a.plaid_item_id = None   # the bank was disconnected; the account and its history stay
    db.commit()
    r = client.post(f"/api/accounts/{a.id}/sync/resume", json={"decisions": {}})
    assert r.status_code == 400 and "Link the bank again" in r.json()["detail"]


def test_another_ledgers_account_is_not_reachable(client, db, test_user_id):
    a = _linked(db, _item(db, test_user_id))
    other, _, _ = user_in_new_ledger("sync-other")
    assert other.post(f"/api/accounts/{a.id}/sync/pause").status_code == 404
    assert other.get(f"/api/accounts/{a.id}/sync/resume-preview").status_code == 404


# ── migration ────────────────────────────────────────────────────────────────

def test_migration_pauses_linked_expense_accounts_of_manual_ledgers_only(monkeypatch):
    tmp = tempfile.mkdtemp(prefix="moneyman-account-sync-")
    url = f"sqlite:///{os.path.join(tmp, 'm.db')}"

    def run(fn, rev):
        monkeypatch.setattr(core_config, "DATABASE_URL", url)
        cfg = Config("alembic.ini")
        cfg.attributes["configure_logger"] = False
        fn(cfg, rev)

    try:
        monkeypatch.delenv("PLAID_CLIENT_ID", raising=False)
        monkeypatch.delenv("PLAID_SECRET", raising=False)
        run(command.upgrade, "e1f2a3b4c5d6")
        e = create_engine(url)
        with e.begin() as c:
            x = c.exec_driver_sql
            uid = x("INSERT INTO users (username, hashed_password, is_admin, is_active, must_change_password, mfa_enabled, plaid_env) "
                    "VALUES ('u', 'x', 0, 1, 0, 0, 'sandbox')").lastrowid
            manual = x("SELECT id FROM ledgers LIMIT 1").fetchone()[0]
            x(f"UPDATE ledgers SET expense_mode = 'manual' WHERE id = {manual}")
            auto = x("INSERT INTO ledgers (name, expense_mode) VALUES ('Auto', 'plaid')").lastrowid

            def item(lid, iid, purpose):
                return x("INSERT INTO plaid_items (user_id, ledger_id, item_id, status, purpose) "
                         f"VALUES ({uid}, {lid}, '{iid}', 'active', '{purpose}')").lastrowid

            def acct(name, lid, item_id=None, plaid_id=None, inv=0):
                return x("INSERT INTO accounts (name, type, balance, user_id, ledger_id, plaid_item_id, plaid_account_id, is_investment) "
                         f"VALUES ('{name}', 'checking', 0, {uid}, {lid}, {item_id or 'NULL'}, {repr(plaid_id) if plaid_id else 'NULL'}, {inv})").lastrowid

            ids = {
                "manual_linked": acct("ML", manual, item(manual, "i1", "expenses"), "p1"),
                "manual_invest": acct("MI", manual, item(manual, "i2", "investments"), "p2", inv=1),
                "manual_hand": acct("MH", manual),
                "auto_linked": acct("AL", auto, item(auto, "i3", "expenses"), "p3"),
            }
        run(command.upgrade, "f2a3b4c5d6e7")
        with e.connect() as c:
            enabled = {n: bool(c.exec_driver_sql(f"SELECT sync_enabled FROM accounts WHERE id = {i}").fetchone()[0]) for n, i in ids.items()}
            paused_at = {n: c.exec_driver_sql(f"SELECT sync_paused_at FROM accounts WHERE id = {i}").fetchone()[0] for n, i in ids.items()}
        assert enabled == {"manual_linked": False, "manual_invest": True, "manual_hand": True, "auto_linked": True}
        assert paused_at["manual_linked"] is not None and paused_at["auto_linked"] is None
        run(command.downgrade, "e1f2a3b4c5d6")
        with e.connect() as c:
            cols = {r[1] for r in c.exec_driver_sql("PRAGMA table_info(accounts)").fetchall()}
            assert "sync_enabled" not in cols and "sync_paused_at" not in cols
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
