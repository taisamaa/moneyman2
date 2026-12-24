"""v0.13.1 migration: the Carefree tables and the transactions tag go up and come back down, and existing rows survive."""
import os
import tempfile

from alembic import command
from alembic.config import Config
from sqlalchemy import create_engine

from core import config as core_config


def test_carefree_migration_round_trip(monkeypatch):
    url = f"sqlite:///{os.path.join(tempfile.mkdtemp(prefix='moneyman-carefree-'), 'm.db')}"

    def run(fn, rev):
        monkeypatch.setattr(core_config, "DATABASE_URL", url)
        cfg = Config("alembic.ini")
        cfg.attributes["configure_logger"] = False
        fn(cfg, rev)

    monkeypatch.delenv("PLAID_CLIENT_ID", raising=False)
    monkeypatch.delenv("PLAID_SECRET", raising=False)
    run(command.upgrade, "f2a3b4c5d6e7")
    e = create_engine(url)
    with e.begin() as c:
        uid = c.exec_driver_sql("INSERT INTO users (username, hashed_password, is_admin, is_active, must_change_password, mfa_enabled, plaid_env) "
                                "VALUES ('u', 'x', 0, 1, 0, 0, 'sandbox')").lastrowid
        lid = c.exec_driver_sql("SELECT id FROM ledgers LIMIT 1").fetchone()[0]
        aid = c.exec_driver_sql(f"INSERT INTO accounts (name, type, balance, user_id, ledger_id) VALUES ('A', 'checking', 0, {uid}, {lid})").lastrowid
        c.exec_driver_sql(f"INSERT INTO transactions (user_id, account_id, date, description, amount, kind, source) VALUES ({uid}, {aid}, '2026-06-01', 'x', -5, 'expense', 'manual')")
    run(command.upgrade, "head")
    with e.begin() as c:
        tables = {r[0] for r in c.exec_driver_sql("SELECT name FROM sqlite_master WHERE type='table'")}
        assert {"carefree_funds", "carefree_rates"} <= tables
        assert "carefree_fund_id" in {r[1] for r in c.exec_driver_sql("PRAGMA table_info(transactions)")}
        assert c.exec_driver_sql("SELECT COUNT(*), MIN(carefree_fund_id) FROM transactions").fetchone() == (1, None)
        fid = c.exec_driver_sql(f"INSERT INTO carefree_funds (ledger_id, user_id, name, started_on) VALUES ({lid}, {uid}, 'F', '2026-06-01')").lastrowid
        c.exec_driver_sql(f"INSERT INTO carefree_rates (fund_id, effective_from, amount) VALUES ({fid}, '2026-06-01', 300)")
        c.exec_driver_sql(f"UPDATE transactions SET carefree_fund_id = {fid}")
    run(command.downgrade, "f2a3b4c5d6e7")
    with e.connect() as c:
        assert "carefree_funds" not in {r[0] for r in c.exec_driver_sql("SELECT name FROM sqlite_master WHERE type='table'")}
        assert "carefree_fund_id" not in {r[1] for r in c.exec_driver_sql("PRAGMA table_info(transactions)")}
        assert c.exec_driver_sql("SELECT COUNT(*) FROM transactions").fetchone()[0] == 1


def test_many_funds_migration_drops_the_one_per_ledger_rule_and_keeps_the_funds(monkeypatch):
    url = f"sqlite:///{os.path.join(tempfile.mkdtemp(prefix='moneyman-carefree2-'), 'm.db')}"

    def run(fn, rev):
        monkeypatch.setattr(core_config, "DATABASE_URL", url)
        cfg = Config("alembic.ini")
        cfg.attributes["configure_logger"] = False
        fn(cfg, rev)

    monkeypatch.delenv("PLAID_CLIENT_ID", raising=False)
    monkeypatch.delenv("PLAID_SECRET", raising=False)
    run(command.upgrade, "b7c8d9e0f1a3")
    e = create_engine(url)
    with e.begin() as c:
        uid = c.exec_driver_sql("INSERT INTO users (username, hashed_password, is_admin, is_active, must_change_password, mfa_enabled, plaid_env) "
                                "VALUES ('u', 'x', 0, 1, 0, 0, 'sandbox')").lastrowid
        lid = c.exec_driver_sql("SELECT id FROM ledgers LIMIT 1").fetchone()[0]
        aid = c.exec_driver_sql(f"INSERT INTO accounts (name, type, balance, user_id, ledger_id) VALUES ('A', 'checking', 0, {uid}, {lid})").lastrowid
        fid = c.exec_driver_sql(f"INSERT INTO carefree_funds (ledger_id, user_id, name, started_on) VALUES ({lid}, {uid}, 'One', '2026-06-01')").lastrowid
        c.exec_driver_sql(f"INSERT INTO carefree_rates (fund_id, effective_from, amount) VALUES ({fid}, '2026-06-01', 300)")
        c.exec_driver_sql(f"INSERT INTO transactions (user_id, account_id, date, description, amount, kind, source, carefree_fund_id) VALUES ({uid}, {aid}, '2026-06-02', 'x', -5, 'expense', 'manual', {fid})")
        # one fund per ledger: a second is refused before the migration
        try:
            c.exec_driver_sql(f"INSERT INTO carefree_funds (ledger_id, user_id, name, started_on) VALUES ({lid}, {uid}, 'Two', '2026-06-01')")
            refused = False
        except Exception:
            refused = True
        assert refused
    run(command.upgrade, "head")
    with e.begin() as c:
        second = c.exec_driver_sql(f"INSERT INTO carefree_funds (ledger_id, user_id, name, started_on) VALUES ({lid}, {uid}, 'Two', '2026-06-01')").lastrowid
        assert c.exec_driver_sql("SELECT COUNT(*) FROM carefree_funds").fetchone()[0] == 2
        assert c.exec_driver_sql("SELECT carefree_fund_id FROM transactions").fetchone()[0] == fid       # the old tag survived
        assert c.exec_driver_sql("SELECT COUNT(*) FROM carefree_rates WHERE fund_id = ?", (fid,)).fetchone()[0] == 1
        c.exec_driver_sql(f"UPDATE transactions SET carefree_fund_id = {second}")
    run(command.downgrade, "b7c8d9e0f1a3")
    with e.connect() as c:
        assert c.exec_driver_sql("SELECT COUNT(*) FROM carefree_funds").fetchone()[0] == 1            # back to one per ledger: the oldest kept
        assert c.exec_driver_sql("SELECT carefree_fund_id FROM transactions").fetchone()[0] == fid      # and its tags moved to it
