"""Regression test for c5d6e7f8a9b0 (ledgers own everything, v0.10.2): seeds a
database at the previous head (v0.10.1: one ledger per sharing group, per-user
categories/buckets/Plaid keys, several admins) with raw SQL, upgrades, and
asserts the collapse into ONE default ledger — every user a member, every
row attached, same-named categories merged (transactions/rules/mappings
repointed), same-named accounts/buckets/budget categories suffixed, a stray
trip-bucket link refunded, Plaid keys carried into credential sets, extra
admins demoted — then proves the downgrade runs and a fresh install gets a
default ledger."""
import os
import shutil
import tempfile

import pytest
from sqlalchemy import create_engine

from alembic import command
from alembic.config import Config
from core import config as core_config

_PREVIOUS_HEAD = "b4c5d6e7f8a9"


def _run(db_url, monkeypatch, fn, revision):
    monkeypatch.setattr(core_config, "DATABASE_URL", db_url)
    cfg = Config("alembic.ini")
    cfg.attributes["configure_logger"] = False
    fn(cfg, revision)


@pytest.fixture
def db_url(monkeypatch):
    monkeypatch.delenv("PLAID_CLIENT_ID", raising=False)
    monkeypatch.delenv("PLAID_SECRET", raising=False)
    tmp = tempfile.mkdtemp(prefix="moneyman-ledger-own-")
    url = f"sqlite:///{os.path.join(tmp, 'm.db')}"
    _run(url, monkeypatch, command.upgrade, _PREVIOUS_HEAD)
    yield url
    shutil.rmtree(tmp, ignore_errors=True)


def _seed(url):
    """v0.10.1-shaped data. users: admin(bootstrap), husband, wife (a 2nd admin), mom.
    Ledgers: admin's own, husband+wife's, mom's."""
    e = create_engine(url)
    with e.begin() as c:
        x = c.exec_driver_sql
        for name, admin in (("husband", 0), ("wife", 1), ("mom", 0)):
            x(f"INSERT INTO users (username, hashed_password, is_admin, is_active, must_change_password, mfa_enabled, plaid_env) "
              f"VALUES ('{name}', 'x', {admin}, 1, 0, 0, 'sandbox')")
        uid = {n: i for i, n in x("SELECT id, username FROM users").fetchall()}
        led_hw = x("INSERT INTO ledgers (name, budget_year_start_month) VALUES ('My ledger', 7)").lastrowid
        led_mom = x("INSERT INTO ledgers (name, budget_year_start_month) VALUES ('My ledger', 1)").lastrowid
        for u, l in (("husband", led_hw), ("wife", led_hw), ("mom", led_mom)):
            x(f"INSERT INTO ledger_members (ledger_id, user_id) VALUES ({l}, {uid[u]})")
        # accounts (same name 'Checking' under two users)
        for name, who in (("Joint", "husband"), ("Checking", "husband"), ("Checking", "mom")):
            x(f"INSERT INTO accounts (name, type, balance, user_id) VALUES ('{name}', 'Checking', 0, {uid[who]})")
        acct = {(n, u): i for i, n, u in x("SELECT id, name, user_id FROM accounts").fetchall()}
        # categories
        def cat(name, kind, who, excl=0):
            return x(f"INSERT INTO categories (name, kind, user_id, is_excluded_from_totals) VALUES ('{name}', '{kind}', {uid[who]}, {excl})").lastrowid
        g_h, g_m = cat("Groceries", "expense", "husband"), cat("Groceries", "expense", "mom")
        ign_h, ign_m = cat("Ignored", "expense", "husband", 1), cat("Ignored", "expense", "mom", 0)
        misc_e, misc_i = cat("Misc", "expense", "husband"), cat("Misc", "income", "mom")
        x(f"INSERT INTO transactions (user_id, account_id, date, description, amount, kind, category_id, source) VALUES ({uid['husband']}, {acct[('Joint', uid['husband'])]}, '2026-09-01', 'a', -10, 'expense', {g_h}, 'manual')")
        x(f"INSERT INTO transactions (user_id, account_id, date, description, amount, kind, category_id, source) VALUES ({uid['mom']}, {acct[('Checking', uid['mom'])]}, '2026-09-02', 'b', -20, 'expense', {g_m}, 'manual')")
        x(f"INSERT INTO category_rules (user_id, pattern, category_id, priority) VALUES ({uid['mom']}, 'KROGER', {g_m}, 100)")
        for who, c_ in (("husband", g_h), ("mom", g_m)):
            x(f"INSERT INTO plaid_category_map (user_id, kind, plaid_key, category_id) VALUES ({uid[who]}, 'expense', 'FOOD', {c_})")
            x(f"INSERT INTO recurring_dismissals (user_id, merchant_normalized, kind) VALUES ({uid[who]}, 'netflix', 'expense')")
        # buckets (same name) + a trip link on mom's ledger with a recorded deduction
        for who, bal in (("husband", 200.0), ("mom", 400.0)):
            x(f"INSERT INTO buckets (user_id, name, is_split_routing, global_weight, balance) VALUES ({uid[who]}, 'Travel', 0, 0, {bal})")
        b_mom = x(f"SELECT id FROM buckets WHERE user_id = {uid['mom']}").scalar()
        x(f"UPDATE ledgers SET trip_bucket_id = {b_mom} WHERE id = {led_mom}")
        x(f"INSERT INTO trip_bucket_deductions (ledger_id, transaction_id, bucket_id, amount) VALUES ({led_mom}, 999, {b_mom}, 100.0)")
        # budget categories (same name in two ledgers) + memberships on the two same-named categories
        bc_h = x(f"INSERT INTO budget_categories (user_id, ledger_id, name) VALUES ({uid['husband']}, {led_hw}, 'Food')").lastrowid
        bc_m = x(f"INSERT INTO budget_categories (user_id, ledger_id, name) VALUES ({uid['mom']}, {led_mom}, 'Food')").lastrowid
        x(f"INSERT INTO budget_category_members (budget_category_id, category_id) VALUES ({bc_h}, {g_h})")
        x(f"INSERT INTO budget_category_members (budget_category_id, category_id) VALUES ({bc_m}, {g_m})")
        # Plaid: husband has his own keys + an item; mom has an item on env keys
        x(f"UPDATE users SET plaid_client_id_encrypted = 'enc-cid', plaid_secret_encrypted = 'enc-sec' WHERE id = {uid['husband']}")
        for who, iid in (("husband", "item-h"), ("mom", "item-m")):
            x(f"INSERT INTO plaid_items (user_id, item_id, status, purpose) VALUES ({uid[who]}, '{iid}', 'active', 'expenses')")
    e.dispose()
    return uid, {"g_h": g_h, "g_m": g_m, "ign_h": ign_h, "misc_e": misc_e, "misc_i": misc_i, "b_mom": b_mom}


def test_upgrade_collapses_everything_into_one_default_ledger(db_url, monkeypatch):
    uid, ids = _seed(db_url)
    _run(db_url, monkeypatch, command.upgrade, "head")
    e = create_engine(db_url)
    with e.connect() as c:
        x = c.exec_driver_sql
        ledgers = x("SELECT id, name, is_default, budget_year_start_month FROM ledgers").fetchall()
        assert len(ledgers) == 1
        lid, name, is_default, bys = ledgers[0]
        assert name == "Default" and is_default == 1
        assert bys == 1  # the surviving ledger is the lowest-id one (the bootstrap admin's), not the husband's
        # every user is a member of it
        assert {r[0] for r in x(f"SELECT user_id FROM ledger_members WHERE ledger_id = {lid}")} == {1, *uid.values()}
        for t in ("accounts", "categories", "category_rules", "ignore_rules", "plaid_category_map", "buckets",
                  "trips", "plaid_items", "recurring_dismissals", "budget_categories"):
            assert x(f"SELECT COUNT(*) FROM {t} WHERE ledger_id != {lid}").scalar() == 0, t
        # categories merged: one Groceries, both transactions + the rule repointed to it
        groceries = x("SELECT id FROM categories WHERE name = 'Groceries'").fetchall()
        assert len(groceries) == 1
        assert x(f"SELECT COUNT(*) FROM transactions WHERE category_id = {groceries[0][0]}").scalar() == 2
        assert x("SELECT category_id FROM category_rules WHERE pattern = 'KROGER'").scalar() == groceries[0][0]
        # the Ignored flag survived the merge (one of the two was excluded)
        assert x("SELECT COUNT(*), MAX(is_excluded_from_totals) FROM categories WHERE name = 'Ignored'").fetchone() == (1, 1)
        # same name but different kinds can't merge: the later kind is suffixed
        assert {r[0] for r in x("SELECT name FROM categories WHERE name LIKE 'Misc%'")} == {"Misc", "Misc (income)"}
        # same-named accounts/buckets/budget categories are suffixed, not lost
        assert sorted(r[0] for r in x("SELECT name FROM accounts WHERE name LIKE 'Checking%'")) == ["Checking", "Checking (2)"]
        assert sorted(r[0] for r in x("SELECT name FROM buckets")) == ["Travel", "Travel (2)"]
        assert sorted(r[0] for r in x("SELECT name FROM budget_categories")) == ["Food", "Food (2)"]
        # a category is a member of ONE budget category after the merge
        assert x(f"SELECT COUNT(*) FROM budget_category_members WHERE category_id = {groceries[0][0]}").scalar() == 1
        # duplicates collapsed
        assert x("SELECT COUNT(*) FROM plaid_category_map").scalar() == 1
        assert x("SELECT COUNT(*) FROM recurring_dismissals").scalar() == 1
        # a non-default ledger's trip link is gone and its deduction refunded
        assert x("SELECT COUNT(*) FROM trip_bucket_deductions").scalar() == 0
        assert x(f"SELECT balance FROM buckets WHERE id = {ids['b_mom']}").scalar() == 500.0
        # Plaid: husband's keys became a set; his item points at it, mom's stays on env keys
        creds = x("SELECT id, name, client_id_encrypted FROM plaid_credentials").fetchall()
        assert [(n, cid) for _, n, cid in creds] == [("husband's keys", "enc-cid")]
        assert x("SELECT credential_id FROM plaid_items WHERE item_id = 'item-h'").scalar() == creds[0][0]
        assert x("SELECT credential_id FROM plaid_items WHERE item_id = 'item-m'").scalar() is None
        # no env keys here, so new links in the default ledger keep working with that set
        assert x("SELECT plaid_credential_id FROM ledgers").scalar() == creds[0][0]
        # exactly one admin: the lowest id; the other was demoted
        assert [r[0] for r in x("SELECT id FROM users WHERE is_admin = 1")] == [1]
    e.dispose()


def test_env_plaid_keys_keep_the_default_ledger_on_env_after_upgrade(db_url, monkeypatch):
    _seed(db_url)
    monkeypatch.setenv("PLAID_CLIENT_ID", "env-id")
    monkeypatch.setenv("PLAID_SECRET", "env-secret")
    _run(db_url, monkeypatch, command.upgrade, "head")
    e = create_engine(db_url)
    with e.connect() as c:
        assert c.exec_driver_sql("SELECT plaid_credential_id FROM ledgers").scalar() is None  # NULL = env keys
    e.dispose()


def test_a_second_admin_is_now_rejected_by_the_database(db_url, monkeypatch):
    _run(db_url, monkeypatch, command.upgrade, "head")
    e = create_engine(db_url)
    with pytest.raises(Exception):
        with e.begin() as c:
            c.exec_driver_sql("INSERT INTO users (username, hashed_password, is_admin, is_active, must_change_password, "
                              "mfa_enabled, plaid_env) VALUES ('second', 'x', 1, 1, 0, 0, 'sandbox')")
    with e.begin() as c:  # a non-admin is fine
        c.exec_driver_sql("INSERT INTO users (username, hashed_password, is_admin, is_active, must_change_password, "
                          "mfa_enabled, plaid_env) VALUES ('regular', 'x', 0, 1, 0, 0, 'sandbox')")
    e.dispose()


def test_fresh_install_has_an_admin_and_one_default_ledger_with_the_admin_in_it(db_url, monkeypatch):
    _run(db_url, monkeypatch, command.upgrade, "head")
    e = create_engine(db_url)
    with e.connect() as c:
        x = c.exec_driver_sql
        assert x("SELECT COUNT(*) FROM users WHERE is_admin = 1").scalar() == 1
        ledgers = x("SELECT id, name, is_default FROM ledgers").fetchall()
        assert len(ledgers) == 1 and ledgers[0][1:] == ("Default", 1)
        assert x("SELECT COUNT(*) FROM ledger_members").scalar() == 1
    e.dispose()


def test_user_in_several_ledgers_is_now_allowed_by_the_schema(db_url, monkeypatch):
    _run(db_url, monkeypatch, command.upgrade, "head")
    e = create_engine(db_url)
    with e.begin() as c:
        x = c.exec_driver_sql
        second = x("INSERT INTO ledgers (name, budget_year_start_month, is_default) VALUES ('Second', 1, 0)").lastrowid
        x(f"INSERT INTO ledger_members (ledger_id, user_id) VALUES ({second}, 1)")  # user 1 is already in Default
        assert x("SELECT COUNT(*) FROM ledger_members WHERE user_id = 1").scalar() == 2
    e.dispose()


def test_downgrade_runs_and_the_upgrade_can_be_reapplied(db_url, monkeypatch):
    _seed(db_url)
    _run(db_url, monkeypatch, command.upgrade, "head")
    _run(db_url, monkeypatch, command.downgrade, _PREVIOUS_HEAD)
    e = create_engine(db_url)
    with e.connect() as c:
        tables = {r[0] for r in c.exec_driver_sql("SELECT name FROM sqlite_master WHERE type='table'")}
        assert "plaid_credentials" not in tables and "ledger_join_requests" not in tables
        cols = {r[1] for r in c.exec_driver_sql("PRAGMA table_info(accounts)")}
        assert "ledger_id" not in cols
    e.dispose()
    _run(db_url, monkeypatch, command.upgrade, "head")
