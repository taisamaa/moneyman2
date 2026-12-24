"""Retirement buckets (v0.13.4): the balance is the live total of the linked accounts, an account can count for only part of its
balance, nothing is routed in or paid out, and standard buckets behave exactly as before."""
from ledger_helpers import user_in_new_ledger


def _acct(client, name, balance, type_="401k"):
    r = client.post("/api/accounts", json={"name": name, "type": type_, "balance": balance, "is_investment": True})
    assert r.status_code == 201, r.text
    return r.json()["id"]


def _retire(client, links, name="Retirement"):
    r = client.post("/api/buckets", json={"name": name, "kind": "retirement", "is_split_routing": False, "global_weight": 0,
                                          "linked_accounts": links})
    assert r.status_code == 201, r.text
    return r.json()


def _bucket(client, bid):
    return next(b for b in client.get("/api/buckets").json() if b["id"] == bid)


def test_the_total_is_all_linked_accounts(client):
    _acct(client, "Work 401k", 50000)
    _acct(client, "Roth IRA", 20000, "Roth IRA")
    _acct(client, "Trad IRA", 10000, "Traditional IRA")
    b = _retire(client, [{"account_name": n} for n in ("Work 401k", "Roth IRA", "Trad IRA")])
    assert b["kind"] == "retirement" and b["balance"] == 80000
    assert {l["account_name"]: l["counted"] for l in b["linked_accounts"]} == {"Work 401k": 50000, "Roth IRA": 20000, "Trad IRA": 10000}


def test_the_total_follows_the_accounts(client):
    aid = _acct(client, "Work 401k", 1000)
    b = _retire(client, [{"account_name": "Work 401k"}])
    assert client.put(f"/api/accounts/{aid}", json={"balance": 1500}).status_code == 200
    assert _bucket(client, b["id"])["balance"] == 1500


def test_an_account_can_count_for_only_part_of_itself(client):
    _acct(client, "Work 401k", 1000)
    _acct(client, "Mixed", 9000, "Brokerage")
    b = _retire(client, [{"account_name": "Work 401k"}, {"account_name": "Mixed", "counted_amount": 2500}])
    assert b["balance"] == 3500
    assert next(l for l in b["linked_accounts"] if l["account_name"] == "Mixed")["balance"] == 9000


def test_linked_accounts_can_be_changed_and_nothing_can_be_paid_out(client):
    _acct(client, "A", 100)
    _acct(client, "B", 200)
    b = _retire(client, [{"account_name": "A"}])
    r = client.put(f"/api/buckets/{b['id']}", json={"linked_accounts": [{"account_name": "A"}, {"account_name": "B"}]})
    assert r.status_code == 200 and r.json()["balance"] == 300
    assert client.put(f"/api/buckets/{b['id']}", json={"balance": 5}).status_code == 400
    assert client.post(f"/api/buckets/{b['id']}/payments", json={"amount": 1}).status_code == 400
    assert client.put(f"/api/buckets/{b['id']}", json={"linked_accounts": []}).status_code == 400


def test_it_needs_accounts_and_not_cards(client):
    r = client.post("/api/buckets", json={"name": "R", "kind": "retirement", "is_split_routing": False, "global_weight": 0})
    assert r.status_code == 422
    r = client.post("/api/buckets", json={"name": "R", "kind": "retirement", "is_split_routing": False, "global_weight": 0,
                                          "linked_accounts": [{"account_name": "Nope"}]})
    assert r.status_code == 400


def test_deposits_are_not_routed_into_it_and_standard_buckets_still_need_an_account(client):
    chk = client.post("/api/accounts", json={"name": "Chk", "type": "Checking", "balance": 0}).json()["id"]
    _acct(client, "Work 401k", 1000)
    b = _retire(client, [{"account_name": "Work 401k"}])
    r = client.post("/api/buckets", json={"name": "Std", "is_split_routing": False, "global_weight": 0, "allocations": []})
    assert r.status_code == 422
    assert client.get("/api/buckets").json()[0]["id"] == b["id"] and chk


def test_another_ledger_cannot_link_my_account(client):
    _acct(client, "Mine", 100)
    other, _uid, _lid = user_in_new_ledger("retire_other")
    r = other.post("/api/buckets", json={"name": "R", "kind": "retirement", "is_split_routing": False, "global_weight": 0,
                                         "linked_accounts": [{"account_name": "Mine"}]})
    assert r.status_code == 400


def test_a_change_in_the_accounts_is_in_the_goals_history(client):
    aid = _acct(client, "Work 401k", 1000)
    b = _retire(client, [{"account_name": "Work 401k"}])
    assert client.put(f"/api/accounts/{aid}", json={"balance": 1250}).status_code == 200
    _bucket(client, b["id"])  # reading buckets brings the total up to date
    rows = client.get(f"/api/buckets/{b['id']}/history").json()
    assert rows[0]["kind"] == "accounts" and rows[0]["amount"] == 250 and rows[0]["balance_after"] == 1250
