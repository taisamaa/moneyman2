"""v0.11.0 income sources: a named income that arrives in a manual account. A deposit recorded as a source is split by that source's rules
plus the rules that name no source; a deposit that names none is split by the no-source rules only. The 100% cap holds per income."""
import pytest

from ledger_helpers import user_in_new_ledger


def _account(client, name="Checking", balance=0.0, type_="Checking"):
    resp = client.post("/api/accounts", json={"name": name, "type": type_, "balance": balance})
    assert resp.status_code == 201, resp.text
    return resp.json()


def _income_cat(client, name="Paycheck"):
    return next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": "income"}).json() if c["name"] == name)


def _source(client, account_id, name="Sam paycheck", **extra):
    resp = client.post("/api/income-sources", json={"name": name, "account_id": account_id, **extra})
    assert resp.status_code == 201, resp.text
    return resp.json()


def _bucket(client, name, allocations, **extra):
    resp = client.post("/api/buckets", json={"name": name, "is_split_routing": False, "global_weight": 0,
                                             "allocations": allocations, **extra})
    return resp


def _balance(client, name):
    return next(b["balance"] for b in client.get("/api/buckets").json() if b["name"] == name)


def _deposit(client, account_id, amount, source_id=None):
    body = {"amount": amount}
    if source_id is not None:
        body["income_source_id"] = source_id
    return client.post(f"/api/accounts/{account_id}/deposit", json=body)


# ------------------------------------------------------------------ CRUD

def test_create_list_update_and_delete_an_income_source(client):
    acct = _account(client)
    src = _source(client, acct["id"], income_category_id=_income_cat(client), monthly_amount=4120)
    assert src["name"] == "Sam paycheck" and src["account_name"] == "Checking"
    assert src["income_category_name"] == "Paycheck" and src["monthly_amount"] == 4120 and src["rule_count"] == 0
    assert [s["id"] for s in client.get("/api/income-sources").json()] == [src["id"]]
    upd = client.put(f"/api/income-sources/{src['id']}", json={"name": "Sam's pay", "monthly_amount": 4200})
    assert upd.status_code == 200 and upd.json()["name"] == "Sam's pay" and upd.json()["monthly_amount"] == 4200
    assert client.delete(f"/api/income-sources/{src['id']}").status_code == 200
    assert client.get("/api/income-sources").json() == []


def test_names_are_unique_within_the_ledger(client):
    acct = _account(client)
    _source(client, acct["id"])
    again = client.post("/api/income-sources", json={"name": "Sam paycheck", "account_id": acct["id"]})
    assert again.status_code == 400 and "already exists" in again.json()["detail"]


def test_a_blank_name_is_rejected(client):
    acct = _account(client)
    assert client.post("/api/income-sources", json={"name": "  ", "account_id": acct["id"]}).status_code == 400


def test_income_cannot_arrive_in_a_liability_account(client):
    resp = client.post("/api/accounts", json={"name": "Visa", "type": "Credit Card", "balance": 0, "is_liability": True})
    assert resp.status_code == 201
    bad = client.post("/api/income-sources", json={"name": "x", "account_id": resp.json()["id"]})
    assert bad.status_code == 400 and "card or loan" in bad.json()["detail"]


def test_the_category_must_be_an_income_category(client):
    acct = _account(client)
    expense_cat = next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": "expense"}).json())
    resp = client.post("/api/income-sources", json={"name": "x", "account_id": acct["id"], "income_category_id": expense_cat})
    assert resp.status_code == 400 and "income categories" in resp.json()["detail"]


def test_a_source_in_use_cannot_be_deleted_until_its_rules_are_removed(client):
    acct = _account(client)
    src = _source(client, acct["id"])
    b = _bucket(client, "House", [{"account_name": "Checking", "percentage": 10, "income_source_id": src["id"]}]).json()
    gone = client.delete(f"/api/income-sources/{src['id']}")
    assert gone.status_code == 400 and "1 rule" in gone.json()["detail"]
    client.put(f"/api/buckets/{b['id']}", json={"allocations": [{"account_name": "Checking", "percentage": 10}]})
    assert client.delete(f"/api/income-sources/{src['id']}").status_code == 200


def test_a_rule_must_use_a_source_that_arrives_in_its_account(client):
    a1, a2 = _account(client, "Checking"), _account(client, "Savings")
    src = _source(client, a1["id"])
    bad = _bucket(client, "House", [{"account_name": "Savings", "percentage": 10, "income_source_id": src["id"]}])
    assert bad.status_code == 400 and "does not arrive in that account" in bad.json()["detail"]
    missing = _bucket(client, "House", [{"account_name": "Checking", "percentage": 10, "income_source_id": 999}])
    assert missing.status_code == 400


def test_the_bucket_response_names_the_income_source_of_each_rule(client):
    acct = _account(client)
    src = _source(client, acct["id"], "Priya paycheck")
    b = _bucket(client, "House", [{"account_name": "Checking", "percentage": 10, "income_source_id": src["id"]}]).json()
    assert b["allocations"][0]["income_source_id"] == src["id"] and b["allocations"][0]["income_source_name"] == "Priya paycheck"


# ------------------------------------------------------------------ routing a deposit by source

def test_two_incomes_into_one_account_feed_different_goals(client):
    acct = _account(client)
    sam, priya = _source(client, acct["id"], "Sam"), _source(client, acct["id"], "Priya")
    _bucket(client, "Emergency", [{"account_name": "Checking", "percentage": 10, "income_source_id": sam["id"]}])
    _bucket(client, "House", [{"account_name": "Checking", "percentage": 20, "income_source_id": priya["id"]}])
    assert _deposit(client, acct["id"], 1000, sam["id"]).status_code == 200
    assert (_balance(client, "Emergency"), _balance(client, "House")) == (100, 0)
    assert _deposit(client, acct["id"], 1000, priya["id"]).status_code == 200
    assert (_balance(client, "Emergency"), _balance(client, "House")) == (100, 200)


def test_a_deposit_with_no_source_only_uses_rules_with_no_source(client):
    acct = _account(client)
    sam = _source(client, acct["id"], "Sam")
    _bucket(client, "Tied", [{"account_name": "Checking", "percentage": 10, "income_source_id": sam["id"]}])
    _bucket(client, "Any", [{"account_name": "Checking", "percentage": 5}])
    _deposit(client, acct["id"], 1000)
    assert (_balance(client, "Tied"), _balance(client, "Any")) == (0, 50)


def test_a_deposit_with_a_source_also_uses_the_no_source_rules(client):
    acct = _account(client)
    sam = _source(client, acct["id"], "Sam")
    _bucket(client, "Tied", [{"account_name": "Checking", "percentage": 10, "income_source_id": sam["id"]}])
    _bucket(client, "Any", [{"account_name": "Checking", "percentage": 5}])
    _deposit(client, acct["id"], 1000, sam["id"])
    assert (_balance(client, "Tied"), _balance(client, "Any")) == (100, 50)


def test_the_account_still_receives_the_whole_deposit(client):
    acct = _account(client)
    sam = _source(client, acct["id"], "Sam")
    _bucket(client, "Tied", [{"account_name": "Checking", "percentage": 10, "income_source_id": sam["id"]}])
    _deposit(client, acct["id"], 1000, sam["id"])
    assert next(a["balance"] for a in client.get("/api/accounts").json() if a["id"] == acct["id"]) == 1000


def test_a_deposit_naming_a_source_from_another_account_is_refused(client):
    a1, a2 = _account(client, "Checking"), _account(client, "Savings")
    src = _source(client, a1["id"])
    resp = _deposit(client, a2["id"], 100, src["id"])
    assert resp.status_code == 400 and "does not arrive in that account" in resp.json()["detail"]


def test_a_deposit_naming_an_unknown_source_is_refused(client):
    acct = _account(client)
    assert _deposit(client, acct["id"], 100, 9999).status_code == 400


def test_each_recorded_deposit_history_names_its_source(client):
    acct = _account(client)
    sam = _source(client, acct["id"], "Sam paycheck")
    b = _bucket(client, "Emergency", [{"account_name": "Checking", "percentage": 10, "income_source_id": sam["id"]}]).json()
    _deposit(client, acct["id"], 1000, sam["id"])
    rows = client.get(f"/api/buckets/{b['id']}/history").json()
    assert rows[0]["kind"] == "deposit" and rows[0]["amount"] == 100 and rows[0]["note"] == "Sam paycheck"


# ------------------------------------------------------------------ the 100% cap, per income

def test_the_cap_is_per_income_so_two_incomes_can_each_use_all_of_theirs(client):
    acct = _account(client)
    sam, priya = _source(client, acct["id"], "Sam"), _source(client, acct["id"], "Priya")
    assert _bucket(client, "A", [{"account_name": "Checking", "percentage": 80, "income_source_id": sam["id"]}]).status_code == 201
    assert _bucket(client, "B", [{"account_name": "Checking", "percentage": 80, "income_source_id": priya["id"]}]).status_code == 201


def test_rules_for_one_income_cannot_exceed_100_percent(client):
    acct = _account(client)
    sam = _source(client, acct["id"], "Sam")
    assert _bucket(client, "A", [{"account_name": "Checking", "percentage": 70, "income_source_id": sam["id"]}]).status_code == 201
    over = _bucket(client, "B", [{"account_name": "Checking", "percentage": 40, "income_source_id": sam["id"]}])
    assert over.status_code == 400 and "100%" in over.json()["detail"]


def test_no_source_rules_count_against_every_income(client):
    acct = _account(client)
    sam = _source(client, acct["id"], "Sam")
    assert _bucket(client, "Any", [{"account_name": "Checking", "percentage": 60}]).status_code == 201
    over = _bucket(client, "Tied", [{"account_name": "Checking", "percentage": 50, "income_source_id": sam["id"]}])
    assert over.status_code == 400
    assert _bucket(client, "Tied", [{"account_name": "Checking", "percentage": 40, "income_source_id": sam["id"]}]).status_code == 201


def test_a_new_no_source_rule_is_checked_against_existing_source_rules(client):
    acct = _account(client)
    sam = _source(client, acct["id"], "Sam")
    _bucket(client, "Tied", [{"account_name": "Checking", "percentage": 70, "income_source_id": sam["id"]}])
    over = _bucket(client, "Any", [{"account_name": "Checking", "percentage": 40}])
    assert over.status_code == 400


def test_updating_rules_rechecks_the_cap_per_income(client):
    acct = _account(client)
    sam = _source(client, acct["id"], "Sam")
    _bucket(client, "A", [{"account_name": "Checking", "percentage": 60, "income_source_id": sam["id"]}])
    b = _bucket(client, "B", [{"account_name": "Checking", "percentage": 30, "income_source_id": sam["id"]}]).json()
    bad = client.put(f"/api/buckets/{b['id']}", json={"allocations": [{"account_name": "Checking", "percentage": 50, "income_source_id": sam["id"]}]})
    assert bad.status_code == 400
    ok = client.put(f"/api/buckets/{b['id']}", json={"allocations": [{"account_name": "Checking", "percentage": 40, "income_source_id": sam["id"]}]})
    assert ok.status_code == 200


def test_existing_rules_without_a_source_keep_their_old_cap(client):
    acct = _account(client)
    assert _bucket(client, "A", [{"account_name": "Checking", "percentage": 70}]).status_code == 201
    assert _bucket(client, "B", [{"account_name": "Checking", "percentage": 40}]).status_code == 400


# ------------------------------------------------------------------ ledger boundary

def test_another_ledger_cannot_see_or_use_my_income_sources(client):
    acct = _account(client)
    src = _source(client, acct["id"])
    other, _uid, _lid = user_in_new_ledger("income_outsider")
    assert other.get("/api/income-sources").json() == []
    assert other.put(f"/api/income-sources/{src['id']}", json={"name": "x"}).status_code == 404
    assert other.delete(f"/api/income-sources/{src['id']}").status_code == 404
