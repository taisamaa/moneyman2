"""Shared expenses and repayments (v0.12.0): flag an expense shared, match the credits that repay it, and check the math moves only
attribution (never Net saved), one credit can repay several months, and the guard rails (amounts, kinds, ledgers) hold."""
from datetime import date

from ledger_helpers import user_in_new_ledger


def _account(client, name="Chk"):
    r = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": 0})
    assert r.status_code == 201, r.text
    return r.json()["id"]


def _cat(client, name, kind="expense"):
    return next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": kind}).json() if c["name"] == name)


def _expense(client, acct, day, amount, category="Gas", desc="Phone plan"):
    r = client.post("/api/expenses/transactions", json={"account_id": acct, "date": day, "amount": amount, "description": desc,
                                                       "kind": "expense", "category_id": _cat(client, category)})
    assert r.status_code == 201, r.text
    return r.json()["id"]


def _credit(client, acct, day, amount, desc="Zelle from Sam"):
    r = client.post("/api/expenses/transactions", json={"account_id": acct, "date": day, "amount": amount, "description": desc, "kind": "income"})
    assert r.status_code == 201, r.text
    tid = r.json()["id"]
    r = client.patch(f"/api/expenses/transactions/{tid}", json={"kind": "credit"})
    assert r.status_code == 200, r.text
    return tid


def _repay(client, expense_id, credit_id, amount):
    return client.post("/api/repayments", json={"expense_id": expense_id, "credit_id": credit_id, "amount": amount})


def _bc(client, name, cats, **extra):
    body = {"name": name, "category_ids": [_cat(client, c) for c in cats], "effective_month": "2024-01", **extra}
    r = client.post("/api/expenses/budgets", json=body)
    assert r.status_code == 201, r.text
    return r.json()["id"]


def _snap(client, month, view="month"):
    r = client.get("/api/expenses/budgets/snapshot", params={"month": month, "view": view})
    assert r.status_code == 200, r.text
    return r.json()


def _row(snap, name):
    return next(r for r in snap["budget_categories"] if r["name"] == name)


def test_flag_an_expense_shared_and_say_what_others_owe(client):
    a = _account(client)
    e = _expense(client, a, "2026-03-05", 90)
    r = client.patch(f"/api/expenses/transactions/{e}", json={"is_shared": True, "others_share": 45})
    assert r.status_code == 200, r.text
    body = r.json()
    assert body["is_shared"] is True and body["others_share"] == 45
    view = client.get(f"/api/repayments/expense/{e}").json()
    assert view["status"] == "open" and view["outstanding"] == 45 and view["net_spend"] == 90


def test_only_an_expense_can_be_shared_and_the_share_is_bounded(client):
    a = _account(client)
    credit = _credit(client, a, "2026-03-05", 20)
    assert client.patch(f"/api/expenses/transactions/{credit}", json={"is_shared": True}).status_code == 400
    e = _expense(client, a, "2026-03-05", 50)
    assert client.patch(f"/api/expenses/transactions/{e}", json={"others_share": 10}).status_code == 400  # not shared yet
    client.patch(f"/api/expenses/transactions/{e}", json={"is_shared": True})
    assert client.patch(f"/api/expenses/transactions/{e}", json={"others_share": 60}).status_code == 400
    assert client.patch(f"/api/expenses/transactions/{e}", json={"others_share": -1}).status_code == 400


def test_a_credit_repays_three_months_and_each_months_net_spend_is_right(client):
    a = _account(client)
    _bc(client, "Phone", ["Gas"], monthly_limit=120, expense_type="fixed")
    e1, e2, e3 = (_expense(client, a, d, 130) for d in ("2026-01-05", "2026-02-05", "2026-03-05"))
    credit = _credit(client, a, "2026-03-20", 135)  # one payment covers 45 of each month
    for e in (e1, e2, e3):
        assert _repay(client, e, credit, 45).status_code == 201
    for month in ("2026-01", "2026-02", "2026-03"):
        assert _row(_snap(client, month), "Phone")["actual"] == 85, month


def test_two_credits_repay_one_dinner(client):
    a = _account(client)
    e = _expense(client, a, "2026-03-05", 120, "Gas", "Dinner")
    c1, c2 = _credit(client, a, "2026-03-06", 40), _credit(client, a, "2026-03-07", 35)
    assert _repay(client, e, c1, 40).status_code == 201
    r = _repay(client, e, c2, 35)
    assert r.status_code == 201
    assert r.json()["repaid"] == 75 and r.json()["net_spend"] == 45 and len(r.json()["repayments"]) == 2


def test_net_saved_is_identical_before_and_after_matching(client):
    a = _account(client)
    _bc(client, "Fuel", ["Gas"], monthly_limit=500)
    income = client.post("/api/expenses/transactions", json={"account_id": a, "date": "2026-03-01", "amount": 3000, "description": "Pay", "kind": "income"})
    assert income.status_code == 201
    e = _expense(client, a, "2026-03-05", 200)
    credit = _credit(client, a, "2026-03-09", 80)
    before = _snap(client, "2026-03")["totals"]
    assert _repay(client, e, credit, 80).status_code == 201
    after = _snap(client, "2026-03")["totals"]
    assert after["net_saved"] == before["net_saved"]
    assert after["actual"] == before["actual"] - 80 and after["credits"] == before["credits"] - 80


def test_attribution_moves_between_months_but_the_range_total_does_not(client):
    a = _account(client)
    _bc(client, "Fuel", ["Gas"], monthly_limit=500)
    e = _expense(client, a, "2026-03-05", 100)
    credit = _credit(client, a, "2026-04-02", 60)  # repaid a month later
    year_before = _snap(client, "2026-04", "year")["totals"]["net_saved"]
    assert _repay(client, e, credit, 60).status_code == 201
    assert _row(_snap(client, "2026-03"), "Fuel")["actual"] == 40       # March shows its real net spend
    assert _snap(client, "2026-04")["totals"]["credits"] == 0           # April no longer holds a stray credit
    assert _snap(client, "2026-04", "year")["totals"]["net_saved"] == year_before


def test_an_unmatched_credit_behaves_as_before(client):
    a = _account(client)
    _credit(client, a, "2026-03-09", 80)
    assert _snap(client, "2026-03")["totals"]["credits"] == 80


def test_rematching_the_same_pair_sets_the_amount_and_deleting_restores_the_numbers(client):
    a = _account(client)
    _bc(client, "Fuel", ["Gas"], monthly_limit=500)
    e, credit = _expense(client, a, "2026-03-05", 100), _credit(client, a, "2026-03-09", 80)
    assert _repay(client, e, credit, 30).status_code == 201
    r = _repay(client, e, credit, 50)
    assert r.json()["repaid"] == 50 and len(r.json()["repayments"]) == 1
    assert _row(_snap(client, "2026-03"), "Fuel")["actual"] == 50
    rid = r.json()["repayments"][0]["id"]
    assert client.delete(f"/api/repayments/{rid}").json()["repaid"] == 0
    assert _row(_snap(client, "2026-03"), "Fuel")["actual"] == 100


def test_cannot_allocate_more_than_the_credit_or_the_expense(client):
    a = _account(client)
    e1, e2 = _expense(client, a, "2026-03-05", 100), _expense(client, a, "2026-03-06", 100)
    credit = _credit(client, a, "2026-03-09", 80)
    assert _repay(client, e1, credit, 60).status_code == 201
    assert _repay(client, e2, credit, 30).status_code == 400          # only 20 of the credit is left
    assert _repay(client, e1, _credit(client, a, "2026-03-10", 500), 150).status_code == 400  # more than the expense cost
    assert _repay(client, e1, credit, 0).status_code == 400


def test_kinds_are_checked(client):
    a = _account(client)
    e, credit = _expense(client, a, "2026-03-05", 100), _credit(client, a, "2026-03-09", 80)
    assert _repay(client, credit, e, 10).status_code == 404  # swapped: the "expense" is a credit


def test_changing_a_credits_kind_removes_what_it_repaid(client):
    a = _account(client)
    _bc(client, "Fuel", ["Gas"], monthly_limit=500)
    e, credit = _expense(client, a, "2026-03-05", 100), _credit(client, a, "2026-03-09", 80)
    _repay(client, e, credit, 80)
    assert client.patch(f"/api/expenses/transactions/{credit}", json={"kind": "income"}).status_code == 200
    assert client.get(f"/api/repayments/expense/{e}").json()["repaid"] == 0
    assert _row(_snap(client, "2026-03"), "Fuel")["actual"] == 100


def test_unsharing_drops_the_matches_and_what_others_owed(client):
    a = _account(client)
    e, credit = _expense(client, a, "2026-03-05", 100), _credit(client, a, "2026-03-09", 80)
    client.patch(f"/api/expenses/transactions/{e}", json={"is_shared": True, "others_share": 50})
    _repay(client, e, credit, 50)
    r = client.patch(f"/api/expenses/transactions/{e}", json={"is_shared": False}).json()
    assert r["is_shared"] is False and r["others_share"] is None
    assert client.get(f"/api/repayments/expense/{e}").json()["repaid"] == 0


def test_deleting_either_side_removes_the_link(client):
    a = _account(client)
    e, credit = _expense(client, a, "2026-03-05", 100), _credit(client, a, "2026-03-09", 80)
    _repay(client, e, credit, 50)
    assert client.request("DELETE", "/api/expenses/transactions", json={"ids": [credit]}).status_code == 200
    assert client.get(f"/api/repayments/expense/{e}").json()["repaid"] == 0


def test_status_walks_open_partly_settled_and_written_off(client):
    a = _account(client)
    e = _expense(client, a, "2026-03-05", 100)
    client.patch(f"/api/expenses/transactions/{e}", json={"is_shared": True, "others_share": 50})
    credit = _credit(client, a, "2026-03-09", 80)
    assert client.get(f"/api/repayments/expense/{e}").json()["status"] == "open"
    _repay(client, e, credit, 20)
    assert client.get(f"/api/repayments/expense/{e}").json()["status"] == "partly"
    _repay(client, e, credit, 50)
    assert client.get(f"/api/repayments/expense/{e}").json()["status"] == "settled"
    _repay(client, e, credit, 20)
    client.patch(f"/api/expenses/transactions/{e}", json={"share_written_off": True})
    assert client.get(f"/api/repayments/expense/{e}").json()["status"] == "written_off"


def test_suggestions_propose_an_exact_match_and_a_combination(client):
    a = _account(client)
    es = [_expense(client, a, d, 130) for d in ("2026-01-05", "2026-02-05", "2026-03-05")]
    for e in es:
        client.patch(f"/api/expenses/transactions/{e}", json={"is_shared": True, "others_share": 45})
    credit = _credit(client, a, "2026-03-20", 135)
    s = client.get(f"/api/repayments/credit/{credit}/suggestions").json()
    assert s["unallocated"] == 135 and s["exact"] == []
    assert sorted(s["combos"][0]) == sorted(es)
    one = _credit(client, a, "2026-03-21", 45)
    assert len(client.get(f"/api/repayments/credit/{one}/suggestions").json()["exact"]) == 3  # any of the three would do


def test_a_credit_and_an_expense_in_different_ledgers_can_never_be_linked(client):
    a = _account(client)
    e = _expense(client, a, "2026-03-05", 100)
    outsider, _uid, _lid = user_in_new_ledger("repay_outsider")
    oa = outsider.post("/api/accounts", json={"name": "O", "type": "Checking", "balance": 0}).json()["id"]
    r = outsider.post("/api/expenses/transactions", json={"account_id": oa, "date": "2026-03-09", "amount": 80, "description": "z", "kind": "income"})
    oc = r.json()["id"]
    outsider.put(f"/api/expenses/transactions/{oc}", json={"kind": "credit"})
    assert outsider.post("/api/repayments", json={"expense_id": e, "credit_id": oc, "amount": 10}).status_code == 404
    assert client.post("/api/repayments", json={"expense_id": e, "credit_id": oc, "amount": 10}).status_code == 404


# ── every screen that totals spending agrees (found on a phone: the Dashboard said Food was over, the Money Map said it was not) ──

def _summary(client, **params):
    r = client.get("/api/expenses/summary", params=params)
    assert r.status_code == 200, r.text
    return r.json()


def test_the_expenses_summary_is_net_of_repayments_and_still_has_the_same_net(client):
    a = _account(client)
    client.post("/api/expenses/transactions", json={"account_id": a, "date": "2026-03-01", "amount": 3000, "description": "Pay", "kind": "income"})
    e = _expense(client, a, "2026-03-05", 100)
    credit = _credit(client, a, "2026-03-09", 80)
    before = _summary(client, start="2026-03-01", end="2026-03-31")
    assert before["total_expense"] == 100 and before["total_credits"] == 80
    assert _repay(client, e, credit, 60).status_code == 201
    after = _summary(client, start="2026-03-01", end="2026-03-31")
    assert after["total_expense"] == 40 and after["total_credits"] == 20
    assert after["net"] == before["net"]                       # a match inside one range never changes the net
    cat = next(c for c in after["expense_by_category"] if c["category_name"] == "Gas")
    assert cat["amount"] == 40


def test_the_summary_and_the_snapshot_and_the_money_map_report_the_same_spend(client):
    a = _account(client)
    _bc(client, "Fuel", ["Gas"], monthly_limit=500)
    e = _expense(client, a, "2026-03-05", 100)
    credit = _credit(client, a, "2026-03-09", 80)
    _repay(client, e, credit, 80)
    summary = _summary(client, start="2026-03-01", end="2026-03-31")
    snap = _snap(client, "2026-03")
    mm = client.get("/api/moneymap", params={"month": "2026-03"}).json()
    assert summary["total_expense"] == snap["totals"]["actual"] == mm["bars"]["overall"]["spent"] == 20
    assert summary["total_credits"] == snap["totals"]["credits"] == 0


def test_the_budget_progress_screen_and_the_dashboard_are_net_of_repayments_too(client):
    from datetime import date
    a = _account(client)
    _bc(client, "Fuel", ["Gas"], monthly_limit=500)
    today = date.today().isoformat()
    e = _expense(client, a, today, 100)
    credit = _credit(client, a, today, 70)
    _repay(client, e, credit, 70)
    budgets = client.get("/api/expenses/budgets").json()
    fuel = next(b for b in budgets["budget_categories"] if b["name"] == "Fuel")
    assert fuel["spent"] == 30 and budgets["total_spent"] == 30
    overview = client.get("/api/dashboard/overview").json()
    month = overview["cash_flow"]["months"][-1]
    assert month["expense"] == 30
    assert overview["cash_flow"]["last_30"]["expense"] == 30


def test_transactions_say_what_was_repaid_and_what_was_matched(client):
    a = _account(client)
    e = _expense(client, a, "2026-03-05", 100)
    credit = _credit(client, a, "2026-03-09", 80)
    _repay(client, e, credit, 60)
    rows = {t["id"]: t for t in client.get("/api/expenses/transactions", params={"account_id": [a]}).json()}
    assert rows[e]["repaid"] == 60 and rows[e]["allocated"] is None
    assert rows[credit]["allocated"] == 60 and rows[credit]["repaid"] is None


# ── matching without typing an amount ──

def test_matching_without_an_amount_takes_as_much_as_fits(client):
    a = _account(client)
    e = _expense(client, a, "2026-03-05", 130)
    client.patch(f"/api/expenses/transactions/{e}", json={"is_shared": True, "others_share": 45})
    credit = _credit(client, a, "2026-03-09", 135)
    r = client.post("/api/repayments", json={"expense_id": e, "credit_id": credit})
    assert r.status_code == 201, r.text
    assert r.json()["repaid"] == 45                       # what the expense expects back, not the whole 135


def test_matching_without_an_amount_is_limited_by_what_the_credit_has_left(client):
    a = _account(client)
    e1, e2 = _expense(client, a, "2026-03-05", 100), _expense(client, a, "2026-03-06", 100)
    credit = _credit(client, a, "2026-03-09", 130)
    assert client.post("/api/repayments", json={"expense_id": e1, "credit_id": credit, "amount": 100}).status_code == 201
    r = client.post("/api/repayments", json={"expense_id": e2, "credit_id": credit})
    assert r.status_code == 201 and r.json()["repaid"] == 30


def test_matching_without_an_amount_when_nothing_is_left_is_refused_clearly(client):
    a = _account(client)
    e1, e2 = _expense(client, a, "2026-03-05", 50), _expense(client, a, "2026-03-06", 50)
    credit = _credit(client, a, "2026-03-09", 50)
    client.post("/api/repayments", json={"expense_id": e1, "credit_id": credit})
    r = client.post("/api/repayments", json={"expense_id": e2, "credit_id": credit})
    assert r.status_code == 400 and "Nothing is left to match" in r.json()["detail"]


def test_open_credits_lists_only_payments_with_money_left_and_how_much(client):
    a = _account(client)
    e = _expense(client, a, "2026-03-05", 100)
    used = _credit(client, a, "2026-03-09", 100)
    partly = _credit(client, a, "2026-03-10", 80)
    untouched = _credit(client, a, "2026-03-11", 25)
    client.post("/api/repayments", json={"expense_id": e, "credit_id": used})
    e2 = _expense(client, a, "2026-03-06", 30)
    client.post("/api/repayments", json={"expense_id": e2, "credit_id": partly, "amount": 30})
    got = {c["id"]: c for c in client.get("/api/repayments/credits/open").json()}
    assert set(got) == {partly, untouched}
    assert got[partly]["unallocated"] == 50 and got[partly]["amount"] == 80
    assert got[untouched]["unallocated"] == 25


def test_open_credits_never_shows_another_ledgers_payments(client):
    a = _account(client)
    _credit(client, a, "2026-03-09", 40)
    outsider, _uid, _lid = user_in_new_ledger("open_credits_outsider")
    assert outsider.get("/api/repayments/credits/open").json() == []
