"""Regression test for a3b4c5d6e7f8 (ledgers + effective-dated budgets):
seeds a database at the previous head with users, shared/unshared accounts
and legacy budget categories via raw SQL, upgrades, and asserts that ledgers
were backfilled from existing account sharing (sharers land together,
everyone else alone), every budget category got its owner's ledger, member
rows and legacy limits survived untouched, and no budget amounts were
invented. Also downgrades and re-upgrades to prove the chain is reversible."""
import os
import shutil
import tempfile

import pytest
from sqlalchemy import create_engine

from alembic import command
from alembic.config import Config
from core import config as core_config

_PREVIOUS_HEAD = "a2b3c4d5e6f7"
_V0101_HEAD = "b4c5d6e7f8a9"  # this file tests the v0.10.1 migrations; later ones have their own test files


def _run(db_url, monkeypatch, fn, revision):
    monkeypatch.setattr(core_config, "DATABASE_URL", db_url)
    cfg = Config("alembic.ini")
    cfg.attributes["configure_logger"] = False
    fn(cfg, revision)


@pytest.fixture
def db_url(monkeypatch):
    tmp = tempfile.mkdtemp(prefix="moneyman-ledger-migration-")
    url = f"sqlite:///{os.path.join(tmp, 'm.db')}"
    _run(url, monkeypatch, command.upgrade, _PREVIOUS_HEAD)
    yield url
    shutil.rmtree(tmp, ignore_errors=True)


def _seed(url):
    engine = create_engine(url)
    with engine.begin() as c:
        for name in ("husband", "wife", "mom"):
            c.exec_driver_sql(
                "INSERT INTO users (username, hashed_password, is_admin, is_active, must_change_password, mfa_enabled, plaid_env) "
                f"VALUES ('{name}', 'x', 0, 1, 0, 0, 'sandbox')")
        uid = {r[1]: r[0] for r in c.exec_driver_sql("SELECT id, username FROM users").fetchall()}
        c.exec_driver_sql(f"INSERT INTO accounts (name, type, balance, user_id) VALUES ('Joint', 'Checking', 0, {uid['husband']})")
        c.exec_driver_sql(f"INSERT INTO accounts (name, type, balance, user_id) VALUES ('Moms', 'Checking', 0, {uid['mom']})")
        joint, moms = (r[0] for r in c.exec_driver_sql("SELECT id FROM accounts ORDER BY id").fetchall())
        for acct, who in ((joint, "husband"), (joint, "wife"), (moms, "mom")):
            c.exec_driver_sql(f"INSERT INTO account_access (account_id, user_id) VALUES ({acct}, {uid[who]})")
        c.exec_driver_sql(f"INSERT INTO categories (name, kind, user_id) VALUES ('Groceries', 'expense', {uid['husband']})")
        cat = c.exec_driver_sql("SELECT id FROM categories").scalar()
        c.exec_driver_sql(f"INSERT INTO budget_categories (user_id, name, monthly_limit) VALUES ({uid['husband']}, 'Food', 400)")
        c.exec_driver_sql(f"INSERT INTO budget_categories (user_id, name, monthly_limit) VALUES ({uid['mom']}, 'Food', 100)")
        bc = c.exec_driver_sql(f"SELECT id FROM budget_categories WHERE user_id = {uid['husband']}").scalar()
        c.exec_driver_sql(f"INSERT INTO budget_category_members (budget_category_id, category_id) VALUES ({bc}, {cat})")
    engine.dispose()
    return uid


def test_ledgers_are_backfilled_from_account_sharing(db_url, monkeypatch):
    uid = _seed(db_url)
    _run(db_url, monkeypatch, command.upgrade, _V0101_HEAD)
    engine = create_engine(db_url)
    with engine.connect() as c:
        ledger_of = {u: l for u, l in c.exec_driver_sql("SELECT user_id, ledger_id FROM ledger_members").fetchall()}
        assert ledger_of[uid["husband"]] == ledger_of[uid["wife"]]  # share an account -> one ledger
        assert ledger_of[uid["mom"]] != ledger_of[uid["husband"]]  # unrelated -> their own
        assert len(set(ledger_of.values())) == 3  # + the bootstrap admin, alone
        cats = {u: l for u, l in c.exec_driver_sql("SELECT user_id, ledger_id FROM budget_categories").fetchall()}
        assert cats[uid["husband"]] == ledger_of[uid["husband"]] and cats[uid["mom"]] == ledger_of[uid["mom"]]
        # Same name in two ledgers is fine now; legacy data untouched; nothing invented.
        assert c.exec_driver_sql("SELECT COUNT(*) FROM budget_categories WHERE name = 'Food'").scalar() == 2
        assert c.exec_driver_sql("SELECT monthly_limit FROM budget_categories WHERE user_id = %d" % uid["husband"]).scalar() == 400
        assert c.exec_driver_sql("SELECT COUNT(*) FROM budget_category_members WHERE start_month IS NULL AND end_month IS NULL").scalar() == 1
        assert c.exec_driver_sql("SELECT COUNT(*) FROM budget_amounts").scalar() == 0
    engine.dispose()


def test_downgrade_then_upgrade_again_round_trips(db_url, monkeypatch):
    _seed(db_url)
    _run(db_url, monkeypatch, command.upgrade, _V0101_HEAD)
    _run(db_url, monkeypatch, command.downgrade, _PREVIOUS_HEAD)
    engine = create_engine(db_url)
    with engine.connect() as c:
        tables = {r[0] for r in c.exec_driver_sql("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
        assert "ledgers" not in tables and "budget_amounts" not in tables
        assert c.exec_driver_sql("SELECT COUNT(*) FROM budget_categories").scalar() == 2
    engine.dispose()
    _run(db_url, monkeypatch, command.upgrade, _V0101_HEAD)


def test_downgrading_past_the_trip_bucket_link_refunds_the_bucket(db_url, monkeypatch):
    """b4c5d6e7f8a9's downgrade must give back every recorded deduction —
    otherwise dropping the link table would leave the bucket permanently
    short of money the link had taken."""
    uid = _seed(db_url)
    _run(db_url, monkeypatch, command.upgrade, _V0101_HEAD)
    engine = create_engine(db_url)
    with engine.begin() as c:
        c.exec_driver_sql(
            f"INSERT INTO buckets (user_id, name, is_split_routing, global_weight, balance) "
            f"VALUES ({uid['husband']}, 'Travel', 0, 0, 320.0)")
        bucket = c.exec_driver_sql("SELECT id FROM buckets").scalar()
        ledger = c.exec_driver_sql(f"SELECT ledger_id FROM ledger_members WHERE user_id = {uid['husband']}").scalar()
        c.exec_driver_sql(f"UPDATE ledgers SET trip_bucket_id = {bucket} WHERE id = {ledger}")
        for txn, amt in ((101, 50.0), (102, 30.0)):
            c.exec_driver_sql(
                f"INSERT INTO trip_bucket_deductions (ledger_id, transaction_id, bucket_id, amount) "
                f"VALUES ({ledger}, {txn}, {bucket}, {amt})")
    engine.dispose()
    _run(db_url, monkeypatch, command.downgrade, "a3b4c5d6e7f8")
    engine = create_engine(db_url)
    with engine.connect() as c:
        assert c.exec_driver_sql("SELECT balance FROM buckets").scalar() == 400.0  # 320 + 50 + 30
        tables = {r[0] for r in c.exec_driver_sql("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
        assert "trip_bucket_deductions" not in tables
    engine.dispose()
