"""Regression test for d9e0f1a2b3c4 (v0.11.1, Plaid connection health): seeds a database at v0.11.0 with raw SQL (a healthy bank, one
that was in `error`, a disconnected one, an account), upgrades, and asserts nothing existing changed meaning, the broken bank is queued for
a retry instead of left as it was, the new columns and the events table exist, and the downgrade removes them again."""
import os
import shutil
import tempfile

import pytest
from sqlalchemy import create_engine, inspect

from alembic import command
from alembic.config import Config
from core import config as core_config

_PREVIOUS_HEAD = "c7d8e9f0a1b2"
_HEALTH_COLS = {"health", "error_code", "failure_count", "first_failed_at", "last_success_at", "next_retry_at", "last_checked_at", "consent_expires_at"}


def _run(db_url, monkeypatch, fn, revision):
    monkeypatch.setattr(core_config, "DATABASE_URL", db_url)
    cfg = Config("alembic.ini")
    cfg.attributes["configure_logger"] = False
    fn(cfg, revision)


@pytest.fixture
def db_url(monkeypatch):
    monkeypatch.delenv("PLAID_CLIENT_ID", raising=False)
    monkeypatch.delenv("PLAID_SECRET", raising=False)
    tmp = tempfile.mkdtemp(prefix="moneyman-v0111-")
    url = f"sqlite:///{os.path.join(tmp, 'm.db')}"
    _run(url, monkeypatch, command.upgrade, _PREVIOUS_HEAD)
    yield url
    shutil.rmtree(tmp, ignore_errors=True)


def _seed(url):
    e = create_engine(url)
    with e.begin() as c:
        x = c.exec_driver_sql
        uid = x("SELECT id FROM users ORDER BY id LIMIT 1").fetchone()[0]
        lid = x("SELECT id FROM ledgers ORDER BY id LIMIT 1").fetchone()[0]
        def item(item_id, status, last_sync):
            return x("INSERT INTO plaid_items (user_id, ledger_id, item_id, access_token_encrypted, institution_name, status, purpose, last_sync_at, last_error) "
                     f"VALUES ({uid}, {lid}, '{item_id}', 'enc', 'Bank {item_id}', '{status}', 'expenses', {last_sync}, "
                     f"{'NULL' if status != 'error' else repr('Sync failed')})").lastrowid
        ok = item("ok", "active", "'2026-10-01 08:00:00'")
        bad = item("bad", "error", "'2026-09-20 08:00:00'")
        gone = item("gone", "disconnected", "NULL")
        x(f"INSERT INTO accounts (name, type, balance, user_id, ledger_id, plaid_item_id, plaid_account_id) "
          f"VALUES ('Checking', 'checking', 10, {uid}, {lid}, {ok}, 'acc-ok')")
    return {"ok": ok, "bad": bad, "gone": gone}


def test_upgrade_keeps_banks_working_queues_the_broken_one_for_retry_and_adds_the_new_columns(db_url, monkeypatch):
    ids = _seed(db_url)
    _run(db_url, monkeypatch, command.upgrade, "head")
    e = create_engine(db_url)
    insp = inspect(e)
    assert _HEALTH_COLS <= {c["name"] for c in insp.get_columns("plaid_items")}
    assert "plaid_adopt_dedup" in {c["name"] for c in insp.get_columns("accounts")}
    assert "plaid_item_events" in insp.get_table_names()
    with e.connect() as c:
        rows = {r[0]: r for r in c.exec_driver_sql(
            "SELECT id, status, health, failure_count, last_success_at, next_retry_at FROM plaid_items").fetchall()}
        assert rows[ids["ok"]][1:4] == ("active", "healthy", 0)
        assert rows[ids["ok"]][4] is not None                                     # last_success_at taken from the last sync
        assert rows[ids["bad"]][1:4] == ("error", "delayed", 1)                   # retried on the scheduler's next run, not left as it was
        assert rows[ids["bad"]][5] is None                                        # no retry time means "due now"
        assert rows[ids["gone"]][1:3] == ("disconnected", "healthy")              # `status` already says it is gone
        assert c.exec_driver_sql("SELECT plaid_adopt_dedup FROM accounts").fetchall() == [(0,)]


def test_the_scheduler_picks_up_the_bank_that_was_in_error_straight_after_the_upgrade(db_url, monkeypatch):
    ids = _seed(db_url)
    _run(db_url, monkeypatch, command.upgrade, "head")
    from datetime import datetime
    from models.plaid_item import PlaidItemModel
    from services import plaid_health_service as hs
    from sqlalchemy.orm import sessionmaker
    Session = sessionmaker(bind=create_engine(db_url))
    with Session() as s:
        bad = s.query(PlaidItemModel).filter(PlaidItemModel.id == ids["bad"]).one()
        assert hs.should_act(bad, datetime(2026, 10, 6)) == "sync"
        gone = s.query(PlaidItemModel).filter(PlaidItemModel.id == ids["gone"]).one()
        assert hs.should_act(gone, datetime(2026, 10, 6)) == "skip"


def test_downgrade_removes_everything_it_added_and_keeps_the_banks(db_url, monkeypatch):
    _seed(db_url)
    _run(db_url, monkeypatch, command.upgrade, "head")
    _run(db_url, monkeypatch, command.downgrade, _PREVIOUS_HEAD)
    insp = inspect(create_engine(db_url))
    assert not (_HEALTH_COLS & {c["name"] for c in insp.get_columns("plaid_items")})
    assert "plaid_adopt_dedup" not in {c["name"] for c in insp.get_columns("accounts")}
    assert "plaid_item_events" not in insp.get_table_names()
    with create_engine(db_url).connect() as c:
        assert c.exec_driver_sql("SELECT COUNT(*) FROM plaid_items").scalar() == 3
