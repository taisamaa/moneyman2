"""v0.13.6: a bank-synced transaction shows the day the purchase was made (Plaid's authorized_date), not the day it posted.
Covers new lines, bank updates, lines already stored under the old behaviour, what the API returns, and the migration."""
import os
import tempfile
from datetime import date

import pytest
from alembic import command
from alembic.config import Config
from cryptography.fernet import Fernet
from sqlalchemy import create_engine

from core import config, config as core_config
from models.transaction import TransactionModel
from services import plaid_sync_service
from test_plaid_sync import _make_account, _make_item, _sync_response, _txn  # noqa: F401  (the same helpers the sync tests use)


@pytest.fixture(autouse=True)
def _encryption_key(monkeypatch):
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())


@pytest.fixture(autouse=True)
def _mock_balance_refresh(fake_plaid_client):
    fake_plaid_client.accounts_get = lambda req: {"accounts": []}


POSTED, MADE = date(2026, 12, 1), date(2026, 11, 29)


def _bank_txn(account, tid, authorized=MADE, posted=POSTED, pending=False):
    t = _txn(account.plaid_account_id, tid, 25.0, "Pizza Place", date_=posted)
    t["authorized_date"] = authorized
    t["pending"] = pending
    return t


def _only(db, tid):
    return db.query(TransactionModel).filter_by(external_id=tid).one()


def test_a_new_line_takes_the_purchase_date_and_keeps_the_posted_date(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[_bank_txn(account, "t1")])

    plaid_sync_service.sync_item(db, item)

    row = _only(db, "t1")
    assert row.date == MADE and row.posted_date == POSTED


def test_a_line_without_an_authorized_date_keeps_the_date_the_bank_sent(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[_bank_txn(account, "t1", authorized=None)])

    plaid_sync_service.sync_item(db, item)

    assert _only(db, "t1").date == POSTED


def test_a_pending_line_has_no_posted_date_until_it_settles(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = lambda req: _sync_response(
        added=[_bank_txn(account, "t1", authorized=MADE, posted=date(2026, 11, 29), pending=True)])
    plaid_sync_service.sync_item(db, item)
    assert _only(db, "t1").date == MADE and _only(db, "t1").posted_date is None

    # It settles: the bank sends the update with the posted date.
    fake_plaid_client.transactions_sync = lambda req: _sync_response(modified=[_bank_txn(account, "t1")], next_cursor="c2")
    plaid_sync_service.sync_item(db, item)

    row = _only(db, "t1")
    assert row.date == MADE and row.posted_date == POSTED


def test_lines_stored_before_this_version_are_corrected_when_the_history_is_read_again(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    # Stored the old way: the posted date, no posted_date.
    for tid in ("old", "edited", "same"):
        db.add(TransactionModel(user_id=test_user_id, account_id=account.id, date=POSTED, description="Pizza Place", amount=-25.0,
                                kind="expense", source="plaid", external_id=tid))
    db.commit()
    # The member moved one line to another day by hand.
    _only(db, "edited").date = date(2026, 11, 20)
    db.commit()
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[
        _bank_txn(account, "old"),
        _bank_txn(account, "edited"),
        _bank_txn(account, "same", authorized=POSTED),     # bought and posted the same day: nothing to move
    ])

    plaid_sync_service.sync_item(db, item)

    assert (_only(db, "old").date, _only(db, "old").posted_date) == (MADE, POSTED)
    assert _only(db, "edited").date == date(2026, 11, 20)  # the member's own date is never overwritten
    assert (_only(db, "same").date, _only(db, "same").posted_date) == (POSTED, POSTED)
    assert db.query(TransactionModel).count() == 3          # nothing was added twice


def test_the_api_gives_the_posted_date_only_when_it_differs(client, db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[
        _bank_txn(account, "differs"), _bank_txn(account, "same", authorized=POSTED)])
    plaid_sync_service.sync_item(db, item)

    rows = {r["description"]: r for r in client.get("/api/expenses/transactions?limit=50").json()}
    by_id = {t.external_id: t for t in db.query(TransactionModel)}
    got = {t.external_id: next(r for r in client.get("/api/expenses/transactions?limit=50").json() if r["id"] == t.id) for t in by_id.values()}
    assert got["differs"]["date"] == MADE.isoformat() and got["differs"]["posted_date"] == POSTED.isoformat()
    assert got["same"]["date"] == POSTED.isoformat() and got["same"]["posted_date"] is None
    assert rows  # the list itself answered


def test_migration_adds_the_column_clears_expense_bank_positions_and_round_trips(monkeypatch):
    url = f"sqlite:///{os.path.join(tempfile.mkdtemp(prefix='moneyman-purchase-date-'), 'm.db')}"

    def run(fn, rev):
        monkeypatch.setattr(core_config, "DATABASE_URL", url)
        cfg = Config("alembic.ini")
        cfg.attributes["configure_logger"] = False
        fn(cfg, rev)

    monkeypatch.delenv("PLAID_CLIENT_ID", raising=False)
    monkeypatch.delenv("PLAID_SECRET", raising=False)
    run(command.upgrade, "e0f1a2b3c4d6")
    e = create_engine(url)
    with e.begin() as c:
        uid = c.exec_driver_sql("INSERT INTO users (username, hashed_password, is_admin, is_active, must_change_password, mfa_enabled, plaid_env) "
                                "VALUES ('u', 'x', 0, 1, 0, 0, 'sandbox')").lastrowid
        lid = c.exec_driver_sql("SELECT id FROM ledgers LIMIT 1").fetchone()[0]
        aid = c.exec_driver_sql(f"INSERT INTO accounts (name, type, balance, user_id, ledger_id) VALUES ('A', 'checking', 0, {uid}, {lid})").lastrowid
        c.exec_driver_sql(f"INSERT INTO transactions (user_id, account_id, date, description, amount, kind, source) VALUES ({uid}, {aid}, '2026-12-01', 'x', -5, 'expense', 'plaid')")
        for n, purpose in ((1, "expenses"), (2, "investments")):
            c.exec_driver_sql(
                "INSERT INTO plaid_items (user_id, ledger_id, item_id, status, purpose, cursor, health, failure_count) "
                f"VALUES ({uid}, {lid}, 'item-{n}', 'active', '{purpose}', 'cursor-{n}', 'healthy', 0)")
    run(command.upgrade, "head")
    with e.begin() as c:
        assert "posted_date" in {r[1] for r in c.exec_driver_sql("PRAGMA table_info(transactions)")}
        assert c.exec_driver_sql("SELECT date, posted_date FROM transactions").fetchone() == ("2026-12-01", None)   # the line survives untouched
        cursors = dict(c.exec_driver_sql("SELECT purpose, cursor FROM plaid_items").fetchall())
        assert cursors == {"expenses": None, "investments": "cursor-2"}                                              # only the expense bank re-reads
    run(command.downgrade, "e0f1a2b3c4d6")
    with e.connect() as c:
        assert "posted_date" not in {r[1] for r in c.exec_driver_sql("PRAGMA table_info(transactions)")}
        assert c.exec_driver_sql("SELECT COUNT(*) FROM transactions").fetchone()[0] == 1
