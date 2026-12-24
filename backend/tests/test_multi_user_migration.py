"""Regression test for the multi-user Alembic migration sequence
(alembic/versions/a1b2c3d4e5f6 ... f6a7b8c9d0e1): seeds a database on the
OLD (pre-user_id) schema via raw SQL — exactly what a real existing
deployment looks like — then runs the full migration chain and asserts
every row survived, correctly attached to the bootstrap admin, with
bucket_seeds/allocations' account_id backfilled and the old account_name
column gone. Complements the ad-hoc verification done by hand while writing
the migrations; this keeps that guarantee enforced going forward.
"""
import os
import shutil
import tempfile

import pytest
from sqlalchemy import create_engine

from alembic import command
from alembic.config import Config
from core import config as core_config

_PRE_MIGRATION_REVISION = "df8a520bf9b7"  # last revision before the multi-user chain


def _upgrade(db_url: str, revision: str, monkeypatch) -> None:
    """alembic/env.py always reads core.config.DATABASE_URL to set the
    migration target (so the app's real startup migration and a manually
    invoked `alembic upgrade` agree on which DB to touch) — overriding
    Config.set_main_option alone isn't enough, env.py clobbers it. Point
    core.config.DATABASE_URL at our scratch DB for the duration of the call."""
    monkeypatch.setattr(core_config, "DATABASE_URL", db_url)
    cfg = Config("alembic.ini")
    cfg.attributes["configure_logger"] = False
    command.upgrade(cfg, revision)


@pytest.fixture
def pre_migration_db(monkeypatch):
    """A fresh SQLite file migrated up to (but not past) the last pre-
    multi-user revision — the schema shape any real existing install has."""
    tmp_dir = tempfile.mkdtemp(prefix="moneyman-migration-test-")
    db_path = os.path.join(tmp_dir, "pre_migration.db")
    db_url = f"sqlite:///{db_path}"

    _upgrade(db_url, _PRE_MIGRATION_REVISION, monkeypatch)

    try:
        yield db_url
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


def _seed_legacy_data(db_url: str) -> None:
    """Raw SQL against the OLD schema — the ORM models in this checkout
    already reflect the NEW (post-migration) schema, so they can't be used
    to seed a database still on the old migration state."""
    engine = create_engine(db_url)
    with engine.begin() as conn:
        conn.exec_driver_sql(
            "INSERT INTO accounts (name, type, balance) VALUES ('Checking', 'Checking Acc', 1000.0)"
        )
        conn.exec_driver_sql(
            "INSERT INTO categories (name, kind, is_system) VALUES ('Groceries', 'expense', 1)"
        )
        conn.exec_driver_sql(
            "INSERT INTO transactions (account_id, date, description, amount, kind, category_id, source) "
            "VALUES (1, '2026-01-01', 'Trader Joes', -42.0, 'expense', 1, 'manual')"
        )
        conn.exec_driver_sql("INSERT INTO buckets (name, balance) VALUES ('Emergency Fund', 500.0)")
        conn.exec_driver_sql(
            "INSERT INTO bucket_seeds (bucket_id, account_name, amount) VALUES (1, 'Checking', 500.0)"
        )
        conn.exec_driver_sql(
            "INSERT INTO bucket_allocations (bucket_id, account_name, percentage) VALUES (1, 'Checking', 10)"
        )
        conn.exec_driver_sql("INSERT INTO app_settings (key, value) VALUES ('price_api_key', 'abc123')")
    engine.dispose()


def test_migration_preserves_existing_data_and_attaches_it_to_bootstrap_admin(pre_migration_db, monkeypatch):
    monkeypatch.setenv("BOOTSTRAP_ADMIN_USERNAME", "owner")
    monkeypatch.setenv("BOOTSTRAP_ADMIN_PASSWORD", "test-bootstrap-password")

    _seed_legacy_data(pre_migration_db)
    _upgrade(pre_migration_db, "head", monkeypatch)

    engine = create_engine(pre_migration_db)
    with engine.connect() as conn:
        users = conn.exec_driver_sql("SELECT id, username, is_admin FROM users").fetchall()
        assert len(users) == 1
        admin_id, username, is_admin = users[0]
        assert username == "owner"
        assert is_admin == 1

        for table in ("accounts", "transactions", "buckets", "bucket_seeds", "bucket_allocations"):
            rows = conn.exec_driver_sql(f"SELECT user_id FROM {table}").fetchall()
            assert len(rows) == 1, f"{table} lost a row during migration"
            assert rows[0][0] == admin_id, f"{table} row not attached to the bootstrap admin"

        # categories: the pre-existing legacy row, plus the "Ignored" category
        # a later migration (a9b8c7d6e5f4) backfills for every existing user.
        category_rows = conn.exec_driver_sql("SELECT user_id, name FROM categories").fetchall()
        assert len(category_rows) == 2, "categories lost a row during migration"
        assert all(row[0] == admin_id for row in category_rows), \
            "categories row not attached to the bootstrap admin"
        assert "Ignored" in {row[1] for row in category_rows}

        seed = conn.exec_driver_sql("SELECT account_id, amount FROM bucket_seeds").fetchone()
        assert seed == (1, 500.0)  # backfilled from the old account_name='Checking' join

        alloc = conn.exec_driver_sql("SELECT account_id, percentage FROM bucket_allocations").fetchone()
        assert alloc == (1, 10)

        bucket_seed_cols = [r[1] for r in conn.exec_driver_sql("PRAGMA table_info(bucket_seeds)").fetchall()]
        assert "account_name" not in bucket_seed_cols

        settings = conn.exec_driver_sql("SELECT user_id, key, value FROM app_settings").fetchall()
        assert settings == [(admin_id, "price_api_key", "abc123")]

        txn = conn.exec_driver_sql("SELECT description, amount FROM transactions").fetchone()
        assert txn == ("Trader Joes", -42.0)
    engine.dispose()


def test_a_second_ledger_can_reuse_account_names(pre_migration_db, monkeypatch):
    """Names are unique per LEDGER (they were per user before v0.10.2): another ledger can have an
    account with the same name, but a duplicate within the SAME ledger is still rejected."""
    monkeypatch.setenv("BOOTSTRAP_ADMIN_USERNAME", "owner")
    monkeypatch.setenv("BOOTSTRAP_ADMIN_PASSWORD", "test-bootstrap-password")

    _seed_legacy_data(pre_migration_db)
    _upgrade(pre_migration_db, "head", monkeypatch)

    engine = create_engine(pre_migration_db)
    with engine.begin() as conn:
        default_ledger = conn.exec_driver_sql("SELECT id FROM ledgers WHERE is_default = 1").scalar()
        second_ledger = conn.exec_driver_sql(
            "INSERT INTO ledgers (name, budget_year_start_month, is_default) VALUES ('Second', 1, 0)").lastrowid
        # Same account name "Checking" as the migrated account in the default ledger.
        conn.exec_driver_sql(
            f"INSERT INTO accounts (user_id, ledger_id, name, type, balance) "
            f"VALUES (1, {second_ledger}, 'Checking', 'Checking Acc', 0)"
        )

    with pytest.raises(Exception):
        with engine.begin() as conn:
            # Duplicate name inside the SAME (default) ledger must still be rejected.
            conn.exec_driver_sql(
                f"INSERT INTO accounts (user_id, ledger_id, name, type, balance) "
                f"VALUES (1, {default_ledger}, 'Checking', 'Checking Acc', 0)"
            )
    engine.dispose()
