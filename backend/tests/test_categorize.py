"""core.categorize: rule-first, MCC-fallback, then Uncategorized — and the
user-correction learning loop that writes new top-priority rules."""

from core import categorize
from models.category import CategoryModel
from models.category_rule import CategoryRuleModel
from services import expense_seed_service


def _category(db, name, kind="expense"):
    return db.query(CategoryModel).filter(CategoryModel.name == name, CategoryModel.kind == kind).first()


def test_seed_rule_matches_known_merchant(db, test_user_id, test_scope):
    cat_id = categorize.categorize(db, "STARBUCKS STORE #4521", kind="expense", scope=test_scope)
    assert cat_id == _category(db, "Eating Out").id


def test_delivery_app_overrides_mcc_5812_restaurant_default(db, test_user_id, test_scope):
    """The concrete example from the design: DoorDash and a sit-down
    restaurant often share MCC 5812, but a merchant-name rule must win."""
    cat_id = categorize.categorize(
        db, "DOORDASH*ORDER 12345", kind="expense", scope=test_scope, mcc="5812"
    )
    assert cat_id == _category(db, "Food Delivery").id


def test_mcc_fallback_when_no_rule_matches(db, test_user_id, test_scope):
    cat_id = categorize.categorize(
        db, "SOME UNKNOWN RESTAURANT LLC", kind="expense", scope=test_scope, mcc="5812"
    )
    assert cat_id == _category(db, "Eating Out").id


def test_unmatched_merchant_with_no_mcc_is_uncategorized(db, test_user_id, test_scope):
    cat_id = categorize.categorize(db, "SP * VINTAGE CO", kind="expense", scope=test_scope)
    assert cat_id is None


def test_mcc_never_used_for_income(db, test_user_id, test_scope):
    """MCC has no income equivalent — an income transaction must never fall
    back to it even if a raw_mcc happens to be present."""
    cat_id = categorize.categorize(
        db, "SOME UNKNOWN DEPOSIT", kind="income", scope=test_scope, mcc="5812"
    )
    assert cat_id is None


def test_income_rule_matches_payroll(db, test_user_id, test_scope):
    cat_id = categorize.categorize(db, "ACME CORP PAYROLL", kind="income", scope=test_scope)
    assert cat_id == _category(db, "Paycheck", kind="income").id


def test_expense_rules_never_leak_into_income_lookup(db, test_user_id, test_scope):
    """A merchant string that happens to match an expense rule must not be
    categorized as income just because kind='income' was requested."""
    cat_id = categorize.categorize(db, "STARBUCKS STORE #4521", kind="income", scope=test_scope)
    assert cat_id is None


def test_correction_creates_top_priority_user_rule(db, test_user_id, test_scope):
    groceries = _category(db, "Groceries")
    categorize.learn_from_correction(db, "SQ *CORNER MARKET", groceries.id, scope=test_scope)

    rule = db.query(CategoryRuleModel).filter(CategoryRuleModel.is_user_defined.is_(True)).first()
    assert rule is not None
    assert rule.category_id == groceries.id
    assert rule.priority == 0  # beats every seeded rule (priority >= 10)

    # And it's actually applied on the next categorize() call.
    cat_id = categorize.categorize(db, "SQ *CORNER MARKET #99", kind="expense", scope=test_scope)
    assert cat_id == groceries.id


def test_correction_updates_existing_user_rule_instead_of_duplicating(db, test_user_id, test_scope):
    groceries = _category(db, "Groceries")
    eating_out = _category(db, "Eating Out")

    categorize.learn_from_correction(db, "AMBIGUOUS MERCHANT", groceries.id, scope=test_scope)
    categorize.learn_from_correction(db, "AMBIGUOUS MERCHANT", eating_out.id, scope=test_scope)

    rules = db.query(CategoryRuleModel).filter(CategoryRuleModel.is_user_defined.is_(True)).all()
    assert len(rules) == 1
    assert rules[0].category_id == eating_out.id


def test_missing_mcc_file_degrades_gracefully_instead_of_crashing(monkeypatch):
    """Regression: a deploy that doesn't ship backend/static_data/mcc_codes.csv (e.g.
    a manual file sync that missed a new directory) must not take the whole
    backend down at import time — MCC is a fallback tier, not load-bearing."""
    monkeypatch.setattr(expense_seed_service, "_MCC_CSV_PATH", "/nonexistent/mcc_codes.csv")
    result = expense_seed_service._load_mcc_map()
    assert result == {}


def test_seed_categories_cover_both_kinds(db):
    expense_names = {c.name for c in db.query(CategoryModel).filter(CategoryModel.kind == "expense").all()}
    income_names = {c.name for c in db.query(CategoryModel).filter(CategoryModel.kind == "income").all()}
    assert "Groceries" in expense_names
    assert "Food Delivery" in expense_names
    assert "Paycheck" in income_names
    assert expense_names.isdisjoint(income_names)
