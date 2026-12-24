"""v0.16.0 migration: Carefree additions, and the month each existing fund starts counting in the monthly budget."""
import os
import tempfile
from datetime import date

from alembic import command
from alembic.config import Config
from sqlalchemy import create_engine

from core import config as core_config


def test_additions_table_and_budget_from_go_up_and_come_back_down(monkeypatch):
    url = f"sqlite:///{os.path.join(tempfile.mkdtemp(prefix='moneyman-v016-'), 'm.db')}"

    def run(fn, rev):
        monkeypatch.setattr(core_config, "DATABASE_URL", url)
        cfg = Config("alembic.ini")
        cfg.attributes["configure_logger"] = False
        fn(cfg, rev)

    monkeypatch.delenv("PLAID_CLIENT_ID", raising=False)
    monkeypatch.delenv("PLAID_SECRET", raising=False)
    run(command.upgrade, "b3c4d5e6f7a9")
    first = date.today().replace(day=1)
    later = date(first.year + (first.month == 12), first.month % 12 + 1, 1)
    e = create_engine(url)
    with e.begin() as c:
        uid = c.exec_driver_sql("INSERT INTO users (username, hashed_password, is_admin, is_active, must_change_password, mfa_enabled, plaid_env) "
                                "VALUES ('u', 'x', 0, 1, 0, 0, 'sandbox')").lastrowid
        lid = c.exec_driver_sql("SELECT id FROM ledgers LIMIT 1").fetchone()[0]
        old = c.exec_driver_sql(f"INSERT INTO carefree_funds (ledger_id, user_id, name, started_on) VALUES ({lid}, {uid}, 'Old', '2026-01-01')").lastrowid
        soon = c.exec_driver_sql(f"INSERT INTO carefree_funds (ledger_id, user_id, name, started_on) VALUES ({lid}, {uid}, 'Soon', '{later.isoformat()}')").lastrowid
    run(command.upgrade, "head")
    with e.begin() as c:
        assert "carefree_additions" in {r[0] for r in c.exec_driver_sql("SELECT name FROM sqlite_master WHERE type='table'")}
        got = dict(c.exec_driver_sql("SELECT id, budget_from FROM carefree_funds").fetchall())
        assert got[old] == first.isoformat()     # an existing fund counts from the month of the upgrade, so earlier months keep their figures
        assert got[soon] == later.isoformat()    # one that starts later counts from its own start
        c.exec_driver_sql(f"INSERT INTO carefree_additions (ledger_id, fund_id, user_id, source_name, month, amount) VALUES ({lid}, {old}, {uid}, 'Bonus', '{first.isoformat()}', 300)")
        c.exec_driver_sql(f"DELETE FROM carefree_funds WHERE id = {old}")
    run(command.downgrade, "b3c4d5e6f7a9")
    with e.connect() as c:
        assert "carefree_additions" not in {r[0] for r in c.exec_driver_sql("SELECT name FROM sqlite_master WHERE type='table'")}
        assert "budget_from" not in {r[1] for r in c.exec_driver_sql("PRAGMA table_info(carefree_funds)")}
        assert c.exec_driver_sql("SELECT COUNT(*) FROM carefree_funds").fetchone()[0] == 1


def test_income_month_goes_up_and_down_and_downgrade_keeps_an_earlier_months_money_in_that_month(monkeypatch):
    url = f"sqlite:///{os.path.join(tempfile.mkdtemp(prefix='moneyman-v0162-'), 'm.db')}"

    def run(fn, rev):
        monkeypatch.setattr(core_config, "DATABASE_URL", url)
        cfg = Config("alembic.ini")
        cfg.attributes["configure_logger"] = False
        fn(cfg, rev)

    monkeypatch.delenv("PLAID_CLIENT_ID", raising=False)
    monkeypatch.delenv("PLAID_SECRET", raising=False)
    run(command.upgrade, "d7e8f9a0b1c2")
    e = create_engine(url)
    with e.begin() as c:
        uid = c.exec_driver_sql("INSERT INTO users (username, hashed_password, is_admin, is_active, must_change_password, mfa_enabled, plaid_env) "
                                "VALUES ('u', 'x', 0, 1, 0, 0, 'sandbox')").lastrowid
        lid = c.exec_driver_sql("SELECT id FROM ledgers LIMIT 1").fetchone()[0]
        fid = c.exec_driver_sql(f"INSERT INTO carefree_funds (ledger_id, user_id, name, started_on, budget_from) VALUES ({lid}, {uid}, 'F', '2026-01-01', '2026-01-01')").lastrowid
        c.exec_driver_sql(f"INSERT INTO carefree_additions (ledger_id, fund_id, user_id, source_name, month, amount) VALUES ({lid}, {fid}, {uid}, 'Old', '2026-12-01', 10)")
    run(command.upgrade, "head")
    with e.begin() as c:
        assert "income_month" in {r[1] for r in c.exec_driver_sql("PRAGMA table_info(carefree_additions)")}
        assert c.exec_driver_sql("SELECT income_month FROM carefree_additions").fetchone()[0] is None      # an old row reads as its own month
        c.exec_driver_sql(f"INSERT INTO carefree_additions (ledger_id, fund_id, user_id, source_name, month, income_month, amount) VALUES ({lid}, {fid}, {uid}, 'New', '2026-12-01', '2026-10-01', 300)")
    run(command.downgrade, "d7e8f9a0b1c2")
    with e.connect() as c:
        assert "income_month" not in {r[1] for r in c.exec_driver_sql("PRAGMA table_info(carefree_additions)")}
        got = dict(c.exec_driver_sql("SELECT source_name, month FROM carefree_additions").fetchall())
        assert got == {"Old": "2026-12-01", "New": "2026-10-01"}     # the money taken from October's income stays in October's pool
