"""Regression test for c7d8e9f0a1b2 (v0.11.0): seeds a database at the previous head (v0.10.3) with raw SQL — buckets that hold money and
rules on an account — upgrades, and asserts nothing existing changed meaning (rules still apply to every deposit, buckets are active), the
new columns and tables exist, every bucket that holds money got one opening history row, and the downgrade removes it all again."""
import os
import shutil
import tempfile
from datetime import date

import pytest
from sqlalchemy import create_engine, inspect

from alembic import command
from alembic.config import Config
from core import config as core_config

_PREVIOUS_HEAD = "f8a9b0c1d2e3"
_NEW_TABLES = {"income_sources", "account_deposits", "bucket_history", "dashboard_layouts", "home_scenarios"}


def _run(db_url, monkeypatch, fn, revision):
    monkeypatch.setattr(core_config, "DATABASE_URL", db_url)
    cfg = Config("alembic.ini")
    cfg.attributes["configure_logger"] = False
    fn(cfg, revision)


@pytest.fixture
def db_url(monkeypatch):
    monkeypatch.delenv("PLAID_CLIENT_ID", raising=False)
    monkeypatch.delenv("PLAID_SECRET", raising=False)
    tmp = tempfile.mkdtemp(prefix="moneyman-v0110-")
    url = f"sqlite:///{os.path.join(tmp, 'm.db')}"
    _run(url, monkeypatch, command.upgrade, _PREVIOUS_HEAD)
    yield url
    shutil.rmtree(tmp, ignore_errors=True)


def _seed(url):
    e = create_engine(url)
    with e.begin() as c:
        x = c.exec_driver_sql
        uid = x("SELECT id FROM users ORDER BY id LIMIT 1").fetchone()[0]       # the bootstrap admin the chain creates
        lid = x("SELECT id FROM ledgers ORDER BY id LIMIT 1").fetchone()[0]      # and its default ledger
        acct = x(f"INSERT INTO accounts (name, type, balance, user_id, ledger_id) VALUES ('Checking', 'Checking', 5000, {uid}, {lid})").lastrowid
        full = x(f"INSERT INTO buckets (name, balance, is_split_routing, global_weight, user_id, ledger_id) "
                 f"VALUES ('House', 1200.5, 0, 0, {uid}, {lid})").lastrowid
        empty = x(f"INSERT INTO buckets (name, balance, is_split_routing, global_weight, user_id, ledger_id) "
                  f"VALUES ('Empty', 0, 0, 0, {uid}, {lid})").lastrowid
        x(f"INSERT INTO bucket_allocations (bucket_id, account_id, percentage, user_id) VALUES ({full}, {acct}, 15, {uid})")
        x(f"INSERT INTO bucket_allocations (bucket_id, account_id, fixed_amount, user_id) VALUES ({empty}, {acct}, 100, {uid})")
    return {"full": full, "empty": empty}


def test_upgrade_keeps_existing_buckets_and_rules_working_and_adds_history(db_url, monkeypatch):
    ids = _seed(db_url)
    _run(db_url, monkeypatch, command.upgrade, "head")
    e = create_engine(db_url)
    insp = inspect(e)
    assert _NEW_TABLES <= set(insp.get_table_names())
    bucket_cols = {c["name"] for c in insp.get_columns("buckets")}
    assert {"target_amount", "target_date", "icon", "color", "status", "completed_at", "started_on"} <= bucket_cols
    assert "income_source_id" in {c["name"] for c in insp.get_columns("bucket_allocations")}
    with e.connect() as c:
        rows = c.exec_driver_sql("SELECT id, name, balance, status, started_on, target_amount FROM buckets ORDER BY id").fetchall()
        assert [(r[1], r[2], r[3], r[5]) for r in rows] == [("House", 1200.5, "active", None), ("Empty", 0.0, "active", None)]
        assert all(r[4] == date.today().isoformat() for r in rows)          # no earlier date exists, so the migration day
        rules = c.exec_driver_sql("SELECT percentage, fixed_amount, income_source_id FROM bucket_allocations ORDER BY id").fetchall()
        assert rules == [(15, None, None), (None, 100.0, None)]              # still "every deposit"
        history = c.exec_driver_sql("SELECT bucket_id, kind, amount, balance_after FROM bucket_history").fetchall()
        assert history == [(ids["full"], "opening", 1200.5, 1200.5)]         # only the bucket that holds money


def test_the_migrated_database_works_through_the_app_code(db_url, monkeypatch):
    _seed(db_url)
    _run(db_url, monkeypatch, command.upgrade, "head")
    from sqlalchemy.orm import sessionmaker
    from models.bucket import BucketModel
    from services import bucket_history_service, goal_service
    Session = sessionmaker(bind=create_engine(db_url))
    db = Session()
    try:
        bucket = db.query(BucketModel).filter(BucketModel.name == "House").one()
        history = bucket_history_service.list_history(db, bucket.id)
        info = goal_service.pace_info(bucket, history, 0, True)
        assert info["pace"] == "no_target" and info["avg_monthly"] == 0           # the opening row is not "saving"
        assert goal_service.starting_balance(history) == 1200.5
    finally:
        db.close()


def test_downgrade_removes_everything_it_added_and_keeps_the_buckets(db_url, monkeypatch):
    _seed(db_url)
    _run(db_url, monkeypatch, command.upgrade, "head")
    _run(db_url, monkeypatch, command.downgrade, _PREVIOUS_HEAD)
    insp = inspect(create_engine(db_url))
    assert not (_NEW_TABLES & set(insp.get_table_names()))
    assert "target_amount" not in {c["name"] for c in insp.get_columns("buckets")}
    assert "income_source_id" not in {c["name"] for c in insp.get_columns("bucket_allocations")}
    with create_engine(db_url).connect() as c:
        assert c.exec_driver_sql("SELECT name, balance FROM buckets ORDER BY id").fetchall() == [("House", 1200.5), ("Empty", 0.0)]


def test_a_fresh_install_upgrades_to_head_cleanly(monkeypatch):
    tmp = tempfile.mkdtemp(prefix="moneyman-v0110-fresh-")
    try:
        url = f"sqlite:///{os.path.join(tmp, 'm.db')}"
        _run(url, monkeypatch, command.upgrade, "head")
        assert _NEW_TABLES <= set(inspect(create_engine(url)).get_table_names())
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
