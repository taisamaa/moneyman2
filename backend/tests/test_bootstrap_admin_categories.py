"""Regression test for f1a2b3c4d5e6: the bootstrap admin (the first user on
any fresh install, created directly by b2c3d4e5f6a7's raw row insert) never
went through services.expense_seed_service.seed_expense_categories (that's
only called from admin_create_user / invite-acceptance), so a brand-new
install's admin account started with zero starter expense/income categories
and zero auto-categorize rules — only the later-backfilled "Ignored"
category (a9b8c7d6e5f4). Found by exercising a fresh QA install's real
bootstrap admin account end to end (on-device), not by reading the code.

Mirrors test_multi_user_migration.py's pattern: run the real migration
chain against a scratch DB up to just before the fix, assert the bug's
symptom is present, then run the fix and assert it's gone.
"""
import os
import shutil
import tempfile

import pytest
from sqlalchemy import create_engine, text

from alembic import command
from alembic.config import Config
from core import config as core_config

_BEFORE_FIX_REVISION = "e0f1a2b3c4d5"  # head immediately before f1a2b3c4d5e6


def _upgrade(db_url: str, revision: str, monkeypatch) -> None:
    monkeypatch.setattr(core_config, "DATABASE_URL", db_url)
    cfg = Config("alembic.ini")
    cfg.attributes["configure_logger"] = False
    command.upgrade(cfg, revision)


@pytest.fixture
def fresh_install_db(monkeypatch):
    tmp_dir = tempfile.mkdtemp(prefix="moneyman-bootstrap-test-")
    db_path = os.path.join(tmp_dir, "fresh.db")
    db_url = f"sqlite:///{db_path}"
    monkeypatch.setenv("BOOTSTRAP_ADMIN_USERNAME", "admin")
    monkeypatch.setenv("BOOTSTRAP_ADMIN_PASSWORD", "Bootstrap-Passw0rd-1")
    try:
        yield db_url, monkeypatch
    finally:
        shutil.rmtree(tmp_dir, ignore_errors=True)


def test_bug_reproduced_bootstrap_admin_had_only_ignored_before_the_fix(fresh_install_db):
    db_url, monkeypatch = fresh_install_db
    _upgrade(db_url, _BEFORE_FIX_REVISION, monkeypatch)

    engine = create_engine(db_url)
    with engine.connect() as conn:
        names = [r[0] for r in conn.execute(text("SELECT name FROM categories"))]
    assert names == ["Ignored"]  # the bug's exact symptom


def test_fix_backfills_the_full_starter_set_onto_the_bootstrap_admin(fresh_install_db):
    db_url, monkeypatch = fresh_install_db
    _upgrade(db_url, "head", monkeypatch)

    engine = create_engine(db_url)
    with engine.connect() as conn:
        rows = conn.execute(text("SELECT name, kind FROM categories")).fetchall()
        rule_count = conn.execute(text("SELECT COUNT(*) FROM category_rules")).scalar()

    names = {r[0] for r in rows}
    assert "Groceries" in names and "Eating Out" in names and "Paycheck" in names
    assert "Ignored" in names  # not duplicated, still exactly one
    assert len(rows) == 19  # 12 expense + 6 income + Ignored
    assert len(names) == 19  # no duplicate names (would violate the unique constraint anyway)
    expense = {r[0] for r in rows if r[1] == "expense"}
    income = {r[0] for r in rows if r[1] == "income"}
    assert len(expense) == 13  # 12 starter + Ignored
    assert len(income) == 6
    assert rule_count == 7  # 5 expense-merchant rules + 2 income rules


def test_fix_does_not_touch_a_user_already_fully_seeded(fresh_install_db):
    """A user created through the normal admin_create_user/invite path
    already has the full starter set by the time this migration would run
    on their install — it must be a no-op for them, not a second copy."""
    db_url, monkeypatch = fresh_install_db
    _upgrade(db_url, _BEFORE_FIX_REVISION, monkeypatch)

    engine = create_engine(db_url)
    with engine.begin() as conn:
        # Simulate a second, already-fully-seeded user (what admin_create_user
        # would have produced) sitting alongside the still-broken bootstrap admin.
        conn.execute(text(
            "INSERT INTO users (id, username, hashed_password, is_admin, is_active, "
            "must_change_password, mfa_enabled, plaid_env) "
            "VALUES (2, 'seeded_user', 'x', 0, 1, 0, 0, 'sandbox')"
        ))
        for name, kind in [("Groceries", "expense"), ("Paycheck", "income")]:
            conn.execute(text(
                "INSERT INTO categories (user_id, name, kind, is_system, is_excluded_from_totals) "
                "VALUES (2, :name, :kind, 1, 0)"
            ), {"name": name, "kind": kind})

    _upgrade(db_url, "head", monkeypatch)

    with engine.connect() as conn:
        count = conn.execute(
            text("SELECT COUNT(*) FROM categories WHERE user_id = 2")
        ).scalar()
    assert count == 2  # untouched — still exactly the 2 rows seeded above, no backfill applied
