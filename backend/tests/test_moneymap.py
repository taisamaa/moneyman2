"""The Money Map (v0.12.0): the donut's layers always add up to money in, the paycheck breakdown adds taxes and pre-tax savings that
never arrived, fixed/flexible/unbudgeted/fronted/saved land in the right layer, over-a-category-but-within-overall is `covered`, the
three periods and the year picker behave, and a ledger only ever sees its own numbers."""
from datetime import date, datetime

import pytest
from ledger_helpers import user_in_new_ledger

from core.database import SessionLocal
from models.bucket_history import BucketHistoryModel


def _account(client, name="Chk"):
    r = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": 0})
    assert r.status_code == 201, r.text
    return r.json()["id"]


def _cat(client, name, kind="expense"):
    return next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": kind}).json() if c["name"] == name)


def _txn(client, acct, day, amount, kind="expense", category=None, desc="t"):
    body = {"account_id": acct, "date": day, "amount": amount, "description": desc, "kind": kind}
    if category:
        body["category_id"] = _cat(client, category, kind)
    r = client.post("/api/expenses/transactions", json=body)
    assert r.status_code == 201, r.text
    return r.json()["id"]


def _retype(client, tid, kind):
    assert client.patch(f"/api/expenses/transactions/{tid}", json={"kind": kind}).status_code == 200


def _bc(client, name, cats, limit, expense_type=None):
    body = {"name": name, "category_ids": [_cat(client, c) for c in cats], "monthly_limit": limit, "effective_month": "2024-01"}
    if expense_type:
        body["expense_type"] = expense_type
    r = client.post("/api/expenses/budgets", json=body)
    assert r.status_code == 201, r.text
    return r.json()["id"]


def _mm(client, **params):
    r = client.get("/api/moneymap", params=params)
    assert r.status_code == 200, r.text
    return r.json()


def _layer(mm, lid):
    """A slice's amount by id; 0 when it has no slice (a slice exists only for spending)."""
    return next((l["amount"] for l in mm["layers"] if l["id"] == lid), 0.0)


def _named(mm, name):
    """The donut layer for a budget category (or Trips), by its name."""
    return next(l for l in mm["layers"] if l["name"] == name)["amount"]


def _cats(mm, group):
    return {c["name"]: c for c in next(g for g in mm["bars"]["groups"] if g["id"] == group)["categories"]}


@pytest.fixture
def march(client):
    """March 2026 (a complete month): pay 5000, rent 1650 (fixed, budget 1650), groceries 440 (variable, budget 600), a doctor visit
    in no budget (140), and a dining line pushing Dining out over its own budget."""
    a = _account(client)
    _bc(client, "Housing", ["Bills & Utilities"], 1650, "fixed")
    _bc(client, "Food", ["Groceries"], 600, "variable")
    _bc(client, "Eating out", ["Eating Out"], 100, "variable")
    _txn(client, a, "2026-03-01", 5000, "income", desc="Pay")
    _txn(client, a, "2026-03-02", 1650, category="Bills & Utilities")
    _txn(client, a, "2026-03-10", 440, category="Groceries")
    _txn(client, a, "2026-03-12", 140, category="Health")
    _txn(client, a, "2026-03-15", 130, category="Eating Out")
    return a


def test_slices_add_up_to_what_was_spent_and_match_the_bars(client, march):
    mm = _mm(client, month="2026-03")
    assert mm["money_in"]["total"] == 5000
    assert mm["spent"] == 1650 + 440 + 130 + 140
    assert round(sum(l["amount"] for l in mm["layers"]), 2) == 5000      # spending plus Left over: what came in
    assert _named(mm, "Housing") == 1650
    assert _named(mm, "Food") == 440
    assert _named(mm, "Eating out") == 130
    assert _layer(mm, "unb") == 140
    assert _layer(mm, "left") == 5000 - 2360 == mm["strip"]["net_saved"]   # money in minus spent, the same as Net saved
    assert mm["over_by"] == 0


def test_the_donut_shows_the_budget_categories_fixed_first_then_biggest_first(client, march):
    layers = _mm(client, month="2026-03")["layers"]
    ids = [l["id"] for l in layers]
    budgets = {c["name"]: c["id"] for g in _mm(client, month="2026-03")["bars"]["groups"] for c in g["categories"]}
    assert ids == [f"cat:{budgets['Housing']}", f"cat:{budgets['Food']}", f"cat:{budgets['Eating out']}",
                   "unb", "left"]
    housing, food = layers[0], layers[1]
    assert housing["group"] == "fixed" and housing["hint"] == "Fixed bill · budget $1,650.00"
    assert food["group"] == "flex" and food["hint"] == "Flexible · budget $600.00"


def test_the_fixed_and_flexible_totals_are_gone_from_the_donut(client, march):
    ids = {l["id"] for l in _mm(client, month="2026-03")["layers"]}
    assert "fixed" not in ids and "flex" not in ids


def test_a_budget_category_with_no_spending_has_a_row_but_no_slice(client):
    a = _account(client)
    _bc(client, "Housing", ["Bills & Utilities"], 1650, "fixed")
    _bc(client, "Food", ["Groceries"], 600, "variable")
    _txn(client, a, "2026-03-01", 1000, "income")
    _txn(client, a, "2026-03-05", 100, category="Groceries")
    layers = [l for l in _mm(client, month="2026-03")["layers"] if l["id"].startswith("cat:")]
    assert [(l["name"], l["amount"]) for l in layers] == [("Food", 100), ("Housing", 0)]  # spending first; the unspent one is listed after, sliceless


def test_an_empty_ledger_is_all_zero_not_an_error(client):
    mm = _mm(client)
    assert mm["money_in"]["total"] == 0 and mm["layers"] == [] and mm["spent"] == 0
    assert mm["bars"]["overall"]["over"] is False and mm["over_by"] == 0


def test_spending_more_than_came_in_reports_over_by_and_never_a_negative_slice(client):
    a = _account(client)
    _txn(client, a, "2026-03-01", 100, "income")
    _txn(client, a, "2026-03-02", 400, category="Groceries")
    mm = _mm(client, month="2026-03")
    assert mm["over_by"] == 300 and "left" not in [l["id"] for l in mm["layers"]]
    assert round(sum(l["amount"] for l in mm["layers"]), 2) == mm["spent"] == 400    # more went out than came in: the slices are the spending
    assert all(l["amount"] >= 0 for l in mm["layers"])


def test_bars_group_fixed_flexible_and_unbudgeted(client, march):
    bars = _mm(client, month="2026-03")["bars"]
    assert [g["id"] for g in bars["groups"]] == ["fixed", "flex", "unb"]
    assert _cats(_mm(client, month="2026-03"), "fixed")["Housing"]["actual"] == 1650
    assert set(_cats(_mm(client, month="2026-03"), "flex")) == {"Food", "Eating out"}
    assert "Health" in _cats(_mm(client, month="2026-03"), "unb")
    assert _cats(_mm(client, month="2026-03"), "unb")["Health"]["budget"] is None


def test_over_a_category_but_within_overall_is_covered(client, march):
    mm = _mm(client, month="2026-03")
    # budget 1650 + 600 + 100 = 2350; spent 1650 + 440 + 130 + 140 unbudgeted = 2360 -> over overall by 10 (unbudgeted counts)
    assert mm["bars"]["overall"]["over"] is True
    assert _cats(mm, "flex")["Eating out"]["over"] is True and _cats(mm, "flex")["Eating out"]["covered"] is False
    # now raise the overall budget so the overall is within budget while Eating out is still over its own
    client.put("/api/expenses/budgets/%d" % _cats(mm, "flex")["Food"]["id"], json={"monthly_limit": 700, "scope": "onwards", "effective_month": "2026-03"})
    mm = _mm(client, month="2026-03")
    o = mm["bars"]["overall"]
    assert o["over"] is False and o["over_categories"] == 1 and o["over_sum"] == 30 and o["diff"] == 90
    eo = _cats(mm, "flex")["Eating out"]
    assert eo["over"] is True and eo["covered"] is True


def test_unbudgeted_spending_counts_toward_the_overall_budget(client):
    a = _account(client)
    _bc(client, "Food", ["Groceries"], 500, "variable")
    _txn(client, a, "2026-03-02", 450, category="Groceries")
    assert _mm(client, month="2026-03")["bars"]["overall"]["over"] is False
    _txn(client, a, "2026-03-03", 100, category="Health")  # in no budget
    o = _mm(client, month="2026-03")["bars"]["overall"]
    assert o["over"] is True and o["unbudgeted"] == 100 and o["diff"] == -50


def test_a_paycheck_breakdown_never_adds_taxes_to_the_donut(client):
    """Deposits are net pay, so what arrives is what the donut splits: taxes and pre-tax deductions never come into it."""
    a = _account(client)
    client.post("/api/income-sources", json={"name": "Paycheck", "account_id": a, "income_category_id": _cat(client, "Paycheck", "income"),
                                             "gross_pay": 2500, "tax_withheld": 500, "pretax_savings": 250})
    for d in ("2026-03-01", "2026-03-15"):
        _txn(client, a, d, 1750, "income", category="Paycheck")
    mm = _mm(client, month="2026-03")
    assert mm["money_in"]["income"] == 3500 and mm["money_in"]["total"] == 3500
    assert "taxes" not in mm["money_in"] and "pretax_savings" not in mm["money_in"]
    assert "tax" not in [l["id"] for l in mm["layers"]]
    assert [l["id"] for l in mm["layers"]] == ["left"] and _layer(mm, "left") == 3500


def test_a_source_without_a_category_or_breakdown_changes_nothing(client):
    a = _account(client)
    client.post("/api/income-sources", json={"name": "Side", "account_id": a, "gross_pay": 100, "tax_withheld": 10})
    _txn(client, a, "2026-03-01", 90, "income", category="Paycheck")
    assert _mm(client, month="2026-03")["money_in"]["total"] == 90


@pytest.mark.parametrize("body", [
    {"tax_withheld": 10},                                     # tax without gross pay
    {"gross_pay": 100, "tax_withheld": 80, "pretax_savings": 30},  # deductions exceed gross
])
def test_an_impossible_paycheck_breakdown_is_refused(client, body):
    a = _account(client)
    r = client.post("/api/income-sources", json={"name": "Bad", "account_id": a, **body})
    assert r.status_code == 400


def test_a_breakdown_can_be_edited_and_cleared(client):
    a = _account(client)
    sid = client.post("/api/income-sources", json={"name": "Pay", "account_id": a, "gross_pay": 100, "tax_withheld": 20}).json()["id"]
    r = client.put(f"/api/income-sources/{sid}", json={"tax_withheld": 30}).json()
    assert r["net_pay"] == 70
    r = client.put(f"/api/income-sources/{sid}", json={"gross_pay": None, "tax_withheld": None, "pretax_savings": None}).json()
    assert r["gross_pay"] is None and r["net_pay"] is None


def test_savings_moves_are_not_slices_and_do_not_count_as_spending(client, march):
    hysa = _txn(client, march, "2026-03-20", 300)
    _retype(client, hysa, "hysa_to")
    mm = _mm(client, month="2026-03")
    assert mm["strip"]["hysa_to"] == 300
    assert "save" not in [l["id"] for l in mm["layers"]] and mm["spent"] == 1650 + 440 + 130 + 140
    assert _layer(mm, "left") == 5000 - 2360        # moved to savings, not spent: it is still left over


def test_funded_from_savings_counts_as_money_in(client):
    a = _account(client)
    pull = _txn(client, a, "2026-03-03", 400, "income")
    _retype(client, pull, "hysa_from")
    _txn(client, a, "2026-03-04", 300, category="Groceries")
    mm = _mm(client, month="2026-03")
    assert mm["money_in"]["funded_from_savings"] == 400 and mm["money_in"]["total"] == 400
    assert _layer(mm, "left") == 100 and round(sum(l["amount"] for l in mm["layers"]), 2) == 400


def test_fronted_for_others_is_not_carved_out_so_the_slice_matches_its_bar(client):
    a = _account(client)
    _bc(client, "Fixed bills", ["Bills & Utilities"], 2000, "fixed")
    _txn(client, a, "2026-03-01", 3000, "income")
    rent = _txn(client, a, "2026-03-02", 1000, category="Bills & Utilities")
    client.patch(f"/api/expenses/transactions/{rent}", json={"is_shared": True, "others_share": 400})
    mm = _mm(client, month="2026-03")
    assert _named(mm, "Fixed bills") == 1000 == _cats(mm, "fixed")["Fixed bills"]["actual"]     # slice and bar agree
    assert "front" not in [l["id"] for l in mm["layers"]]
    credit = _txn(client, a, "2026-03-09", 400, "income")
    _retype(client, credit, "credit")
    client.post("/api/repayments", json={"expense_id": rent, "credit_id": credit, "amount": 400})
    mm = _mm(client, month="2026-03")
    assert _named(mm, "Fixed bills") == 600 == _cats(mm, "fixed")["Fixed bills"]["actual"]      # repaid: both drop


def test_every_slice_has_a_bar_and_every_bar_with_spending_has_a_slice(client, march):
    mm = _mm(client, month="2026-03")
    bars = {c["name"]: c["actual"] for g in mm["bars"]["groups"] for c in g["categories"] if g["id"] != "unb"}
    slices = {l["name"]: l["amount"] for l in mm["layers"] if l["id"].startswith("cat:")}
    assert slices == {n: a for n, a in bars.items() if a > 0}
    assert _layer(mm, "unb") == next(g for g in mm["bars"]["groups"] if g["id"] == "unb")["actual"]


def test_trips_count_as_flexible_spending(client):
    a = _account(client)
    _txn(client, a, "2026-03-01", 1000, "income")
    trip = client.post("/api/trips", json={"name": "Lisbon", "start_date": "2026-03-05", "end_date": "2026-03-09", "account_ids": [a]}).json()["id"]
    e = _txn(client, a, "2026-03-06", 200, category="Travel")
    assert client.patch(f"/api/expenses/transactions/{e}", json={"trip_id": trip}).status_code == 200
    mm = _mm(client, month="2026-03")
    assert _layer(mm, "trips") == 200 and _cats(mm, "flex")["Trips"]["actual"] == 200


def test_periods_month_ytd_and_year_use_the_right_budget(client):
    a = _account(client)
    _bc(client, "Food", ["Groceries"], 100, "variable")
    today = date.today()
    cur_year = today.year
    _txn(client, a, f"{cur_year}-01-10", 80, category="Groceries")
    month = _mm(client, period="month", month=f"{cur_year}-01")
    assert month["bars"]["overall"]["budget"] == 100 and month["bars"]["overall"]["basis"] == "to_date"
    ytd = _mm(client, period="ytd")
    year = _mm(client, period="year")
    months_so_far = today.month
    assert ytd["bars"]["overall"]["budget"] == 100 * months_so_far and ytd["bars"]["overall"]["basis"] == "to_date"
    assert year["bars"]["overall"]["budget"] == 100 * 12 and year["bars"]["overall"]["basis"] == "annual"
    assert ytd["complete"] is False and ytd["year"] == cur_year


def test_a_finished_year_is_complete_and_ytd_equals_year(client):
    a = _account(client)
    _bc(client, "Food", ["Groceries"], 100, "variable")
    _txn(client, a, "2025-06-10", 80, category="Groceries")
    ytd, year = _mm(client, period="ytd", year=2025), _mm(client, period="year", year=2025)
    assert ytd["complete"] is True and year["complete"] is True
    assert ytd["bars"]["overall"]["budget"] == year["bars"]["overall"]["budget"] == 1200
    assert year["month"] == "2025-12"


def test_years_list_starts_at_the_first_year_with_data(client):
    a = _account(client)
    _txn(client, a, "2024-05-01", 10, category="Groceries")
    years = _mm(client)["years"]
    assert years[0] == 2024 and years[-1] == date.today().year and years == sorted(years)


def test_period_and_year_are_validated(client):
    assert client.get("/api/moneymap", params={"period": "decade"}).status_code == 422
    assert client.get("/api/moneymap", params={"period": "year", "year": date.today().year + 5}).status_code == 400


def test_a_ledger_only_sees_its_own_money_map(client, march):
    outsider, _uid, _lid = user_in_new_ledger("mm_outsider")
    mm = outsider.get("/api/moneymap", params={"month": "2026-03"}).json()
    assert mm["money_in"]["total"] == 0 and mm["layers"] == []
    assert mm["bars"]["groups"][0]["categories"] == []


def test_requires_authentication(unauthenticated_client):
    assert unauthenticated_client.get("/api/moneymap").status_code == 401
    assert unauthenticated_client.post("/api/repayments", json={"expense_id": 1, "credit_id": 2, "amount": 1}).status_code == 401


def test_over_by_is_a_plain_zero_never_negative_zero(client, march):
    import math
    mm = _mm(client, month="2026-03")
    assert mm["over_by"] == 0 and math.copysign(1.0, mm["over_by"]) == 1.0
    exact = _mm(client, month="2026-02")  # an empty month: everything is exactly zero
    assert math.copysign(1.0, exact["over_by"]) == 1.0


def test_only_one_income_source_per_category_may_carry_paycheck_details(client):
    a = _account(client)
    cat = _cat(client, "Paycheck", "income")
    first = client.post("/api/income-sources", json={"name": "Main", "account_id": a, "income_category_id": cat, "gross_pay": 2500, "tax_withheld": 500})
    assert first.status_code == 201
    second = client.post("/api/income-sources", json={"name": "Second", "account_id": a, "income_category_id": cat, "gross_pay": 1000, "tax_withheld": 100})
    assert second.status_code == 400 and "'Main' already has paycheck details" in second.json()["detail"]
    # without details, or in another category, it is fine
    assert client.post("/api/income-sources", json={"name": "Plain", "account_id": a, "income_category_id": cat}).status_code == 201
    assert client.post("/api/income-sources", json={"name": "Bonus pay", "account_id": a, "income_category_id": _cat(client, "Bonus", "income"),
                                                    "gross_pay": 1000, "tax_withheld": 100}).status_code == 201


def test_adding_details_or_moving_category_cannot_create_the_clash_either(client):
    a = _account(client)
    paycheck, bonus = _cat(client, "Paycheck", "income"), _cat(client, "Bonus", "income")
    client.post("/api/income-sources", json={"name": "Main", "account_id": a, "income_category_id": paycheck, "gross_pay": 2500, "tax_withheld": 500})
    plain = client.post("/api/income-sources", json={"name": "Plain", "account_id": a, "income_category_id": paycheck}).json()["id"]
    assert client.put(f"/api/income-sources/{plain}", json={"gross_pay": 900}).status_code == 400            # adding details into the clash
    other = client.post("/api/income-sources", json={"name": "Other", "account_id": a, "income_category_id": bonus, "gross_pay": 800}).json()["id"]
    assert client.put(f"/api/income-sources/{other}", json={"income_category_id": paycheck}).status_code == 400  # moving into the clash
    assert client.put(f"/api/income-sources/{other}", json={"gross_pay": 900}).status_code == 200              # editing its own is fine
    main = next(s for s in client.get("/api/income-sources").json() if s["name"] == "Main")["id"]
    assert client.put(f"/api/income-sources/{main}", json={"tax_withheld": 450}).status_code == 200            # a source never clashes with itself


def test_a_budget_category_with_nothing_spent_still_has_a_legend_row(client):
    """Reported: a new budget category did not show in the donut. It has no slice until it has spending, but its row is listed with $0."""
    acct = _account(client)
    _txn(client, acct, "2024-03-02", 2000, kind="income")
    _bc(client, "Brand new", ["Groceries"], 150)
    mm = _mm(client, period="month", month="2024-03")
    row = next(l for l in mm["layers"] if l["name"] == "Brand new")
    assert row["amount"] == 0 and row["pct"] == 0 and row["id"].startswith("cat:")


def test_the_month_list_runs_from_the_first_data_month_to_this_one(client):
    acct = _account(client)
    _txn(client, acct, "2024-03-02", 10)
    mm = _mm(client, period="month", month="2024-03")
    assert mm["months"][0] == "2024-03" and mm["months"] == sorted(mm["months"])
    from core import clock
    assert mm["months"][-1] == clock.today().strftime("%Y-%m")
