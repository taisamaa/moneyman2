"""The Carefree fund (v0.13.1): a monthly top-up, minus every expense tagged to it, from creation until deleted."""
from datetime import date

import pytest

from services import carefree_service as cf
from models.carefree import CarefreeFundModel, CarefreeRateModel


def _acct(client, name="Carefree Checking"):
    r = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": 0})
    assert r.status_code == 201, r.text
    return r.json()["id"]


def _spend(client, account_id, amount, desc="Coffee", carefree=False, day="2026-06-02"):
    r = client.post("/api/expenses/transactions", json={"account_id": account_id, "date": day, "amount": amount,
                                                        "description": desc, "kind": "expense", "carefree": carefree})
    assert r.status_code == 201, r.text
    return r.json()


def _fund(client, amount=300, start="this_month", name="Carefree spending"):
    r = client.post("/api/carefree", json={"name": name, "monthly_amount": amount, "start": start})
    assert r.status_code == 201, r.text
    return r.json()


def _mem(started, *rates):
    f = CarefreeFundModel(id=1, ledger_id=1, user_id=1, name="x", started_on=started)
    f.rates = [CarefreeRateModel(effective_from=d, amount=a) for d, a in rates]
    return f


# ---- the money rule (pure) ----------------------------------------------------------------------------------------------------

def test_first_month_counts_and_each_month_adds_one_top_up():
    f = _mem(date(2026, 3, 1), (date(2026, 3, 1), 300))
    assert cf.topped_up(f, date(2026, 3, 1)) == 300
    assert cf.topped_up(f, date(2026, 3, 31)) == 300
    assert cf.topped_up(f, date(2026, 6, 14)) == 1200  # Mar, Apr, May, Jun


def test_a_change_made_on_june_14_starts_in_july():
    f = _mem(date(2026, 3, 1), (date(2026, 3, 1), 300), (date(2026, 7, 1), 400))
    assert cf.topped_up(f, date(2026, 6, 14)) == 1200       # June is still $300
    assert cf.topped_up(f, date(2026, 6, 30)) == 1200
    assert cf.topped_up(f, date(2026, 7, 1)) == 1600        # July adds $400
    assert cf.topped_up(f, date(2026, 8, 5)) == 2000


def test_a_fund_that_starts_next_month_has_nothing_yet():
    f = _mem(date(2026, 7, 1), (date(2026, 7, 1), 300))
    assert cf.topped_up(f, date(2026, 6, 14)) == 0
    assert cf.topped_up(f, date(2026, 7, 1)) == 300


def test_it_runs_across_a_year_end():
    f = _mem(date(2026, 11, 1), (date(2026, 11, 1), 100))
    assert cf.topped_up(f, date(2027, 2, 1)) == 400


# ---- the API --------------------------------------------------------------------------------------------------------------------

def test_there_is_no_fund_until_one_is_made(client):
    assert client.get("/api/carefree").json() is None


def test_creating_a_fund_starts_this_month_and_there_is_one_per_ledger(client):
    d = _fund(client, 300)
    assert d["monthly_amount"] == 300 and d["balance"] == 300 and d["topped_up"] == 300 and d["spent"] == 0
    assert d["started_on"] == date.today().replace(day=1).isoformat()
    assert client.post("/api/carefree", json={"monthly_amount": 5}).status_code == 409


def test_a_fund_can_start_next_month(client):
    d = _fund(client, 300, start="next_month")
    assert d["balance"] == 0 and d["started_on"] > date.today().isoformat()


@pytest.mark.parametrize("bad", [-1, 2_000_000])
def test_a_bad_amount_is_refused(client, bad):
    assert client.post("/api/carefree", json={"monthly_amount": bad}).status_code == 400


def test_a_tagged_expense_comes_out_of_the_fund_and_an_untagged_one_does_not(client):
    a = _acct(client)
    _fund(client, 300)
    t = _spend(client, a, 14.5, carefree=True)
    _spend(client, a, 99, desc="Rent-ish")
    d = client.get("/api/carefree").json()
    assert d["spent"] == 14.5 and d["balance"] == 285.5 and d["tagged_count"] == 1
    assert t["carefree"] is True


def test_tagging_and_untagging_an_existing_expense(client):
    a = _acct(client)
    _fund(client, 300)
    t = _spend(client, a, 40)
    assert client.patch(f"/api/expenses/transactions/{t['id']}", json={"carefree": True}).json()["carefree"] is True
    assert client.get("/api/carefree").json()["balance"] == 260
    assert client.patch(f"/api/expenses/transactions/{t['id']}", json={"carefree": False}).json()["carefree"] is False
    assert client.get("/api/carefree").json()["balance"] == 300


def test_editing_the_amount_or_deleting_a_tagged_expense_keeps_the_balance_right(client):
    a = _acct(client)
    _fund(client, 300)
    t = _spend(client, a, 40, carefree=True)
    assert client.get("/api/carefree").json()["balance"] == 260
    assert client.request("DELETE", "/api/expenses/transactions", json={"ids": [t["id"]]}).status_code == 200
    assert client.get("/api/carefree").json()["balance"] == 300


def test_going_below_zero_is_reported_and_recovers(client):
    a = _acct(client)
    _fund(client, 300)
    t = _spend(client, a, 338.2, carefree=True)
    d = client.get("/api/carefree").json()
    assert d["balance"] == -38.2 and d["negative"] is True
    client.patch(f"/api/expenses/transactions/{t['id']}", json={"carefree": False})
    assert client.get("/api/carefree").json()["negative"] is False


def test_tagging_needs_a_fund_and_an_expense(client):
    a = _acct(client)
    t = _spend(client, a, 5)
    r = client.patch(f"/api/expenses/transactions/{t['id']}", json={"carefree": True})
    assert r.status_code == 400 and "Create a Carefree fund" in r.json()["detail"]
    _fund(client, 300)
    inc = client.post("/api/expenses/transactions", json={"account_id": a, "date": "2026-06-02", "amount": 10, "description": "Pay", "kind": "income"}).json()
    assert client.patch(f"/api/expenses/transactions/{inc['id']}", json={"carefree": True}).status_code == 400


def test_a_new_amount_starts_next_month_not_now(client):
    _fund(client, 300)
    d = client.put("/api/carefree", json={"monthly_amount": 400}).json()
    assert d["monthly_amount"] == 300 and d["next_amount"] == 400 and d["topped_up"] == 300
    nxt = d["next_topup_on"]
    assert nxt > date.today().isoformat() and nxt.endswith("-01")
    assert [(s["amount"], s["pending"]) for s in d["schedule"]] == [(300, False), (400, True)]


def test_changing_it_twice_replaces_the_waiting_change_and_changing_back_drops_it(client):
    _fund(client, 300)
    client.put("/api/carefree", json={"monthly_amount": 400})
    d = client.put("/api/carefree", json={"monthly_amount": 500}).json()
    assert d["next_amount"] == 500 and len(d["schedule"]) == 2
    d = client.put("/api/carefree", json={"monthly_amount": 300}).json()
    assert d["next_amount"] is None and len(d["schedule"]) == 1


def test_changing_the_amount_before_the_fund_starts_changes_its_first_month(client):
    _fund(client, 300, start="next_month")
    d = client.put("/api/carefree", json={"monthly_amount": 450}).json()
    assert len(d["schedule"]) == 1 and d["schedule"][0]["amount"] == 450


def test_rename(client):
    _fund(client, 300)
    assert client.put("/api/carefree", json={"name": "Fun money"}).json()["name"] == "Fun money"
    assert client.put("/api/carefree", json={"name": "  "}).status_code == 400


def test_deleting_the_fund_clears_the_tag_but_keeps_the_transactions(client):
    a = _acct(client)
    _fund(client, 300)
    t = _spend(client, a, 20, carefree=True)
    assert client.delete("/api/carefree").status_code == 204
    assert client.get("/api/carefree").json() is None
    rows = client.get("/api/expenses/transactions", params={"account_id": [a]}).json()
    assert [r["id"] for r in rows] == [t["id"]] and rows[0]["carefree"] is False
    assert client.delete("/api/carefree").status_code == 404


def test_the_tagged_list(client):
    a = _acct(client)
    _fund(client, 300)
    _spend(client, a, 20, carefree=True, desc="One")
    _spend(client, a, 30, carefree=False, desc="Two")
    assert [t["description"] for t in client.get("/api/carefree/transactions").json()] == ["One"]


def test_the_fund_never_touches_an_account_balance(client):
    a = _acct(client)
    _fund(client, 300)
    before = client.get(f"/api/accounts/{a}").json()["balance"] if client.get(f"/api/accounts/{a}").status_code == 200 else None
    _spend(client, a, 20, carefree=True)
    after = client.get(f"/api/accounts/{a}").json()["balance"] if client.get(f"/api/accounts/{a}").status_code == 200 else None
    assert before == after


def test_service_dates_are_injectable(db, test_scope):
    d = cf.create(db, test_scope, "F", 300, "this_month", today=date(2026, 3, 10))
    assert d["started_on"] == "2026-03-01"
    d = cf.update(db, test_scope, None, 400, today=date(2026, 6, 14))
    assert d["schedule"][-1]["from"] == "2026-07-01" and d["schedule"][-1]["amount"] == 400
    assert cf.detail(db, cf.get_fund(db, test_scope), date(2026, 6, 30))["topped_up"] == 1200
    assert cf.detail(db, cf.get_fund(db, test_scope), date(2026, 7, 1))["topped_up"] == 1600


def test_another_ledger_has_its_own_fund_and_cannot_touch_this_ones(client):
    from ledger_helpers import user_in_new_ledger
    a = _acct(client)
    _fund(client, 300)
    t = _spend(client, a, 20, carefree=True)
    outsider, _uid, _lid = user_in_new_ledger("carefree_outsider")
    assert outsider.get("/api/carefree").json() is None
    assert outsider.get("/api/carefree/transactions").status_code == 404
    assert outsider.patch(f"/api/expenses/transactions/{t['id']}", json={"carefree": True}).status_code == 404
    assert outsider.post("/api/carefree", json={"monthly_amount": 10}).status_code == 201  # its own, separate fund
    assert client.get("/api/carefree").json()["spent"] == 20
