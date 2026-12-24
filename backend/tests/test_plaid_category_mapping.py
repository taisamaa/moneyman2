"""Auto-categorize: mapping Plaid's categories onto the USER'S OWN categories.

The case that motivated it: a user whose categories are all custom-named
("Outside Food", "Doordash Food"…) so name-based defaults matched nothing and
most synced transactions stayed Uncategorized.
"""
from datetime import date

import pytest
from cryptography.fernet import Fernet

from core import config, plaid_crypto
from models.account import AccountModel
from models.category import CategoryModel
from models.plaid_category_map import PlaidCategoryMapModel
from models.plaid_item import PlaidItemModel
from models.transaction import TransactionModel
from services import plaid_sync_service
from ledger_helpers import ledger_of


@pytest.fixture(autouse=True)
def _encryption_key(monkeypatch):
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())


@pytest.fixture
def custom_categories(db, test_user_id):
    """Replace the seeded starter set with a user's own naming (keeping the
    system 'Ignored' category, as a real install has it)."""
    db.query(CategoryModel).filter(
        CategoryModel.user_id == test_user_id, CategoryModel.is_system.isnot(True)
    ).delete()
    starter_names = ["Eating Out", "Food Delivery", "Groceries", "Gas", "Shopping", "Bills & Utilities",
                     "Subscriptions", "Entertainment", "Travel", "Health", "Transfers", "Other"]
    db.query(CategoryModel).filter(
        CategoryModel.user_id == test_user_id, CategoryModel.name.in_(starter_names)
    ).delete(synchronize_session=False)
    for name in ("Outside Food", "Doordash Food", "Amazon Shopping"):
        db.add(CategoryModel(user_id=test_user_id, ledger_id=ledger_of(test_user_id), name=name, kind="expense", is_system=False))
    db.commit()
    return {c.name: c.id for c in db.query(CategoryModel).filter_by(user_id=test_user_id)}


def _item_and_account(db, user_id, type_="credit card"):
    item = PlaidItemModel(
        user_id=user_id, ledger_id=ledger_of(user_id), item_id="i1", institution_name="Chase", status="active", purpose="expenses",
        access_token_encrypted=plaid_crypto.encrypt_token("tok"),
    )
    db.add(item)
    db.commit()
    acct = AccountModel(user_id=user_id, ledger_id=ledger_of(user_id), name="Card", type=type_, balance=0.0, is_plaid_linked=True,
                        plaid_item_id=item.id, plaid_account_id="acc-1")
    db.add(acct)
    db.flush()
    db.commit()
    return item, acct


def _txn(tid, name, amount, primary=None, detailed=None):
    return {"account_id": "acc-1", "transaction_id": tid, "amount": amount, "name": name, "merchant_name": None,
            "date": date(2026, 8, 1),
            "personal_finance_category": {"primary": primary, "detailed": detailed} if primary else None}


def _sync(db, fake, item, txns):
    fake.transactions_sync = lambda req: {"added": txns, "modified": [], "removed": [], "has_more": False,
                                          "next_cursor": "c"}
    fake.accounts_get = lambda req: {"accounts": []}
    plaid_sync_service.sync_item(db, item)


RESTAURANT = ("FOOD_AND_DRINK", "FOOD_AND_DRINK_RESTAURANT")
GROCERIES = ("FOOD_AND_DRINK", "FOOD_AND_DRINK_GROCERIES")
RIDES = ("TRANSPORTATION", "TRANSPORTATION_TAXIS_AND_RIDE_SHARES")


def _cat_name(db, category_id):
    return db.query(CategoryModel).filter_by(id=category_id).one().name if category_id else None


def _by_id(db):
    return {t.external_id: t for t in db.query(TransactionModel)}


def test_plaid_category_is_stored_on_synced_transactions(db, fake_plaid_client, test_user_id, custom_categories):
    item, _ = _item_and_account(db, test_user_id)
    _sync(db, fake_plaid_client, item, [_txn("a", "Bistro", 20.0, *RESTAURANT)])
    t = _by_id(db)["a"]
    assert (t.plaid_category_primary, t.plaid_category_detailed) == RESTAURANT


def test_custom_named_categories_are_not_matched_by_name(db, fake_plaid_client, test_user_id, custom_categories):
    """The bug: no category is called 'Eating Out' / 'Groceries', so nothing is assigned."""
    item, _ = _item_and_account(db, test_user_id)
    _sync(db, fake_plaid_client, item, [_txn("a", "Bistro", 20.0, *RESTAURANT), _txn("b", "Market", 30.0, *GROCERIES)])
    assert [t.category_id for t in db.query(TransactionModel)] == [None, None]


def test_groups_list_counts_samples_and_suggestions(client, db, fake_plaid_client, test_user_id, custom_categories):
    item, _ = _item_and_account(db, test_user_id, type_="checking")   # so the payroll deposit is income
    _sync(db, fake_plaid_client, item, [
        _txn("a", "Bistro 44", 20.0, *RESTAURANT), _txn("b", "Bistro 44", 25.0, *RESTAURANT),
        _txn("c", "Noodle Bar", 15.0, *RESTAURANT), _txn("d", "Uber", 18.0, *RIDES),
        _txn("e", "Payroll", -3000.0, "INCOME", "INCOME_WAGES"),
    ])
    data = client.get("/api/expenses/plaid-categories").json()
    assert data["without_plaid_category"] == 0
    groups = {g["plaid_key"]: g for g in data["groups"]}
    r = groups["FOOD_AND_DRINK_RESTAURANT"]
    assert (r["count"], r["uncategorized"], r["kind"]) == (3, 3, "expense")
    assert r["sample_merchants"][0] == "Bistro 44"            # most frequent first
    assert r["suggested_name"] == "Eating Out" and r["suggested_category_id"] is None   # user has no such category
    assert groups["TRANSPORTATION_TAXIS_AND_RIDE_SHARES"]["suggested_name"] == "Taxis & Ride Shares"
    assert groups["INCOME_WAGES"]["kind"] == "income"
    assert data["groups"][0]["plaid_key"] == "FOOD_AND_DRINK_RESTAURANT"   # biggest backlog first


def test_group_suggestion_points_at_an_existing_category_when_the_name_matches(
    client, db, fake_plaid_client, test_user_id
):
    item, _ = _item_and_account(db, test_user_id)     # seeded starter set is intact here
    _sync(db, fake_plaid_client, item, [_txn("a", "Market", 30.0, "GENERAL_MERCHANDISE", "GENERAL_MERCHANDISE_ELECTRONICS")])
    g = client.get("/api/expenses/plaid-categories").json()["groups"][0]
    assert g["suggested_name"] == "Shopping" and g["suggested_category_id"] is not None


def test_apply_mapping_files_uncategorized_and_never_overwrites(
    client, db, fake_plaid_client, test_user_id, custom_categories
):
    item, _ = _item_and_account(db, test_user_id)
    _sync(db, fake_plaid_client, item, [
        _txn("a", "Bistro", 20.0, *RESTAURANT), _txn("b", "Noodle", 15.0, *RESTAURANT),
        _txn("c", "Hand picked", 12.0, *RESTAURANT), _txn("d", "Market", 30.0, *GROCERIES)])
    by = _by_id(db)
    by["c"].category_id = custom_categories["Amazon Shopping"]          # the user's own choice
    db.commit()

    resp = client.post("/api/expenses/plaid-categories", json={"choices": [
        {"kind": "expense", "plaid_key": "FOOD_AND_DRINK_RESTAURANT", "category_id": custom_categories["Outside Food"]}]})
    assert resp.status_code == 200, resp.text
    assert resp.json() == {"mappings_saved": 1, "categories_created": [], "transactions_categorized": 2}

    db.expire_all()
    got = {k: _cat_name(db, v.category_id) for k, v in _by_id(db).items()}
    assert got == {"a": "Outside Food", "b": "Outside Food", "c": "Amazon Shopping", "d": None}


def test_apply_can_create_a_new_category(client, db, fake_plaid_client, test_user_id, custom_categories):
    item, _ = _item_and_account(db, test_user_id)
    _sync(db, fake_plaid_client, item, [_txn("a", "Market", 30.0, *GROCERIES), _txn("b", "Market", 31.0, *GROCERIES)])
    resp = client.post("/api/expenses/plaid-categories", json={"choices": [
        {"kind": "expense", "plaid_key": "FOOD_AND_DRINK_GROCERIES", "new_category_name": "Groceries"}]})
    assert resp.json() == {"mappings_saved": 1, "categories_created": ["Groceries"], "transactions_categorized": 2}
    db.expire_all()
    assert {_cat_name(db, t.category_id) for t in db.query(TransactionModel)} == {"Groceries"}
    # naming a category that already exists reuses it rather than failing
    again = client.post("/api/expenses/plaid-categories", json={"choices": [
        {"kind": "expense", "plaid_key": "FOOD_AND_DRINK_RESTAURANT", "new_category_name": "Groceries"}]})
    assert again.status_code == 200 and again.json()["categories_created"] == []


def test_future_syncs_use_the_users_mapping(client, db, fake_plaid_client, test_user_id, custom_categories):
    item, _ = _item_and_account(db, test_user_id)
    client.post("/api/expenses/plaid-categories", json={"choices": [
        {"kind": "expense", "plaid_key": "FOOD_AND_DRINK_RESTAURANT", "category_id": custom_categories["Outside Food"]}]})
    _sync(db, fake_plaid_client, item, [_txn("new", "Brand New Diner", 22.0, *RESTAURANT)])
    assert _cat_name(db, _by_id(db)["new"].category_id) == "Outside Food"


def test_detailed_mapping_beats_primary_and_merchant_rules_beat_both(
    client, db, fake_plaid_client, test_user_id, custom_categories
):
    item, _ = _item_and_account(db, test_user_id)
    db.add(CategoryModel(user_id=test_user_id, ledger_id=ledger_of(test_user_id), name="Subscriptions", kind="expense", is_system=False))
    db.commit()
    cats = {c.name: c.id for c in db.query(CategoryModel).filter_by(user_id=test_user_id)}
    client.post("/api/expenses/plaid-categories", json={"choices": [
        {"kind": "expense", "plaid_key": "FOOD_AND_DRINK", "category_id": cats["Outside Food"]},
        {"kind": "expense", "plaid_key": "FOOD_AND_DRINK_GROCERIES", "category_id": cats["Amazon Shopping"]}]})
    _sync(db, fake_plaid_client, item, [
        _txn("g", "Market", 30.0, *GROCERIES),                 # detailed mapping wins over the primary one
        _txn("r", "Fancy Diner", 40.0, *RESTAURANT),           # falls back to the primary mapping
        _txn("n", "NETFLIX.COM", 15.0, "ENTERTAINMENT", "ENTERTAINMENT_TV_AND_MOVIES"),  # seeded merchant rule
    ])
    by = _by_id(db)
    assert _cat_name(db, by["g"].category_id) == "Amazon Shopping"
    assert _cat_name(db, by["r"].category_id) == "Outside Food"
    assert _cat_name(db, by["n"].category_id) == "Subscriptions"          # rule beats the Plaid category


def test_mapping_is_per_kind_and_per_ledger(client, db, fake_plaid_client, test_user_id, test_scope, custom_categories):
    from core.scope import Scope
    from ledger_helpers import user_in_new_ledger
    item, _ = _item_and_account(db, test_user_id)
    _other_client, other_uid, other_lid = user_in_new_ledger("other")
    other_cat = db.query(CategoryModel).filter_by(ledger_id=other_lid, name="Groceries").one()

    # my mapping is expense-kind only: an income-kind transaction with the same Plaid key is untouched
    client.post("/api/expenses/plaid-categories", json={"choices": [
        {"kind": "expense", "plaid_key": "FOOD_AND_DRINK_RESTAURANT", "category_id": custom_categories["Outside Food"]}]})
    from core.categorize import categorize
    assert categorize(db, "x", "income", test_scope, plaid_category=RESTAURANT) is None
    # …and another ledger's map is separate from mine
    assert categorize(db, "x", "expense", Scope(other_uid, other_lid), plaid_category=RESTAURANT) != custom_categories["Outside Food"]
    # I can't file into another ledger's category
    resp = client.post("/api/expenses/plaid-categories", json={"choices": [
        {"kind": "expense", "plaid_key": "FOOD_AND_DRINK_GROCERIES", "category_id": other_cat.id}]})
    assert resp.status_code == 404


def test_apply_validates_and_is_all_or_nothing(client, db, fake_plaid_client, test_user_id, custom_categories):
    item, _ = _item_and_account(db, test_user_id)
    _sync(db, fake_plaid_client, item, [_txn("a", "Bistro", 20.0, *RESTAURANT)])
    resp = client.post("/api/expenses/plaid-categories", json={"choices": [
        {"kind": "expense", "plaid_key": "FOOD_AND_DRINK_RESTAURANT", "category_id": custom_categories["Outside Food"]},
        {"kind": "expense", "plaid_key": "FOOD_AND_DRINK_GROCERIES", "category_id": 999999}]})
    assert resp.status_code == 404
    db.expire_all()
    assert db.query(PlaidCategoryMapModel).count() == 0                      # first choice rolled back too
    assert _by_id(db)["a"].category_id is None
    assert client.post("/api/expenses/plaid-categories", json={"choices": [
        {"kind": "expense", "plaid_key": "X"}]}).status_code == 400          # neither a category nor a name
    assert client.post("/api/expenses/plaid-categories", json={"choices": [
        {"kind": "income", "plaid_key": "INCOME_WAGES", "category_id": custom_categories["Outside Food"]}]}).status_code == 400
    assert client.post("/api/expenses/plaid-categories", json={"choices": [
        {"kind": "billpay", "plaid_key": "X", "new_category_name": "Z"}]}).status_code == 400


def test_rescan_backfills_the_plaid_category_on_existing_rows_then_mapping_fills_them(
    client, db, fake_plaid_client, test_user_id, custom_categories
):
    """The user's situation: ~1,000 transactions synced BEFORE the Plaid category
    was stored. A re-scan populates it (without touching categories), after
    which the mapping can file them."""
    item, _ = _item_and_account(db, test_user_id)
    _sync(db, fake_plaid_client, item, [_txn("a", "Bistro", 20.0), _txn("b", "Diner", 22.0)])   # no category data yet
    assert client.get("/api/expenses/plaid-categories").json() == {"groups": [], "without_plaid_category": 2}

    fake_plaid_client.transactions_sync = lambda req: {
        "added": [_txn("a", "Bistro", 20.0, *RESTAURANT), _txn("b", "Diner", 22.0, *RESTAURANT)],
        "modified": [], "removed": [], "has_more": False, "next_cursor": "c2"}
    assert client.post(f"/api/plaid/items/{item.id}/rescan-categories").status_code == 200
    data = client.get("/api/expenses/plaid-categories").json()
    assert data["without_plaid_category"] == 0 and data["groups"][0]["count"] == 2

    client.post("/api/expenses/plaid-categories", json={"choices": [
        {"kind": "expense", "plaid_key": "FOOD_AND_DRINK_RESTAURANT", "category_id": custom_categories["Outside Food"]}]})
    db.expire_all()
    assert {_cat_name(db, t.category_id) for t in db.query(TransactionModel)} == {"Outside Food"}


# --------------------------------------------------------------------------
# Delivery-platform split: Plaid files a DoorDash order the same as a
# sit-down restaurant (FOOD_AND_DRINK_RESTAURANT) — these tests are the
# user's own real situation: separate "Doordash Food" and "Outside Food"
# categories that the plain Plaid-category tier can't tell apart.
# --------------------------------------------------------------------------

def test_delivery_orders_form_their_own_group_separate_from_real_restaurants(
    client, db, fake_plaid_client, test_user_id, custom_categories
):
    item, _ = _item_and_account(db, test_user_id)
    _sync(db, fake_plaid_client, item, [
        _txn("d1", "DD *DOORDASH EGGHOLIC-", 20.0, *RESTAURANT),
        _txn("d2", "DD *DOORDASH CHIPOTLEM", 18.0, *RESTAURANT),
        _txn("r1", "Bistro 44", 30.0, *RESTAURANT),
    ])
    data = client.get("/api/expenses/plaid-categories").json()
    by_key = {g["plaid_key"]: g for g in data["groups"]}
    assert set(by_key) == {"family:doordash", "FOOD_AND_DRINK_RESTAURANT"}
    assert by_key["family:doordash"]["count"] == 2
    assert by_key["family:doordash"]["label"] == "DoorDash"
    assert by_key["family:doordash"]["subtitle"] == "Delivery platform"
    assert by_key["FOOD_AND_DRINK_RESTAURANT"]["count"] == 1


def test_delivery_group_suggests_a_category_containing_the_platform_name(
    client, db, fake_plaid_client, test_user_id, custom_categories
):
    item, _ = _item_and_account(db, test_user_id)
    _sync(db, fake_plaid_client, item, [_txn("d1", "DD *DOORDASH EGGHOLIC-", 20.0, *RESTAURANT)])
    g = client.get("/api/expenses/plaid-categories").json()["groups"][0]
    assert g["suggested_category_id"] == custom_categories["Doordash Food"]


def test_delivery_group_is_detected_even_without_a_stored_plaid_category(
    client, db, fake_plaid_client, test_user_id, custom_categories
):
    """Rows synced before Plaid's category was stored: family matching is
    merchant-text-only, so it still works — unlike the Plaid-category tier,
    which would count these toward without_plaid_category instead."""
    item, _ = _item_and_account(db, test_user_id)
    _sync(db, fake_plaid_client, item, [_txn("d1", "DD *DOORDASH EGGHOLIC-", 20.0)])  # no personal_finance_category
    data = client.get("/api/expenses/plaid-categories").json()
    assert data["without_plaid_category"] == 0
    assert data["groups"][0]["plaid_key"] == "family:doordash"


def test_applying_a_delivery_choice_creates_a_rule_that_future_syncs_use(
    client, db, fake_plaid_client, test_user_id, custom_categories
):
    item, _ = _item_and_account(db, test_user_id)
    _sync(db, fake_plaid_client, item, [
        _txn("d1", "DD *DOORDASH EGGHOLIC-", 20.0, *RESTAURANT),
        _txn("d2", "DD *DOORDASH CHIPOTLEM", 18.0, *RESTAURANT),
        _txn("r1", "Bistro 44", 30.0, *RESTAURANT),
    ])
    resp = client.post("/api/expenses/plaid-categories", json={"choices": [
        {"kind": "expense", "plaid_key": "family:doordash", "category_id": custom_categories["Doordash Food"]}]})
    assert resp.status_code == 200, resp.text
    assert resp.json() == {"mappings_saved": 1, "categories_created": [], "transactions_categorized": 2}

    db.expire_all()
    got = {t.external_id: _cat_name(db, t.category_id) for t in db.query(TransactionModel)}
    assert got == {"d1": "Doordash Food", "d2": "Doordash Food", "r1": None}   # the real restaurant is untouched

    # …and a brand new DoorDash order on a later sync is filed the same way
    _sync(db, fake_plaid_client, item, [_txn("d3", "DD *DOORDASH TACOPLACE", 15.0, *RESTAURANT)])
    db.expire_all()
    assert _cat_name(db, db.query(TransactionModel).filter_by(external_id="d3").one().category_id) == "Doordash Food"


def test_delivery_choice_does_not_touch_transactions_the_user_already_categorized(
    client, db, fake_plaid_client, test_user_id, custom_categories
):
    item, _ = _item_and_account(db, test_user_id)
    _sync(db, fake_plaid_client, item, [_txn("d1", "DD *DOORDASH EGGHOLIC-", 20.0, *RESTAURANT)])
    by = _by_id(db)
    by["d1"].category_id = custom_categories["Amazon Shopping"]  # e.g. a DoorDash grocery order, categorized by hand
    db.commit()
    client.post("/api/expenses/plaid-categories", json={"choices": [
        {"kind": "expense", "plaid_key": "family:doordash", "category_id": custom_categories["Doordash Food"]}]})
    db.expire_all()
    assert _cat_name(db, _by_id(db)["d1"].category_id) == "Amazon Shopping"


def test_delivery_choice_can_create_a_new_category(client, db, fake_plaid_client, test_user_id, custom_categories):
    item, _ = _item_and_account(db, test_user_id)
    _sync(db, fake_plaid_client, item, [_txn("g1", "GRUBHUB - THAI HOUSE", 25.0, *RESTAURANT)])
    resp = client.post("/api/expenses/plaid-categories", json={"choices": [
        {"kind": "expense", "plaid_key": "family:grubhub", "new_category_name": "Grubhub Food"}]})
    assert resp.json()["categories_created"] == ["Grubhub Food"]
    db.expire_all()
    assert _cat_name(db, _by_id(db)["g1"].category_id) == "Grubhub Food"


def test_a_correction_made_the_old_way_and_the_new_auto_categorize_way_share_one_rule(
    client, db, fake_plaid_client, test_user_id, custom_categories
):
    """Both paths (per-transaction correction, and the Auto-categorize
    screen) learn into the SAME rule — whichever runs last wins, and neither
    leaves a duplicate/competing rule behind."""
    item, _ = _item_and_account(db, test_user_id)
    _sync(db, fake_plaid_client, item, [
        _txn("d1", "DD *DOORDASH EGGHOLIC-", 20.0, *RESTAURANT),
        _txn("d2", "DD *DOORDASH CHIPOTLEM", 18.0, *RESTAURANT),
    ])
    client.patch(f"/api/expenses/transactions/{_by_id(db)['d1'].id}", json={
        "category_id": custom_categories["Outside Food"]})  # the old, per-transaction correction path
    db.expire_all()
    assert _cat_name(db, _by_id(db)["d2"].category_id) == "Outside Food"  # already generalized by the old path

    client.post("/api/expenses/plaid-categories", json={"choices": [
        {"kind": "expense", "plaid_key": "family:doordash", "category_id": custom_categories["Doordash Food"]}]})
    from models.category_rule import CategoryRuleModel
    rules = db.query(CategoryRuleModel).filter(
        CategoryRuleModel.user_id == test_user_id, CategoryRuleModel.pattern == "doordash"
    ).all()
    assert len(rules) == 1 and rules[0].category_id == custom_categories["Doordash Food"]


def test_uber_rides_are_not_mistaken_for_uber_eats(client, db, fake_plaid_client, test_user_id, custom_categories):
    item, _ = _item_and_account(db, test_user_id)
    _sync(db, fake_plaid_client, item, [_txn("u1", "Uber", 18.0, *RIDES)])
    data = client.get("/api/expenses/plaid-categories").json()
    assert [g["plaid_key"] for g in data["groups"]] == ["TRANSPORTATION_TAXIS_AND_RIDE_SHARES"]
