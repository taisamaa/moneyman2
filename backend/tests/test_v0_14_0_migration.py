"""v0.14.0 migrations (spread; Invest tags, settings, retirement anchors, transfer links): upgrade from the v0.13.6 schema keeps the
member's data, creates the new tables empty, and downgrades cleanly."""
import os
import tempfile

from alembic import command
from alembic.config import Config
from sqlalchemy import create_engine

from core import config as core_config

NEW_TABLES = {"expense_spreads", "invest_tags", "invest_settings", "retirement_anchors", "transfer_links"}


def _tables(c):
    return {r[0] for r in c.exec_driver_sql("SELECT name FROM sqlite_master WHERE type='table'")}


def test_v0_14_0_migrations_add_the_new_tables_keep_data_and_round_trip(monkeypatch):
    url = f"sqlite:///{os.path.join(tempfile.mkdtemp(prefix='moneyman-v0140-'), 'm.db')}"

    def run(fn, rev):
        monkeypatch.setattr(core_config, "DATABASE_URL", url)
        cfg = Config("alembic.ini")
        cfg.attributes["configure_logger"] = False
        fn(cfg, rev)

    monkeypatch.delenv("PLAID_CLIENT_ID", raising=False)
    monkeypatch.delenv("PLAID_SECRET", raising=False)
    run(command.upgrade, "f1a2b3c4d5e7")  # the v0.13.6 head
    e = create_engine(url)
    with e.begin() as c:
        assert not (NEW_TABLES & _tables(c))
        uid = c.exec_driver_sql("INSERT INTO users (username, hashed_password, is_admin, is_active, must_change_password, mfa_enabled, plaid_env) "
                                "VALUES ('u', 'x', 0, 1, 0, 0, 'sandbox')").lastrowid
        lid = c.exec_driver_sql("SELECT id FROM ledgers LIMIT 1").fetchone()[0]
        aid = c.exec_driver_sql(f"INSERT INTO accounts (name, type, balance, user_id, ledger_id) VALUES ('A', 'checking', 0, {uid}, {lid})").lastrowid
        c.exec_driver_sql(f"INSERT INTO transactions (user_id, account_id, date, description, amount, kind, source) VALUES ({uid}, {aid}, '2026-12-01', 'x', -5, 'expense', 'plaid')")
    run(command.upgrade, "head")
    with e.begin() as c:
        assert NEW_TABLES <= _tables(c)
        assert c.exec_driver_sql("SELECT date, amount FROM transactions").fetchall() == [("2026-12-01", -5.0)]   # the member's line is untouched
        for t in NEW_TABLES - {"invest_settings"}:
            assert c.exec_driver_sql(f"SELECT COUNT(*) FROM {t}").fetchone()[0] == 0
        tid = c.exec_driver_sql("SELECT id FROM transactions").fetchone()[0]
        lid = c.exec_driver_sql("SELECT id FROM ledgers LIMIT 1").fetchone()[0]
        c.exec_driver_sql(f"INSERT INTO expense_spreads (ledger_id, transaction_id, start_month, months) VALUES ({lid}, {tid}, '2026-12-01', 6)")
        # one spread per transaction
        try:
            c.exec_driver_sql(f"INSERT INTO expense_spreads (ledger_id, transaction_id, start_month, months) VALUES ({lid}, {tid}, '2027-01-01', 3)")
            raise AssertionError("a second spread on the same transaction should be refused")
        except Exception as ex:  # sqlite IntegrityError
            assert "UNIQUE" in str(ex).upper() or "unique" in str(ex)
    run(command.downgrade, "f1a2b3c4d5e7")
    with e.connect() as c:
        assert not (NEW_TABLES & _tables(c))
        assert c.exec_driver_sql("SELECT COUNT(*) FROM transactions").fetchone()[0] == 1
