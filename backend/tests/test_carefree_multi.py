"""Several Carefree funds per ledger (v0.13.3), the setting that can limit them, and the single-fund routes older apps still use."""
import pytest

from ledger_helpers import user_in_new_ledger


def _acct(client, name="Multi Checking"):
    r = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": 0})
    assert r.status_code == 201, r.text
    return r.json()["id"]


def _fund(client, name, amount=300):
    r = client.post("/api/carefree/funds", json={"name": name, "monthly_amount": amount})
    assert r.status_code == 201, r.text
    return r.json()


def _spend(client, account_id, amount, **extra):
    r = client.post("/api/expenses/transactions", json={"account_id": account_id, "date": "2026-06-02", "amount": amount,
                                                        "description": "Thing", "kind": "expense", **extra})
    assert r.status_code == 201, r.text
    return r.json()


def test_a_ledger_can_have_several_funds_each_with_its_own_balance(client):
    a = _acct(client)
    fun, eat = _fund(client, "Fun", 300), _fund(client, "Eating out", 200)
    assert [f["name"] for f in client.get("/api/carefree/funds").json()] == ["Fun", "Eating out"]    # oldest first
    _spend(client, a, 40, carefree_fund_id=fun["id"])
    _spend(client, a, 15, carefree_fund_id=eat["id"])
    _spend(client, a, 5, carefree_fund_id=eat["id"])
    by_name = {f["name"]: f for f in client.get("/api/carefree/funds").json()}
    assert by_name["Fun"]["balance"] == 260 and by_name["Fun"]["tagged_count"] == 1
    assert by_name["Eating out"]["balance"] == 180 and by_name["Eating out"]["tagged_count"] == 2


def test_an_expense_is_in_one_fund_and_retagging_moves_it(client):
    a = _acct(client)
    fun, eat = _fund(client, "Fun"), _fund(client, "Eating out")
    t = _spend(client, a, 50, carefree_fund_id=fun["id"])
    assert t["carefree_fund_id"] == fun["id"] and t["carefree_fund_name"] == "Fun" and t["carefree"] is True
    moved = client.patch(f"/api/expenses/transactions/{t['id']}", json={"carefree_fund_id": eat["id"]}).json()
    assert moved["carefree_fund_id"] == eat["id"]
    funds = {f["name"]: f["spent"] for f in client.get("/api/carefree/funds").json()}
    assert funds == {"Fun": 0, "Eating out": 50}
    cleared = client.patch(f"/api/expenses/transactions/{t['id']}", json={"carefree": False}).json()
    assert cleared["carefree_fund_id"] is None and cleared["carefree"] is False


def test_each_fund_can_have_its_own_amount_change_and_can_be_deleted_alone(client):
    a = _acct(client)
    fun, eat = _fund(client, "Fun", 300), _fund(client, "Eating out", 200)
    d = client.put(f"/api/carefree/funds/{fun['id']}", json={"monthly_amount": 400}).json()
    assert d["next_amount"] == 400
    assert client.get(f"/api/carefree/funds/{eat['id']}").json()["next_amount"] is None
    t = _spend(client, a, 10, carefree_fund_id=fun["id"])
    assert client.delete(f"/api/carefree/funds/{fun['id']}").status_code == 204
    assert [f["name"] for f in client.get("/api/carefree/funds").json()] == ["Eating out"]
    row = client.get("/api/expenses/transactions", params={"account_id": [a]}).json()[0]
    assert row["id"] == t["id"] and row["carefree"] is False        # the expense stays, untagged


def test_names_are_unique_within_a_ledger_ignoring_case(client):
    _fund(client, "Fun")
    r = client.post("/api/carefree/funds", json={"name": "fun", "monthly_amount": 1})
    assert r.status_code == 409 and "already have" in r.json()["detail"]
    other = _fund(client, "Other")
    assert client.put(f"/api/carefree/funds/{other['id']}", json={"name": "FUN"}).status_code == 409
    assert client.put(f"/api/carefree/funds/{other['id']}", json={"name": "Other"}).status_code == 200   # its own name is fine


def test_the_per_user_limit_is_a_server_setting(client, monkeypatch):
    monkeypatch.setenv("CAREFREE_MAX_FUNDS_PER_USER", "1")
    _fund(client, "Only")
    r = client.post("/api/carefree/funds", json={"name": "Second", "monthly_amount": 5})
    assert r.status_code == 409 and r.json()["detail"] == "You can have 1 Carefree fund here. Delete one to make another."
    monkeypatch.setenv("CAREFREE_MAX_FUNDS_PER_USER", "2")
    assert client.post("/api/carefree/funds", json={"name": "Second", "monthly_amount": 5}).status_code == 201
    assert client.post("/api/carefree/funds", json={"name": "Third", "monthly_amount": 5}).json()["detail"].startswith("You can have 2 Carefree funds")
    monkeypatch.setenv("CAREFREE_MAX_FUNDS_PER_USER", "0")      # no limit
    assert client.post("/api/carefree/funds", json={"name": "Third", "monthly_amount": 5}).status_code == 201


def test_a_bad_limit_setting_means_no_limit(client, monkeypatch):
    monkeypatch.setenv("CAREFREE_MAX_FUNDS_PER_USER", "lots")
    _fund(client, "A")
    assert client.post("/api/carefree/funds", json={"name": "B", "monthly_amount": 5}).status_code == 201


def test_tagging_a_fund_that_is_not_in_this_ledger_is_refused(client):
    a = _acct(client)
    mine = _fund(client, "Mine")
    outsider, _uid, _lid = user_in_new_ledger("multi_outsider")
    theirs = outsider.post("/api/carefree/funds", json={"name": "Theirs", "monthly_amount": 10}).json()
    t = _spend(client, a, 5, carefree_fund_id=mine["id"])
    assert client.patch(f"/api/expenses/transactions/{t['id']}", json={"carefree_fund_id": theirs["id"]}).status_code == 404
    assert client.get(f"/api/carefree/funds/{theirs['id']}").status_code == 404
    assert client.get("/api/carefree/funds").json()[0]["name"] == "Mine"
    assert outsider.get("/api/carefree/funds").json()[0]["name"] == "Theirs"


def test_only_expenses_can_be_tagged(client):
    a = _acct(client)
    f = _fund(client, "Fun")
    inc = client.post("/api/expenses/transactions", json={"account_id": a, "date": "2026-06-02", "amount": 9, "description": "Pay", "kind": "income"}).json()
    assert client.patch(f"/api/expenses/transactions/{inc['id']}", json={"carefree_fund_id": f["id"]}).status_code == 400


# ---- what the apps released before v0.13.3 (which knew of one fund) still get ------------------------------------------------------

def test_older_apps_see_and_edit_the_oldest_fund(client):
    first, second = _fund(client, "First", 300), _fund(client, "Second", 100)
    assert client.get("/api/carefree").json()["id"] == first["id"]
    assert client.put("/api/carefree", json={"monthly_amount": 350}).json()["next_amount"] == 350
    assert client.get(f"/api/carefree/funds/{second['id']}").json()["next_amount"] is None
    assert client.get("/api/carefree/transactions").status_code == 200


def test_older_apps_true_means_the_oldest_fund_and_their_create_still_refuses_a_second(client):
    a = _acct(client)
    first = _fund(client, "First")
    _fund(client, "Second")
    t = _spend(client, a, 20, carefree=True)
    assert t["carefree_fund_id"] == first["id"]
    assert client.post("/api/carefree", json={"monthly_amount": 5}).status_code == 409


def test_older_apps_can_still_create_the_first_fund(client):
    assert client.get("/api/carefree").json() is None
    r = client.post("/api/carefree", json={"name": "Carefree spending", "monthly_amount": 300})
    assert r.status_code == 201 and client.get("/api/carefree/funds").json()[0]["id"] == r.json()["id"]


def test_deleting_through_the_old_route_deletes_the_oldest(client):
    _fund(client, "First")
    _fund(client, "Second")
    assert client.delete("/api/carefree").status_code == 204
    assert [f["name"] for f in client.get("/api/carefree/funds").json()] == ["Second"]


@pytest.mark.parametrize("path", ["/api/carefree/funds", "/api/carefree/funds/1", "/api/carefree/funds/1/transactions"])
def test_the_new_routes_need_a_signed_in_user(unauthenticated_client, path):
    assert unauthenticated_client.get(path).status_code in (401, 403)
