"""Regression test for e1f2a3b4c5d6 (v0.12.0, Money Map): seeds a database at v0.11.1 with raw SQL (an income source, two transactions),
upgrades, and asserts nothing existing changed meaning (no paycheck breakdown, nothing shared), that the new columns and the repayments
table exist and enforce their rules, and that the downgrade removes them again without touching the rows it found."""
import os
import shutil
import tempfile

import pytest
from sqlalchemy import create_engine, inspect
from sqlalchemy.exc import IntegrityError

from alembic import command
from alembic.config import Config
from core import config as core_config

_PREVIOUS_HEAD = "d9e0f1a2b3c4"


def _run(db_url, monkeypatch, fn, revision):
    monkeypatch.setattr(core_config, "DATABASE_URL", db_url)
    cfg = Config("alembic.ini")
    cfg.attributes["configure_logger"] = False
    fn(cfg, revision)


@pytest.fixture
def db_url(monkeypatch):
    monkeypatch.delenv("PLAID_CLIENT_ID", raising=False)
    monkeypatch.delenv("PLAID_SECRET", raising=False)
    tmp = tempfile.mkdtemp(prefix="moneyman-v0120-")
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
        acct = x(f"INSERT INTO accounts (name, type, balance, user_id, ledger_id) VALUES ('Checking', 'checking', 10, {uid}, {lid})").lastrowid
        x(f"INSERT INTO income_sources (ledger_id, user_id, name, account_id, monthly_amount) VALUES ({lid}, {uid}, 'Pay', {acct}, 3000)")
        t = [x("INSERT INTO transactions (user_id, account_id, date, description, amount, kind, source) "
               f"VALUES ({uid}, {acct}, '2026-10-0{n}', 'line {n}', {amt}, '{kind}', 'manual')").lastrowid
             for n, amt, kind in ((1, -50, "expense"), (2, 30, "credit"))]
    return {"lid": lid, "expense": t[0], "credit": t[1]}


def test_upgrade_keeps_every_row_unshared_and_without_a_paycheck_breakdown(db_url, monkeypatch):
    _seed(db_url)
    _run(db_url, monkeypatch, command.upgrade, "head")
    e = create_engine(db_url)
    insp = inspect(e)
    assert {"gross_pay", "tax_withheld", "pretax_savings"} <= {c["name"] for c in insp.get_columns("income_sources")}
    assert {"is_shared", "others_share", "share_written_off"} <= {c["name"] for c in insp.get_columns("transactions")}
    assert "expense_repayments" in insp.get_table_names()
    with e.connect() as c:
        assert c.exec_driver_sql("SELECT gross_pay, tax_withheld, pretax_savings, monthly_amount FROM income_sources").fetchall() == [(None, None, None, 3000.0)]
        assert c.exec_driver_sql("SELECT is_shared, others_share, share_written_off FROM transactions ORDER BY id").fetchall() == [(0, None, 0), (0, None, 0)]
        assert c.exec_driver_sql("SELECT COUNT(*) FROM expense_repayments").scalar() == 0


def test_the_repayments_table_enforces_one_row_per_pair_and_cascades(db_url, monkeypatch):
    ids = _seed(db_url)
    _run(db_url, monkeypatch, command.upgrade, "head")
    e = create_engine(db_url)
    with e.begin() as c:
        c.exec_driver_sql("PRAGMA foreign_keys=ON")
        c.exec_driver_sql(f"INSERT INTO expense_repayments (ledger_id, expense_id, credit_id, amount) VALUES ({ids['lid']}, {ids['expense']}, {ids['credit']}, 10)")
    with pytest.raises(IntegrityError):
        with e.begin() as c:
            c.exec_driver_sql(f"INSERT INTO expense_repayments (ledger_id, expense_id, credit_id, amount) VALUES ({ids['lid']}, {ids['expense']}, {ids['credit']}, 5)")
    with e.begin() as c:
        c.exec_driver_sql("PRAGMA foreign_keys=ON")
        c.exec_driver_sql(f"DELETE FROM transactions WHERE id = {ids['credit']}")
        assert c.exec_driver_sql("SELECT COUNT(*) FROM expense_repayments").scalar() == 0  # the match goes with the credit


def test_downgrade_removes_everything_it_added_and_keeps_the_rows(db_url, monkeypatch):
    _seed(db_url)
    _run(db_url, monkeypatch, command.upgrade, "head")
    _run(db_url, monkeypatch, command.downgrade, _PREVIOUS_HEAD)
    e = create_engine(db_url)
    insp = inspect(e)
    assert not ({"gross_pay", "tax_withheld", "pretax_savings"} & {c["name"] for c in insp.get_columns("income_sources")})
    assert not ({"is_shared", "others_share", "share_written_off"} & {c["name"] for c in insp.get_columns("transactions")})
    assert "expense_repayments" not in insp.get_table_names()
    with e.connect() as c:
        assert c.exec_driver_sql("SELECT COUNT(*) FROM transactions").scalar() == 2
        assert c.exec_driver_sql("SELECT COUNT(*) FROM income_sources").scalar() == 1
