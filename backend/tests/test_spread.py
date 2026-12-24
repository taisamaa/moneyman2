"""Non-monthly expenses (v0.14.0): spread a charge over the months it covers, and check the math moves only attribution:
the transaction and balance are untouched, budgets / Money Map / Expenses totals show the monthly share, a refund removes the spread
from every month (past ones too), and the guard rails hold."""
from core import clock
from ledger_helpers import user_in_new_ledger


def _account(client, name="Card"):
    r = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": 0})
    assert r.status_code == 201, r.text
    return r.json()["id"]


def _cat(client, name, kind="expense"):
    return next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": kind}).json() if c["name"] == name)


def _expense(client, acct, day, amount, category="Shopping", desc="Amazon Prime"):
    r = client.post("/api/expenses/transactions", json={"account_id": acct, "date": day, "amount": amount, "description": desc,
                                                       "kind": "expense", "category_id": _cat(client, category)})
    assert r.status_code == 201, r.text
    return r.json()["id"]


def _credit(client, acct, day, amount, desc="Amazon refund"):
    r = client.post("/api/expenses/transactions", json={"account_id": acct, "date": day, "amount": amount, "description": desc, "kind": "income"})
    tid = r.json()["id"]
    assert client.patch(f"/api/expenses/transactions/{tid}", json={"kind": "credit"}).status_code == 200
    return tid


def _spread(client, tid, start="2026-10", months=12):
    return client.put(f"/api/spreads/{tid}", json={"start_month": start, "months": months})


def _bc(client, name, cats, **extra):
    body = {"name": name, "category_ids": [_cat(client, c) for c in cats], "effective_month": "2024-01", **extra}
    r = client.post("/api/expenses/budgets", json=body)
    assert r.status_code == 201, r.text
    return r.json()["id"]


def _snap(client, month, view="month"):
    r = client.get("/api/expenses/budgets/snapshot", params={"month": month, "view": view})
    assert r.status_code == 200, r.text
    return r.json()


def _spent(snap, name):
    row = next(c for c in snap["budget_categories"] if c["name"] == name)
    return row["actual_to_date"] if snap["view"] == "year" else row["actual"]


def test_shares_add_up_exactly_and_the_last_month_takes_the_odd_cents():
    from services import spread_service
    shares = spread_service.split(139.0, 12)
    assert shares[0] == 11.58 and shares[-1] == 11.62
    assert round(sum(shares), 2) == 139.0
    assert spread_service.split(1260.0, 6) == [210.0] * 6


def test_spread_view_plan_and_progress(client, monkeypatch):
    a = _account(client)
    t = _expense(client, a, "2026-10-14", -139)
    monkeypatch.setattr(clock, "today", lambda: __import__("datetime").date(2026, 12, 3))
    v = _spread(client, t).json()
    assert (v["months"], v["monthly"], v["last_month"], v["ends"]) == (12, 11.58, 11.62, "2027-09")
    assert v["month_number"] == 3 and v["months_left"] == 9 and v["status"] == "active"
    assert v["counted_so_far"] == 34.74 and v["still_to_come"] == 104.26  # matches the mock-up: $34.74 so far, $104.26 still to come
    assert [s["state"] for s in v["schedule"]][:4] == ["past", "past", "current", "future"]


def test_the_transaction_and_balance_are_untouched(client):
    a = _account(client)
    t = _expense(client, a, "2026-10-14", -139)
    def balance():
        return next(x["balance"] for x in client.get("/api/accounts").json() if x["id"] == a)
    before = balance()
    assert _spread(client, t).status_code == 200
    rows = client.get("/api/expenses/transactions").json()
    row = next(r for r in rows if r["id"] == t)
    assert row["amount"] == -139 and row["date"] == "2026-10-14"
    assert row["spread"] == {"start_month": "2026-10", "months": 12, "monthly": 11.58}
    assert balance() == before


def test_budget_and_money_map_show_the_share_not_the_whole_charge(client):
    a = _account(client)
    _bc(client, "Shop", ["Shopping"])
    t = _expense(client, a, "2026-10-14", -139)
    assert _spent(_snap(client, "2026-10"), "Shop") == 139
    _spread(client, t, "2026-10", 12)
    assert _spent(_snap(client, "2026-10"), "Shop") == 11.58
    assert _spent(_snap(client, "2026-11"), "Shop") == 11.58
    assert _spent(_snap(client, "2027-09"), "Shop") == 11.62
    assert _spent(_snap(client, "2027-10"), "Shop") == 0
    # the budget year view adds the months up to the whole charge
    y = _snap(client, "2027-09", view="year")  # budget year Jan-Dec 2027: Jan..Sep 2027 = nine shares, the last one the odd-cents month
    assert _spent(y, "Shop") == round(11.58 * 8 + 11.62, 2)


def test_a_spread_can_start_after_the_day_it_was_paid(client):
    a = _account(client)
    _bc(client, "Shop", ["Shopping"])
    t = _expense(client, a, "2026-10-14", -120)
    _spread(client, t, "2026-12", 6)
    assert _spent(_snap(client, "2026-10"), "Shop") == 0
    assert _spent(_snap(client, "2026-12"), "Shop") == 20


def test_expense_summary_follows_the_months(client):
    a = _account(client)
    t = _expense(client, a, "2026-10-14", -139)
    _spread(client, t, "2026-10", 12)
    oct_ = client.get("/api/expenses/summary", params={"start": "2026-10-01", "end": "2026-10-31"}).json()
    dec = client.get("/api/expenses/summary", params={"start": "2026-12-01", "end": "2026-12-31"}).json()
    assert oct_["total_expense"] == 11.58 and dec["total_expense"] == 11.58
    assert [c["amount"] for c in dec["expense_by_category"]] == [11.58]
    whole = client.get("/api/expenses/summary").json()
    assert whole["total_expense"] == 139.0  # no range: every month counts


def test_a_refund_removes_the_spread_from_every_month_including_past_ones(client):
    a = _account(client)
    _bc(client, "Shop", ["Shopping"])
    t = _expense(client, a, "2026-10-14", -139)
    _spread(client, t, "2026-10", 12)
    credit = _credit(client, a, "2026-12-02", 139)
    sug = client.get(f"/api/spreads/refund-suggestions/{credit}").json()
    assert [s["expense_id"] for s in sug["suggestions"]] == [t] and sug["suggestions"][0]["exact"] is True
    v = client.post(f"/api/spreads/{t}/refund", json={"credit_id": credit}).json()
    assert v["refunded"] == 139 and v["net"] == 0 and v["monthly"] == 0
    for m in ("2026-10", "2026-11", "2027-03"):
        assert _spent(_snap(client, m), "Shop") == 0
    # not flagged as a shared expense by the matching
    row = next(r for r in client.get("/api/expenses/transactions").json() if r["id"] == t)
    assert row["is_shared"] is False
    # a charge refunded in full is history, not an active plan, in Recurring & spread
    assert v["status"] == "refunded"
    overview = client.get("/api/spreads/overview").json()
    assert t not in [x["transaction_id"] for x in overview["spread"]]
    assert [x["transaction_id"] for x in overview["finished"]] == [t]


def test_a_partial_refund_shrinks_the_spread_by_that_part(client):
    a = _account(client)
    _bc(client, "Shop", ["Shopping"])
    t = _expense(client, a, "2026-10-14", -120)
    _spread(client, t, "2026-10", 12)  # $10 a month
    credit = _credit(client, a, "2026-11-02", 60)
    v = client.post(f"/api/spreads/{t}/refund", json={"credit_id": credit}).json()
    assert v["net"] == 60 and v["monthly"] == 5
    assert _spent(_snap(client, "2026-10"), "Shop") == 5


def test_stop_spreading_puts_the_whole_charge_back_in_its_month(client):
    a = _account(client)
    _bc(client, "Shop", ["Shopping"])
    t = _expense(client, a, "2026-10-14", -139)
    _spread(client, t)
    assert client.delete(f"/api/spreads/{t}").status_code == 200
    assert _spent(_snap(client, "2026-10"), "Shop") == 139
    assert client.get(f"/api/spreads/{t}").status_code == 404
    assert client.delete(f"/api/spreads/{t}").status_code == 404


def test_changing_a_spread_replaces_it(client):
    a = _account(client)
    t = _expense(client, a, "2026-10-14", -120)
    _spread(client, t, "2026-10", 12)
    v = _spread(client, t, "2026-11", 6).json()
    assert (v["start_month"], v["months"], v["monthly"]) == ("2026-11", 6, 20)


def test_guard_rails(client):
    a = _account(client)
    t = _expense(client, a, "2026-10-14", -139)
    assert _spread(client, t, months=1).status_code == 400
    assert _spread(client, t, months=61).status_code == 400
    assert _spread(client, t, start="soon").status_code == 400
    inc = client.post("/api/expenses/transactions", json={"account_id": a, "date": "2026-10-01", "amount": 50, "description": "Pay", "kind": "income"}).json()["id"]
    assert _spread(client, inc).status_code == 404  # only an expense can be spread
    assert _spread(client, 999999).status_code == 404


def test_a_charge_that_stops_being_an_expense_stops_being_spread(client):
    a = _account(client)
    t = _expense(client, a, "2026-10-14", -139)
    _spread(client, t)
    assert client.patch(f"/api/expenses/transactions/{t}", json={"kind": "credit"}).status_code == 200
    assert client.get(f"/api/spreads/{t}").status_code == 404


def test_another_ledger_cannot_spread_my_charge(client):
    a = _account(client)
    t = _expense(client, a, "2026-10-14", -139)
    other, _uid, _lid = user_in_new_ledger("spread_outsider")
    assert other.put(f"/api/spreads/{t}", json={"start_month": "2026-10", "months": 12}).status_code in (403, 404)


def test_next_up_lists_only_charges_that_come_back(client, monkeypatch):
    """A laptop bought once is not 'renewing'; insurance paid twice is."""
    monkeypatch.setattr(clock, "today", lambda: __import__("datetime").date(2026, 12, 3))
    a = _account(client)
    laptop = _expense(client, a, "2026-10-14", -1899, desc="APPLE STORE MACBOOK")
    _spread(client, laptop, "2026-10", 12)
    _expense(client, a, "2025-03-20", -600, desc="GEICO AUTO INSURANCE")
    geico = _expense(client, a, "2026-03-20", -600, desc="GEICO AUTO INSURANCE")
    _spread(client, geico, "2026-03", 12)  # runs to Feb 2027, so it comes back in March
    names = [n["description"] for n in client.get("/api/spreads/overview").json()["next_up"]]
    assert "APPLE STORE MACBOOK" not in names
    assert "GEICO AUTO INSURANCE" in names
