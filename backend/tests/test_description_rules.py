"""Rename rules (v0.10.3): `COT*HTL` -> "Capital One Travel - Hotel". Literal case-insensitive contains-match on the ORIGINAL
description; always applies to future syncs/imports, to existing transactions only when asked; the original text is kept;
overlapping rules that would name things differently must be resolved by the user; deleting a rule never un-renames.
See docs/planned/v0.10.3.md item 4."""
import os
import shutil
import tempfile
from datetime import date

import pytest
from cryptography.fernet import Fernet
from sqlalchemy import create_engine

from alembic import command
from alembic.config import Config
from core import config, config as core_config
from models.description_rule import DescriptionRuleModel
from models.transaction import TransactionModel
from services import description_rule_service, plaid_sync_service
from core.scope import Scope
from test_income_credits_hysa import _make_item_account  # noqa: E402


RAW = "COT*HTL844-422-6922MA"


def _account(client, name="Card"):
    resp = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": 0})
    assert resp.status_code == 201, resp.text
    return resp.json()["id"]


def _txn(db, user_id, account_id, desc, amount=-100.0, kind="expense", day=date(2026, 9, 5), **extra):
    t = TransactionModel(user_id=user_id, account_id=account_id, date=day, description=desc, amount=amount, kind=kind,
                         source="plaid", external_id=f"{desc}-{day}-{amount}", **extra)
    db.add(t)
    db.commit()
    db.refresh(t)
    return t


def _rule(client, match="COT*HTL", name="Capital One Travel - Hotel", **extra):
    return client.post("/api/expenses/description-rules", json={"match_text": match, "new_name": name, **extra})


def _cat(client, name, kind="expense"):
    return next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": kind}).json() if c["name"] == name)


# ── matching ─────────────────────────────────────────────────────────────────

def test_matching_is_literal_case_insensitive_contains(client, db, test_user_id):
    acct = _account(client)
    hit = _txn(db, test_user_id, acct, RAW)
    lower = _txn(db, test_user_id, acct, "purchase cot*htl hotel", amount=-5.0)
    miss_regex = _txn(db, test_user_id, acct, "COTTTHTL SOMETHING", amount=-6.0)   # would match the regex COT*HTL
    miss = _txn(db, test_user_id, acct, "COTHTL844", amount=-7.0)                    # no literal '*'
    resp = _rule(client, apply_to_existing=True)
    assert resp.status_code == 201 and resp.json()["updated_count"] == 2
    db.expire_all()
    assert db.get(TransactionModel, hit.id).description == "Capital One Travel - Hotel"
    assert db.get(TransactionModel, lower.id).description == "Capital One Travel - Hotel"
    assert db.get(TransactionModel, miss_regex.id).description == "COTTTHTL SOMETHING"
    assert db.get(TransactionModel, miss.id).description == "COTHTL844"


def test_the_original_text_is_kept_and_listed(client, db, test_user_id):
    acct = _account(client)
    t = _txn(db, test_user_id, acct, RAW)
    _rule(client, apply_to_existing=True)
    row = next(r for r in client.get("/api/expenses/transactions").json() if r["id"] == t.id)
    assert row["description"] == "Capital One Travel - Hotel" and row["original_description"] == RAW


# ── past / future ────────────────────────────────────────────────────────────

def test_existing_transactions_are_untouched_unless_asked(client, db, test_user_id):
    acct = _account(client)
    t = _txn(db, test_user_id, acct, RAW)
    assert client.get("/api/expenses/description-rules/preview", params={"match_text": "cot*htl"}).json()["count"] == 1
    resp = _rule(client)  # apply_to_existing defaults to false
    assert resp.status_code == 201 and resp.json()["updated_count"] == 0
    db.expire_all()
    assert db.get(TransactionModel, t.id).description == RAW


def test_future_syncs_are_renamed_and_keep_their_original(client, db, test_user_id, fake_plaid_client, monkeypatch):
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())
    fake_plaid_client.accounts_get = lambda req: {"accounts": []}
    item, acct = _make_item_account(db, test_user_id)
    _rule(client)

    def t(tid, amount, name, primary=None):
        return {"account_id": "acc-1", "transaction_id": tid, "amount": amount, "name": name, "merchant_name": None,
                "date": date(2026, 9, 3), "personal_finance_category": {"primary": primary} if primary else None}

    fake_plaid_client.transactions_sync = lambda req: {"added": [t("a", 350.0, RAW), t("b", 12.0, "Starbucks")],
                                                       "modified": [], "removed": [], "has_more": False, "next_cursor": "c"}
    plaid_sync_service.sync_item(db, item)
    rows = {r.external_id: r for r in db.query(TransactionModel).all()}
    assert rows["a"].description == "Capital One Travel - Hotel" and rows["a"].original_description == RAW
    assert rows["b"].description == "Starbucks" and rows["b"].original_description is None

    # a later "modified" event from Plaid keeps the rename and the original
    fake_plaid_client.transactions_sync = lambda req: {"added": [], "modified": [t("a", 360.0, RAW)], "removed": [],
                                                       "has_more": False, "next_cursor": "c2"}
    plaid_sync_service.sync_item(db, item)
    db.expire_all()
    again = db.query(TransactionModel).filter_by(external_id="a").one()
    assert again.amount == -360.0 and again.description == "Capital One Travel - Hotel" and again.original_description == RAW


def test_a_rename_never_changes_the_hysa_classification(client, db, test_user_id, fake_plaid_client, monkeypatch):
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())
    fake_plaid_client.accounts_get = lambda req: {"accounts": []}
    item, _ = _make_item_account(db, test_user_id)
    _rule(client, match="FID BKG SVC", name="Fidelity HYSA")
    fake_plaid_client.transactions_sync = lambda req: {"added": [{
        "account_id": "acc-1", "transaction_id": "f", "amount": -2000.0, "name": "FID BKG SVC LLC******1234", "merchant_name": None,
        "date": date(2026, 9, 3), "personal_finance_category": {"primary": "TRANSFER_IN"}}],
        "modified": [], "removed": [], "has_more": False, "next_cursor": "c"}
    plaid_sync_service.sync_item(db, item)
    row = db.query(TransactionModel).filter_by(external_id="f").one()
    assert row.description == "Fidelity HYSA" and row.kind == "hysa_from"   # still a HYSA move


# ── editing and deleting ─────────────────────────────────────────────────────

def test_editing_a_rule_can_reapply_to_what_it_already_renamed(client, db, test_user_id):
    acct = _account(client)
    t = _txn(db, test_user_id, acct, RAW)
    rule = _rule(client, apply_to_existing=True).json()
    resp = client.put(f"/api/expenses/description-rules/{rule['id']}", json={"new_name": "CapOne Travel Hotel", "apply_to_existing": True})
    assert resp.status_code == 200 and resp.json()["updated_count"] == 1
    db.expire_all()
    assert db.get(TransactionModel, t.id).description == "CapOne Travel Hotel"
    # without apply_to_existing only the rule changes
    client.put(f"/api/expenses/description-rules/{rule['id']}", json={"new_name": "Hotel (again)"})
    db.expire_all()
    assert db.get(TransactionModel, t.id).description == "CapOne Travel Hotel"


def test_deleting_a_rule_keeps_past_renames_and_stops_future_ones(client, db, test_user_id):
    acct = _account(client)
    t = _txn(db, test_user_id, acct, RAW)
    rule = _rule(client, apply_to_existing=True).json()
    assert client.delete(f"/api/expenses/description-rules/{rule['id']}").status_code == 200
    db.expire_all()
    assert db.get(TransactionModel, t.id).description == "Capital One Travel - Hotel"          # past keeps its name
    scope = Scope(user_id=test_user_id, ledger_id=client.get("/api/ledgers").json()["active_ledger_id"])
    assert description_rule_service.rename_for_new(db, scope, RAW, "expense") == (RAW, None, None)  # future stops


def test_a_hand_edit_remembers_the_original(client, db, test_user_id):
    acct = _account(client)
    t = _txn(db, test_user_id, acct, RAW)
    resp = client.patch(f"/api/expenses/transactions/{t.id}", json={"description": "My hotel"})
    assert resp.status_code == 200
    db.expire_all()
    row = db.get(TransactionModel, t.id)
    assert row.description == "My hotel" and row.original_description == RAW


def test_the_sheet_can_find_the_rules_that_match_a_transaction(client, db, test_user_id):
    acct = _account(client)
    t = _txn(db, test_user_id, acct, RAW)
    other = _txn(db, test_user_id, acct, "Starbucks", amount=-4.0)
    rule = _rule(client, apply_to_existing=True).json()
    got = client.get(f"/api/expenses/transactions/{t.id}/rules").json()      # renamed already: still found via the original
    assert [r["id"] for r in got] == [rule["id"]]
    assert client.get(f"/api/expenses/transactions/{other.id}/rules").json() == []


# ── conflicts ────────────────────────────────────────────────────────────────

def test_overlapping_rules_with_different_names_ask_the_user(client):
    first = _rule(client, match="COT*HTL", name="Capital One Travel - Hotel").json()
    resp = _rule(client, match="COT*HTL844", name="Cap One Hotel 844")
    assert resp.status_code == 409
    detail = resp.json()["detail"]
    assert detail["code"] == "rule_conflict" and [c["id"] for c in detail["conflicts"]] == [first["id"]]
    assert len(client.get("/api/expenses/description-rules").json()) == 1       # nothing was created


def test_replacing_the_conflicting_rule_resolves_it(client):
    first = _rule(client, match="COT*HTL", name="Capital One Travel - Hotel").json()
    resp = _rule(client, match="COT*HTL844", name="Cap One Hotel 844", replace_conflicts=True)
    assert resp.status_code == 201
    rules = client.get("/api/expenses/description-rules").json()
    assert [r["match_text"] for r in rules] == ["COT*HTL844"] and rules[0]["id"] != first["id"]


def test_same_text_is_a_conflict_even_with_the_same_name_but_an_overlap_with_the_same_name_is_fine(client):
    _rule(client, match="COT*HTL", name="Hotel")
    assert _rule(client, match="cot*htl", name="Hotel").status_code == 409        # identical text = a duplicate
    assert _rule(client, match="COT*HTL844", name="Hotel").status_code == 201     # overlaps but names it the same


def test_editing_into_a_conflict_is_also_refused(client):
    a = _rule(client, match="COT*HTL", name="Hotel").json()
    b = _rule(client, match="COT*FLT", name="Flight").json()
    resp = client.put(f"/api/expenses/description-rules/{b['id']}", json={"match_text": "COT*HTL"})
    assert resp.status_code == 409 and resp.json()["detail"]["conflicts"][0]["id"] == a["id"]


def test_if_overlapping_rules_exist_anyway_the_more_specific_one_wins(client, db, test_user_id):
    scope = Scope(user_id=test_user_id, ledger_id=client.get("/api/ledgers").json()["active_ledger_id"])
    for text, name in (("COT", "Short"), ("COT*HTL", "Long")):
        db.add(DescriptionRuleModel(user_id=test_user_id, ledger_id=scope.ledger_id, match_text=text, new_name=name))
    db.commit()
    assert description_rule_service.rename_for_new(db, scope, RAW, "expense")[0] == "Long"


# ── category (optional) ──────────────────────────────────────────────────────

def test_a_rule_can_also_set_the_category(client, db, test_user_id):
    acct = _account(client)
    travel = _cat(client, "Travel")
    t = _txn(db, test_user_id, acct, RAW)
    income = _txn(db, test_user_id, acct, "COT*HTL REFUND", amount=50.0, kind="income")
    _rule(client, category_id=travel, apply_to_existing=True)
    db.expire_all()
    assert db.get(TransactionModel, t.id).category_id == travel
    assert db.get(TransactionModel, income.id).category_id is None     # an expense category never lands on income
    assert db.get(TransactionModel, income.id).description == "Capital One Travel - Hotel"


def test_validation_and_unknown_category(client):
    assert _rule(client, match=" ").status_code == 400
    assert _rule(client, name="").status_code == 400
    assert _rule(client, category_id=999999).status_code == 404


# ── ledger scoping ───────────────────────────────────────────────────────────

def test_rules_belong_to_their_ledger(client, db, test_user_id):
    from ledger_helpers import user_in_new_ledger
    _rule(client)
    outsider, _uid, _lid = user_in_new_ledger("rules_outsider")
    assert outsider.get("/api/expenses/description-rules").json() == []
    assert _rule(outsider, match="COT*HTL", name="Mine").status_code == 201      # no conflict across ledgers


# ── migration ────────────────────────────────────────────────────────────────

def test_migration_adds_the_table_and_downgrade_restores_original_wording(monkeypatch):
    tmp = tempfile.mkdtemp(prefix="moneyman-desc-rules-")
    url = f"sqlite:///{os.path.join(tmp, 'm.db')}"

    def run(fn, rev):
        monkeypatch.setattr(core_config, "DATABASE_URL", url)
        cfg = Config("alembic.ini")
        cfg.attributes["configure_logger"] = False
        fn(cfg, rev)

    try:
        monkeypatch.delenv("PLAID_CLIENT_ID", raising=False)
        monkeypatch.delenv("PLAID_SECRET", raising=False)
        run(command.upgrade, "e7f8a9b0c1d2")
        e = create_engine(url)
        with e.begin() as c:
            x = c.exec_driver_sql
            uid = x("INSERT INTO users (username, hashed_password, is_admin, is_active, must_change_password, mfa_enabled, plaid_env) "
                    "VALUES ('u', 'x', 0, 1, 0, 0, 'sandbox')").lastrowid
            lid = x("SELECT id FROM ledgers LIMIT 1").fetchone()[0]
            acct = x(f"INSERT INTO accounts (name, type, balance, user_id, ledger_id) VALUES ('Chk', 'checking', 0, {uid}, {lid})").lastrowid
            x("INSERT INTO transactions (user_id, account_id, date, description, original_description, amount, kind, source, external_id) "
              f"VALUES ({uid}, {acct}, '2026-09-01', 'Capital One Travel - Hotel', '{RAW}', -5, 'expense', 'plaid', 'z1')")
            x(f"INSERT INTO description_rules (user_id, ledger_id, match_text, new_name) VALUES ({uid}, {lid}, 'COT*HTL', 'Hotel')")
        run(command.downgrade, "d6e7f8a9b0c1")
        with e.connect() as c:
            assert c.exec_driver_sql("SELECT description FROM transactions WHERE external_id = 'z1'").fetchone()[0] == RAW
            tables = {r[0] for r in c.exec_driver_sql("SELECT name FROM sqlite_master WHERE type='table'").fetchall()}
            assert "description_rules" not in tables
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
