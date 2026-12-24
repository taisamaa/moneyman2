"""Category rules screen: view/edit/delete the merchant-pattern rules
core.categorize already checks (seeded defaults and learned corrections),
without needing another correction to fix a wrong one."""
import re


def _category_id(client, name, kind="expense"):
    resp = client.get("/api/expenses/categories", params={"kind": kind})
    assert resp.status_code == 200
    return next(c["id"] for c in resp.json() if c["name"] == name)


def _account(client, name):
    resp = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": 0})
    assert resp.status_code == 201
    return resp.json()


def _rules(client):
    resp = client.get("/api/expenses/category-rules")
    assert resp.status_code == 200, resp.text
    return resp.json()


def test_seeded_rules_are_listed_with_their_category(client):
    rules = _rules(client)
    assert len(rules) > 0
    doordash = next(r for r in rules if "doordash" in r["pattern"])
    assert doordash["category_name"] == "Food Delivery"
    assert doordash["kind"] == "expense"
    assert doordash["is_user_defined"] is False


def test_rules_are_grouped_by_kind_then_priority(client):
    rules = _rules(client)
    kinds = [r["kind"] for r in rules]
    assert kinds == sorted(kinds)  # every "expense" run before every "income" run
    expense = [r for r in rules if r["kind"] == "expense"]
    priorities = [r["priority"] for r in expense]
    assert priorities == sorted(priorities)


def test_correction_learned_rule_appears_and_is_marked_user_defined(client):
    account = _account(client, "Rules Card")
    txn = client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-01", "amount": 12.0,
        "description": "Some New Cafe", "kind": "expense",
    }).json()
    client.patch(f"/api/expenses/transactions/{txn['id']}", json={
        "category_id": _category_id(client, "Groceries")})
    rules = _rules(client)
    learned = next(r for r in rules if r["pattern"] == re.escape("some new cafe"))
    assert learned["is_user_defined"] is True
    assert learned["category_name"] == "Groceries"


def test_create_a_rule_by_hand(client):
    cat_id = _category_id(client, "Gas")
    resp = client.post("/api/expenses/category-rules", json={"pattern": "costco gas", "category_id": cat_id})
    assert resp.status_code == 201, resp.text
    body = resp.json()
    assert body["pattern"] == "costco gas" and body["is_user_defined"] is True and body["priority"] == 0

    account = _account(client, "Costco Card")
    txn = client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-01", "amount": 40.0,
        "description": "COSTCO GAS #123", "kind": "expense",
    }).json()
    assert txn["category_id"] == cat_id  # the new rule fired immediately


def test_create_rejects_an_invalid_pattern_and_another_ledgers_category(client, db):
    from ledger_helpers import user_in_new_ledger
    cat_id = _category_id(client, "Gas")
    assert client.post("/api/expenses/category-rules", json={"pattern": "(unterminated", "category_id": cat_id}).status_code == 400
    assert client.post("/api/expenses/category-rules", json={"pattern": "  ", "category_id": cat_id}).status_code == 400

    _other_client, _other_uid, other_lid = user_in_new_ledger("other2")
    from models.category import CategoryModel
    other_cat_id = db.query(CategoryModel).filter_by(ledger_id=other_lid, name="Gas").one().id
    assert client.post("/api/expenses/category-rules", json={"pattern": "x", "category_id": other_cat_id}).status_code == 404


def test_edit_a_rules_pattern_and_category(client):
    cat_id = _category_id(client, "Gas")
    other_cat_id = _category_id(client, "Groceries")
    rule = client.post("/api/expenses/category-rules", json={"pattern": "arco fuel", "category_id": cat_id}).json()

    resp = client.put(f"/api/expenses/category-rules/{rule['id']}", json={"pattern": "arco gas station"})
    assert resp.status_code == 200
    assert resp.json()["pattern"] == "arco gas station"

    resp = client.put(f"/api/expenses/category-rules/{rule['id']}", json={"category_id": other_cat_id})
    assert resp.status_code == 200 and resp.json()["category_name"] == "Groceries"


def test_edit_rejects_switching_to_a_category_of_the_wrong_kind(client):
    cat_id = _category_id(client, "Gas")
    income_cat_id = _category_id(client, "Paycheck", kind="income")
    rule = client.post("/api/expenses/category-rules", json={"pattern": "arco", "category_id": cat_id}).json()
    resp = client.put(f"/api/expenses/category-rules/{rule['id']}", json={"category_id": income_cat_id})
    assert resp.status_code == 400


def test_edit_rejects_an_invalid_pattern(client):
    cat_id = _category_id(client, "Gas")
    rule = client.post("/api/expenses/category-rules", json={"pattern": "arco", "category_id": cat_id}).json()
    assert client.put(f"/api/expenses/category-rules/{rule['id']}", json={"pattern": "(unterminated"}).status_code == 400


def test_create_rejects_a_catastrophic_backtracking_pattern(client):
    """A hand-typed pattern like (a+)+ is matched against every transaction
    on every sync — syntactically valid but can hang matching on some
    inputs, so it's rejected at creation/edit time, not just malformed
    syntax."""
    cat_id = _category_id(client, "Gas")
    for bad in ["(a+)+", r"(\d+)+", "(.*)*", r"(\w+\s*)+$"]:
        resp = client.post("/api/expenses/category-rules", json={"pattern": bad, "category_id": cat_id})
        assert resp.status_code == 400, f"{bad!r} should have been rejected, got {resp.status_code}"

    # Legitimate patterns with an innocuous group aren't caught by the same guard.
    for ok in ["doordash", r"uber\s*\*?\s*eats", "(walmart|target)", r"store #\d{3,5}", r"amazon(\.com)?"]:
        resp = client.post("/api/expenses/category-rules", json={"pattern": ok, "category_id": cat_id})
        assert resp.status_code == 201, f"{ok!r} should have been accepted, got {resp.status_code}: {resp.text}"

    rule = client.post("/api/expenses/category-rules", json={"pattern": "arco", "category_id": cat_id}).json()
    assert client.put(f"/api/expenses/category-rules/{rule['id']}", json={"pattern": "(a+)+"}).status_code == 400


def test_create_rejects_an_overly_long_pattern(client):
    cat_id = _category_id(client, "Gas")
    resp = client.post("/api/expenses/category-rules", json={"pattern": "a" * 201, "category_id": cat_id})
    assert resp.status_code == 400
    resp = client.post("/api/expenses/category-rules", json={"pattern": "a" * 200, "category_id": cat_id})
    assert resp.status_code == 201


def test_delete_a_seeded_rule_stops_it_from_matching_but_keeps_past_categorization(client):
    account = _account(client, "Delete Rule Card")
    txn = client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-01", "amount": 30.0,
        "description": "SHELL OIL 12345", "kind": "expense",
    }).json()
    assert txn["category_name"] == "Gas"  # the seeded gas rule caught it

    gas_rule = next(r for r in _rules(client) if "shell" in r["pattern"])
    assert client.delete(f"/api/expenses/category-rules/{gas_rule['id']}").status_code == 200
    assert not any(r["id"] == gas_rule["id"] for r in _rules(client))

    # the earlier transaction's category is untouched
    listed = client.get("/api/expenses/transactions").json()
    assert next(t for t in listed if t["id"] == txn["id"])["category_name"] == "Gas"

    # …but a NEW Shell transaction no longer matches it
    txn2 = client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-02", "amount": 15.0,
        "description": "SHELL OIL 67890", "kind": "expense",
    }).json()
    assert txn2["category_name"] is None


def test_rules_are_per_ledger(client, db):
    from ledger_helpers import user_in_new_ledger
    other_client, _other_uid, _other_lid = user_in_new_ledger("other3")

    mine = _rules(client)
    cat_id = _category_id(client, "Gas")
    mine_new = client.post("/api/expenses/category-rules", json={"pattern": "my only rule", "category_id": cat_id}).json()

    other_rules = other_client.get("/api/expenses/category-rules").json()
    assert not any(r["id"] == mine_new["id"] for r in other_rules)
    assert other_client.put(f"/api/expenses/category-rules/{mine_new['id']}", json={"pattern": "x"}).status_code == 404
    assert other_client.delete(f"/api/expenses/category-rules/{mine_new['id']}").status_code == 404


def test_nonexistent_rule_404s(client):
    assert client.put("/api/expenses/category-rules/999999", json={"pattern": "x"}).status_code == 404
    assert client.delete("/api/expenses/category-rules/999999").status_code == 404
