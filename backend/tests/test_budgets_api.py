"""Budget categories: a user-defined spending bucket (e.g. "Food") rolling up
one or more of the user's real expense categories (Groceries, Eating Out,
Food Delivery, ...), with live progress against this calendar month's actual
spend. Replaces the earlier v1 (a limit set directly on one expense
category) — see decisions.md."""
from datetime import date


def _account(client, name="Budget Card"):
    resp = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": 0})
    assert resp.status_code == 201
    return resp.json()


def _category_id(client, name, kind="expense"):
    return next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": kind}).json() if c["name"] == name)


def _spend(client, account_id, category_name, amount, day=None):
    day = day or date.today().replace(day=min(date.today().day, 28)).isoformat()
    resp = client.post("/api/expenses/transactions", json={
        "account_id": account_id, "date": day, "amount": amount, "description": "Test spend",
        "kind": "expense", "category_id": _category_id(client, category_name),
    })
    assert resp.status_code == 201, resp.text
    return resp.json()


def _budgets(client, **params):
    resp = client.get("/api/expenses/budgets", params=params)
    assert resp.status_code == 200, resp.text
    return resp.json()


def _create(client, name, category_names=None, monthly_limit=None, **extra):
    body = {"name": name, "category_ids": [_category_id(client, n) for n in (category_names or [])]}
    if monthly_limit is not None:
        body["monthly_limit"] = monthly_limit
    body.update(extra)
    resp = client.post("/api/expenses/budgets", json=body)
    assert resp.status_code == 201, resp.text
    return resp.json()


def _row(data, name):
    return next(r for r in data["budget_categories"] if r["name"] == name)


def test_no_budget_categories_yet_everything_is_unassigned(client):
    data = _budgets(client)
    assert data["budget_categories"] == []
    names = {r["name"] for r in data["unassigned_categories"]}
    assert "Gas" in names and "Groceries" in names


def test_create_a_budget_category_grouping_multiple_expense_categories(client):
    account = _account(client)
    _spend(client, account["id"], "Groceries", 60.0)
    _spend(client, account["id"], "Eating Out", 25.0)
    _spend(client, account["id"], "Gas", 40.0)  # not in this budget category

    _create(client, "Food", ["Groceries", "Eating Out"], monthly_limit=300.0)
    data = _budgets(client)
    food = _row(data, "Food")
    assert food["monthly_limit"] == 300.0
    assert food["spent"] == 85.0
    assert {m["name"] for m in food["member_categories"]} == {"Groceries", "Eating Out"}
    assert next(m for m in food["member_categories"] if m["name"] == "Groceries")["spent"] == 60.0
    assert food["remaining"] == 215.0
    assert food["status"] == "ok"

    # Gas wasn't assigned to any budget category — still listed separately.
    gas = next(r for r in data["unassigned_categories"] if r["name"] == "Gas")
    assert gas["spent"] == 40.0
    assert not any(r["name"] == "Groceries" for r in data["unassigned_categories"])


def test_status_thresholds_ok_warning_over(client):
    account = _account(client)
    _create(client, "Food", ["Groceries"], monthly_limit=100.0)
    assert _row(_budgets(client), "Food")["status"] == "ok"  # a limit is set, 0 spent is comfortably "ok"

    _spend(client, account["id"], "Groceries", 50.0)
    assert _row(_budgets(client), "Food")["status"] == "ok"

    _spend(client, account["id"], "Groceries", 40.0)  # 90/100
    assert _row(_budgets(client), "Food")["status"] == "warning"

    _spend(client, account["id"], "Groceries", 20.0)  # 110/100
    assert _row(_budgets(client), "Food")["status"] == "over"


def test_a_budget_category_can_exist_with_no_limit_yet(client):
    _create(client, "Food", ["Groceries"])
    food = _row(_budgets(client), "Food")
    assert food["monthly_limit"] is None and food["status"] is None and food["remaining"] is None


def test_duplicate_name_rejected(client):
    _create(client, "Food", ["Groceries"])
    resp = client.post("/api/expenses/budgets", json={"name": "Food", "category_ids": []})
    assert resp.status_code == 400


def test_create_rejects_a_category_already_claimed_by_another_budget_category(client):
    _create(client, "Food", ["Groceries"])
    resp = client.post("/api/expenses/budgets", json={
        "name": "Household", "category_ids": [_category_id(client, "Groceries")],
    })
    assert resp.status_code == 400
    assert "Food" in resp.json()["detail"]


def test_create_rejects_unknown_or_income_or_ignored_category_ids(client):
    assert client.post("/api/expenses/budgets", json={"name": "Bad", "category_ids": [999999]}).status_code == 404
    income_id = _category_id(client, "Paycheck", kind="income")
    assert client.post("/api/expenses/budgets", json={"name": "Bad", "category_ids": [income_id]}).status_code == 404
    ignored_id = _category_id(client, "Ignored")
    assert client.post("/api/expenses/budgets", json={"name": "Bad", "category_ids": [ignored_id]}).status_code == 404


def test_edit_rename_limit_and_membership(client):
    bc = _create(client, "Food", ["Groceries"], monthly_limit=100.0)
    resp = client.put(f"/api/expenses/budgets/{bc['id']}", json={
        "name": "Food & Dining", "monthly_limit": 250.0, "category_ids": [
            _category_id(client, "Groceries"), _category_id(client, "Eating Out"),
        ],
    })
    assert resp.status_code == 200
    data = _budgets(client)
    food = _row(data, "Food & Dining")
    assert food["monthly_limit"] == 250.0
    assert {m["name"] for m in food["member_categories"]} == {"Groceries", "Eating Out"}


def test_edit_can_clear_the_limit_back_to_no_limit(client):
    """monthly_limit: Optional[float] = None alone can't distinguish "leave
    unchanged" from "unset" — clear_limit is the explicit signal."""
    bc = _create(client, "Food", ["Groceries"], monthly_limit=100.0)
    resp = client.put(f"/api/expenses/budgets/{bc['id']}", json={"clear_limit": True})
    assert resp.status_code == 200, resp.text
    assert _row(_budgets(client), "Food")["monthly_limit"] is None


def test_create_and_edit_set_icon_and_color(client):
    bc = _create(client, "Food", ["Groceries"], icon="restaurant", color="#F59E0B")
    row = _row(_budgets(client), "Food")
    assert row["icon"] == "restaurant"
    assert row["color"] == "#F59E0B"

    resp = client.put(f"/api/expenses/budgets/{bc['id']}", json={"icon": "shopping_cart", "color": "#10B981"})
    assert resp.status_code == 200, resp.text
    row = _row(_budgets(client), "Food")
    assert row["icon"] == "shopping_cart"
    assert row["color"] == "#10B981"


def test_edit_can_release_a_category_back_to_unassigned(client):
    bc = _create(client, "Food", ["Groceries", "Eating Out"])
    client.put(f"/api/expenses/budgets/{bc['id']}", json={"category_ids": [_category_id(client, "Groceries")]})
    data = _budgets(client)
    assert {m["name"] for m in _row(data, "Food")["member_categories"]} == {"Groceries"}
    assert any(r["name"] == "Eating Out" for r in data["unassigned_categories"])


def test_edit_rejects_moving_in_a_category_claimed_by_a_different_budget_category(client):
    _create(client, "Food", ["Groceries"])
    other = _create(client, "Transport", ["Gas"])
    resp = client.put(f"/api/expenses/budgets/{other['id']}", json={
        "category_ids": [_category_id(client, "Gas"), _category_id(client, "Groceries")],
    })
    assert resp.status_code == 400


def test_edit_rejects_duplicate_name_and_nonexistent_id(client):
    _create(client, "Food", ["Groceries"])
    other = _create(client, "Transport", ["Gas"])
    assert client.put(f"/api/expenses/budgets/{other['id']}", json={"name": "Food"}).status_code == 400
    assert client.put("/api/expenses/budgets/999999", json={"name": "X"}).status_code == 404


def test_delete_a_budget_category_releases_its_members_back_to_unassigned(client):
    account = _account(client)
    _spend(client, account["id"], "Groceries", 30.0)
    bc = _create(client, "Food", ["Groceries"], monthly_limit=100.0)
    assert client.delete(f"/api/expenses/budgets/{bc['id']}").status_code == 200
    data = _budgets(client)
    assert data["budget_categories"] == []
    groceries = next(r for r in data["unassigned_categories"] if r["name"] == "Groceries")
    assert groceries["spent"] == 30.0
    assert client.delete("/api/expenses/budgets/999999").status_code == 404


def test_totals_sum_across_budget_categories_and_unassigned_and_uncategorized(client):
    account = _account(client)
    _create(client, "Food", ["Groceries"], monthly_limit=100.0)
    _create(client, "Transport", ["Gas"], monthly_limit=50.0)
    _spend(client, account["id"], "Groceries", 40.0)
    _spend(client, account["id"], "Gas", 20.0)
    _spend(client, account["id"], "Shopping", 15.0)  # unassigned category

    day = date.today().replace(day=min(date.today().day, 28)).isoformat()
    resp = client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": day, "amount": -10.0, "description": "Mystery charge", "kind": "expense",
    })  # uncategorized, no category_id at all
    assert resp.status_code == 201, resp.text

    data = _budgets(client)
    assert data["total_budgeted"] == 150.0
    assert data["total_spent"] == 85.0  # 40 + 20 + 15 + 10 — everything, not just the budgeted 60
    assert data["month"] == date.today().strftime("%B")


def test_ignored_category_spend_stays_excluded_from_the_total(client):
    account = _account(client)
    _spend(client, account["id"], "Groceries", 40.0)
    _spend(client, account["id"], "Ignored", 500.0)
    assert _budgets(client)["total_spent"] == 40.0


def test_account_id_narrows_the_spend_scope(client):
    a = _account(client, "Card A")
    b = _account(client, "Card B")
    _create(client, "Food", ["Groceries"], monthly_limit=100.0)
    _spend(client, a["id"], "Groceries", 20.0)
    _spend(client, b["id"], "Groceries", 30.0)

    assert _row(_budgets(client), "Food")["spent"] == 50.0
    assert _row(_budgets(client, account_id=[a["id"]]), "Food")["spent"] == 20.0


def test_budget_categories_are_per_ledger(client):
    from ledger_helpers import user_in_new_ledger

    _create(client, "Food", ["Groceries"], monthly_limit=100.0)
    other_client, _uid, _lid = user_in_new_ledger("budgetother")
    assert other_client.get("/api/expenses/budgets").json()["budget_categories"] == []


def test_members_of_one_ledger_share_categories_budgets_and_spend(client):
    """Categories belong to the LEDGER: another member posts under the very same Groceries
    category, and it counts in the same budget category — nothing is 'the other person's own'."""
    from ledger_helpers import make_user

    other_client, _uid = make_user("budgetshared")  # joins the default ledger, like any new user
    account = _account(client, "Joint Checking")
    _create(client, "Food", ["Groceries"], monthly_limit=100.0)
    _spend(client, account["id"], "Groceries", 40.0)

    groceries_id = _category_id(other_client, "Groceries")
    assert groceries_id == _category_id(client, "Groceries")  # ONE category row, visible to both
    day = date.today().replace(day=min(date.today().day, 28)).isoformat()
    resp = other_client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": day, "amount": -60.0, "description": "Other member",
        "kind": "expense", "category_id": groceries_id,
    })
    assert resp.status_code == 201, resp.text

    for c in (client, other_client):
        data = _budgets(c)
        assert data["total_spent"] == 100.0
        assert _row(data, "Food")["spent"] == 100.0
