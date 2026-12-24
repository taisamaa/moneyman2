"""Budget snapshot (v0.10.1): the monthly budget-vs-actual table and the
yearly view, effective-dated budget amounts ("only this month" / "this month
onwards"), date-ranged category membership, missing-month detection, the
Trips/Unbudgeted rows, fixed/variable subtotals, and ledger scoping (users in
one ledger share budgets; other ledgers never see them). See
features/budget_snapshot.md."""
from fastapi.testclient import TestClient

import main
from core import security
from core.database import SessionLocal
from models.user import UserModel
from services.expense_seed_service import seed_expense_categories


def _account(client, name="Snap Card"):
    resp = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": 0})
    assert resp.status_code == 201, resp.text
    return resp.json()


def _cat(client, name, kind="expense"):
    return next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": kind}).json() if c["name"] == name)


def _txn(client, account_id, day, amount, category=None, kind="expense"):
    body = {"account_id": account_id, "date": day, "amount": amount, "description": "t", "kind": kind}
    if category:
        body["category_id"] = _cat(client, category, kind)
    resp = client.post("/api/expenses/transactions", json=body)
    assert resp.status_code == 201, resp.text
    return resp.json()


def _bc(client, name, cats=(), **extra):
    body = {"name": name, "category_ids": [_cat(client, c) for c in cats], **extra}
    resp = client.post("/api/expenses/budgets", json=body)
    assert resp.status_code == 201, resp.text
    return resp.json()["id"]


def _amount(client, bc_id, month, amount, scope="onwards"):
    resp = client.put(f"/api/expenses/budgets/{bc_id}/amounts", json={"entries": [
        {"month": month, "amount": amount, "scope": scope}]})
    assert resp.status_code == 200, resp.text


def _snap(client, month, view="month"):
    resp = client.get("/api/expenses/budgets/snapshot", params={"month": month, "view": view})
    assert resp.status_code == 200, resp.text
    return resp.json()


def _row(snap, name):
    return next(r for r in snap["budget_categories"] if r["name"] == name)


def _budget(client, bc_name, month):
    return _row(_snap(client, month), bc_name)["budget"]


def _user_client(username):
    """A user who is the ONLY member of their own new ledger — must never see the default ledger's budgets."""
    from ledger_helpers import user_in_new_ledger
    c, uid, _lid = user_in_new_ledger(username)
    return c, uid


# ── monthly table ────────────────────────────────────────────────────────────

def test_unset_budget_shows_not_set_but_still_shows_actual(client):
    acct = _account(client)
    _bc(client, "Food", ["Groceries"])
    _txn(client, acct["id"], "2026-09-10", -40.0, "Groceries")
    row = _row(_snap(client, "2026-09"), "Food")
    assert row["budget"] is None and row["budget_set"] is False
    assert row["actual"] == 40.0 and row["over"] is False and row["remaining"] is None


def test_budget_over_flag_and_remaining(client):
    acct = _account(client)
    bc = _bc(client, "Food", ["Groceries"])
    _amount(client, bc, "2026-09", 100)
    _txn(client, acct["id"], "2026-09-10", -130.0, "Groceries")
    row = _row(_snap(client, "2026-09"), "Food")
    assert row["budget"] == 100 and row["actual"] == 130.0 and row["over"] is True and row["remaining"] == -30.0


def test_zero_budget_is_treated_as_unset(client):
    bc = _bc(client, "Misc", ["Gas"])
    _amount(client, bc, "2026-09", 0)
    row = _row(_snap(client, "2026-09"), "Misc")
    assert row["budget"] is None and row["budget_set"] is False


def test_negative_budget_rejected(client):
    bc = _bc(client, "Misc", ["Gas"])
    resp = client.put(f"/api/expenses/budgets/{bc}/amounts", json={"entries": [{"month": "2026-09", "amount": -5}]})
    assert resp.status_code == 400


def test_bad_month_rejected(client):
    assert client.get("/api/expenses/budgets/snapshot", params={"month": "2026-13"}).status_code == 400
    assert client.get("/api/expenses/budgets/snapshot", params={"month": "nope"}).status_code == 400
    assert client.get("/api/expenses/budgets/snapshot", params={"view": "week"}).status_code == 422


# ── effective-dated amounts ──────────────────────────────────────────────────

def test_budget_carries_forward_and_never_backfills(client):
    bc = _bc(client, "Food", ["Groceries"])
    _amount(client, bc, "2026-08", 100)
    assert _budget(client, "Food", "2026-07") is None  # never backfilled
    assert _budget(client, "Food", "2026-08") == 100
    assert _budget(client, "Food", "2027-03") == 100  # carried forward across the year boundary


def test_onwards_change_applies_from_that_month(client):
    bc = _bc(client, "Food", ["Groceries"])
    _amount(client, bc, "2026-08", 100)
    _amount(client, bc, "2026-10", 150, "onwards")
    assert [_budget(client, "Food", m) for m in ("2026-09", "2026-10", "2026-11", "2027-02")] == [100, 150, 150, 150]


def test_this_month_change_only_touches_that_month(client):
    bc = _bc(client, "Food", ["Groceries"])
    _amount(client, bc, "2026-08", 100)
    _amount(client, bc, "2026-10", 150, "this_month")
    assert [_budget(client, "Food", m) for m in ("2026-09", "2026-10", "2026-11", "2027-06")] == [100, 150, 100, 100]


def test_this_month_on_a_month_before_any_budget_leaves_next_month_missing(client):
    bc = _bc(client, "Food", ["Groceries"])
    _amount(client, bc, "2026-06", 90, "this_month")
    assert _budget(client, "Food", "2026-06") == 90
    assert _budget(client, "Food", "2026-07") is None  # not dragged along


def test_onwards_change_keeps_later_explicit_entries(client):
    bc = _bc(client, "Food", ["Groceries"])
    _amount(client, bc, "2026-08", 100)
    _amount(client, bc, "2026-12", 300)
    _amount(client, bc, "2026-09", 120, "onwards")
    assert [_budget(client, "Food", m) for m in ("2026-08", "2026-09", "2026-11", "2026-12")] == [100, 120, 120, 300]


def test_clearing_a_budget_onwards_stops_the_carry_forward(client):
    bc = _bc(client, "Food", ["Groceries"])
    _amount(client, bc, "2026-08", 100)
    _amount(client, bc, "2026-11", None, "onwards")
    assert [_budget(client, "Food", m) for m in ("2026-10", "2026-11", "2027-01")] == [100, None, None]


def test_setting_the_value_already_in_force_writes_nothing_new(client, db):
    from models.budget_category import BudgetAmountModel
    bc = _bc(client, "Food", ["Groceries"])
    _amount(client, bc, "2026-08", 100)
    _amount(client, bc, "2026-10", 100)
    assert db.query(BudgetAmountModel).filter(BudgetAmountModel.budget_category_id == bc).count() == 1


def test_legacy_monthly_limit_on_create_starts_this_month_onwards(client):
    from datetime import date
    today = date.today()
    bc = _bc(client, "Food", ["Groceries"], monthly_limit=250)
    assert _budget(client, "Food", f"{today.year}-{today.month:02d}") == 250
    prev = f"{today.year - 1}-12" if today.month == 1 else f"{today.year}-{today.month - 1:02d}"
    assert _budget(client, "Food", prev) is None
    assert bc


# ── yearly view ──────────────────────────────────────────────────────────────

def test_year_view_budget_to_date_vs_annual_and_remaining(client):
    acct = _account(client)
    bc = _bc(client, "Food", ["Groceries"])
    _amount(client, bc, "2026-01", 100)
    for m, amt in (("01", -150.0), ("03", -300.0), ("06", -300.0)):  # 750 by June
        _txn(client, acct["id"], f"2026-{m}-05", amt, "Groceries")
    _txn(client, acct["id"], "2026-07-05", -999.0, "Groceries")  # after the selected month: excluded
    snap = _snap(client, "2026-06", "year")
    row = _row(snap, "Food")
    assert row["budget_to_date"] == 600 and row["annual_budget"] == 1200
    assert row["actual_to_date"] == 750 and row["remaining"] == 450 and row["over"] is True
    assert snap["budget_year"]["months_elapsed"] == 6 and snap["budget_year"]["months_remaining"] == 6
    assert snap["has_missing_budgets"] is False and snap["totals"]["remaining"] == 450


def test_year_view_flags_missing_months_before_the_first_entry(client):
    bc = _bc(client, "Groceries", ["Groceries"])
    _amount(client, bc, "2026-08", 100)
    snap = _snap(client, "2026-09", "year")
    row = _row(snap, "Groceries")
    assert row["missing_months"] == [f"2026-{m:02d}" for m in range(1, 8)]
    assert "2026-06" in snap["missing_months"] and "2026-07" in snap["missing_months"]
    assert snap["has_missing_budgets"] is True


def test_filling_in_missing_months_clears_them(client):
    bc = _bc(client, "Groceries", ["Groceries"])
    _amount(client, bc, "2026-08", 100)
    resp = client.put(f"/api/expenses/budgets/{bc}/amounts", json={"entries": [
        {"month": f"2026-{m:02d}", "amount": 80, "scope": "this_month"} for m in range(1, 8)]})
    assert resp.status_code == 200
    snap = _snap(client, "2026-09", "year")
    assert snap["has_missing_budgets"] is False
    assert _budget(client, "Groceries", "2026-07") == 80 and _budget(client, "Groceries", "2026-08") == 100


def test_filling_one_month_leaves_the_others_missing(client):
    bc = _bc(client, "Groceries", ["Groceries"])
    _amount(client, bc, "2026-08", 100)
    _amount(client, bc, "2026-06", 80, "this_month")
    missing = _snap(client, "2026-09", "year")["missing_months"]
    assert "2026-06" not in missing and "2026-07" in missing


def test_category_with_no_budget_anywhere_in_the_year_is_not_flagged_missing(client):
    _bc(client, "Misc", ["Gas"])
    snap = _snap(client, "2026-09", "year")
    assert _row(snap, "Misc")["budget_set"] is False and snap["missing_months"] == []


def test_default_budget_year_is_calendar_year(client):
    snap = _snap(client, "2026-09", "year")
    assert snap["budget_year"]["start"] == "2026-01" and snap["budget_year"]["end"] == "2026-12"


def test_configurable_budget_year_window_and_calculation(client):
    acct = _account(client)
    bc = _bc(client, "Food", ["Groceries"])
    _amount(client, bc, "2026-07", 100)
    _txn(client, acct["id"], "2026-07-10", -60.0, "Groceries")
    _txn(client, acct["id"], "2026-09-10", -40.0, "Groceries")
    assert client.put("/api/expenses/ledger", json={"budget_year_start_month": 7}).status_code == 200
    snap = _snap(client, "2026-09", "year")
    assert snap["budget_year"]["start"] == "2026-07" and snap["budget_year"]["end"] == "2027-06"
    row = _row(snap, "Food")
    assert row["budget_to_date"] == 300 and row["annual_budget"] == 1200 and row["actual_to_date"] == 100
    assert snap["has_missing_budgets"] is False  # a Jul–Jun year starting when budgeting started is complete
    # A month before the budget year rolls back to the previous window.
    assert _snap(client, "2026-03", "year")["budget_year"]["start"] == "2025-07"


def test_invalid_budget_year_start_month_rejected(client):
    assert client.put("/api/expenses/ledger", json={"budget_year_start_month": 13}).status_code == 400
    assert client.put("/api/expenses/ledger", json={"budget_year_start_month": 0}).status_code == 400


# ── date-ranged membership ───────────────────────────────────────────────────

def test_category_joining_a_budget_category_from_september_leaves_august_alone(client):
    acct = _account(client)
    client.post("/api/expenses/categories", json={"name": "Costco", "kind": "expense"})
    bc = _bc(client, "Groceries BC", ["Groceries"])
    _amount(client, bc, "2026-01", 500)
    _txn(client, acct["id"], "2026-08-10", -70.0, "Costco")
    _txn(client, acct["id"], "2026-09-10", -90.0, "Costco")
    _txn(client, acct["id"], "2026-09-11", -10.0, "Groceries")
    resp = client.put(f"/api/expenses/budgets/{bc}", json={
        "category_ids": [_cat(client, "Groceries"), _cat(client, "Costco")],
        "effective_month": "2026-09", "scope": "onwards"})
    assert resp.status_code == 200, resp.text
    aug, sep = _snap(client, "2026-08"), _snap(client, "2026-09")
    assert _row(aug, "Groceries BC")["actual"] == 0 and aug["unbudgeted"]["actual"] == 70.0
    assert _row(sep, "Groceries BC")["actual"] == 100.0 and sep["unbudgeted"]["actual"] == 0
    assert _snap(client, "2027-02")["budget_categories"][0]["categories"] == ["Costco", "Groceries"]


def test_membership_this_month_only_reverts_the_next_month(client):
    client.post("/api/expenses/categories", json={"name": "Costco", "kind": "expense"})
    bc = _bc(client, "Groceries BC", ["Groceries"])
    client.put(f"/api/expenses/budgets/{bc}", json={
        "category_ids": [_cat(client, "Groceries"), _cat(client, "Costco")],
        "effective_month": "2026-09", "scope": "this_month"})
    cats = {m: _row(_snap(client, m), "Groceries BC")["categories"] for m in ("2026-08", "2026-09", "2026-10")}
    assert cats["2026-08"] == ["Groceries"] and cats["2026-10"] == ["Groceries"]
    assert cats["2026-09"] == ["Costco", "Groceries"]


def test_removing_a_category_from_a_month_onwards_keeps_earlier_history(client):
    acct = _account(client)
    bc = _bc(client, "Food", ["Groceries", "Eating Out"])
    _txn(client, acct["id"], "2026-08-05", -20.0, "Eating Out")
    _txn(client, acct["id"], "2026-10-05", -30.0, "Eating Out")
    client.put(f"/api/expenses/budgets/{bc}", json={
        "category_ids": [_cat(client, "Groceries")], "effective_month": "2026-09", "scope": "onwards"})
    assert _row(_snap(client, "2026-08"), "Food")["actual"] == 20.0
    oct_snap = _snap(client, "2026-10")
    assert _row(oct_snap, "Food")["actual"] == 0 and oct_snap["unbudgeted"]["actual"] == 30.0


def test_same_category_cannot_be_in_two_budget_categories_in_the_same_month(client):
    _bc(client, "Food", ["Groceries"])
    resp = client.post("/api/expenses/budgets", json={"name": "Dup", "category_ids": [_cat(client, "Groceries")]})
    assert resp.status_code == 400


def test_same_category_can_move_between_budget_categories_across_months(client):
    acct = _account(client)
    a = _bc(client, "A", ["Groceries"], effective_month="2026-01")
    b = _bc(client, "B", [], effective_month="2026-01")
    # A gives Groceries up from Oct; B takes it from Oct.
    assert client.put(f"/api/expenses/budgets/{a}", json={"category_ids": [], "effective_month": "2026-10"}).status_code == 200
    assert client.put(f"/api/expenses/budgets/{b}", json={
        "category_ids": [_cat(client, "Groceries")], "effective_month": "2026-10"}).status_code == 200
    _txn(client, acct["id"], "2026-09-05", -11.0, "Groceries")
    _txn(client, acct["id"], "2026-10-05", -22.0, "Groceries")
    assert _row(_snap(client, "2026-09"), "A")["actual"] == 11.0
    assert _row(_snap(client, "2026-10"), "B")["actual"] == 22.0 and _row(_snap(client, "2026-10"), "A")["actual"] == 0


def test_overlap_in_a_later_month_is_rejected(client):
    a = _bc(client, "A", ["Groceries"], effective_month="2026-01")
    b = _bc(client, "B", [], effective_month="2026-01")
    resp = client.put(f"/api/expenses/budgets/{b}", json={
        "category_ids": [_cat(client, "Groceries")], "effective_month": "2026-10", "scope": "this_month"})
    assert resp.status_code == 400 and a


# ── Trips / Unbudgeted / totals ──────────────────────────────────────────────

def test_trip_expenses_count_under_trips_not_their_category(client):
    acct = _account(client)
    _bc(client, "Food", ["Eating Out"])
    client.post("/api/trips", json={"name": "Tokyo", "start_date": "2026-09-05", "end_date": "2026-09-09",
                                    "account_ids": [acct["id"]]})
    trip_txn = _txn(client, acct["id"], "2026-09-06", -80.0, "Eating Out")
    assert trip_txn["trip_id"] is not None
    _txn(client, acct["id"], "2026-09-20", -25.0, "Eating Out")
    snap = _snap(client, "2026-09")
    assert snap["trips"]["actual"] == 80.0 and _row(snap, "Food")["actual"] == 25.0
    assert snap["totals"]["actual"] == 105.0  # nothing counted twice


def test_unbudgeted_row_includes_unassigned_and_uncategorized_so_the_total_is_real(client):
    acct = _account(client)
    _bc(client, "Food", ["Groceries"])
    _txn(client, acct["id"], "2026-09-05", -10.0, "Groceries")
    _txn(client, acct["id"], "2026-09-06", -20.0, "Gas")  # in no budget category
    _txn(client, acct["id"], "2026-09-07", -5.0)  # uncategorized
    snap = _snap(client, "2026-09")
    assert snap["unbudgeted"]["actual"] == 25.0
    assert {c["name"] for c in snap["unbudgeted"]["categories"]} == {"Gas", "Uncategorized"}
    assert snap["totals"]["actual"] == 35.0


def test_income_and_net_saved(client):
    acct = _account(client)
    _txn(client, acct["id"], "2026-09-01", 5000.0, None, kind="income")
    _txn(client, acct["id"], "2026-09-05", -1200.0, "Gas")
    snap = _snap(client, "2026-09")
    assert snap["totals"]["income"] == 5000.0 and snap["totals"]["net_saved"] == 3800.0


def test_ignored_category_spend_is_excluded(client):
    acct = _account(client)
    _txn(client, acct["id"], "2026-09-05", -500.0, "Ignored")
    assert _snap(client, "2026-09")["totals"]["actual"] == 0


def test_other_months_spend_does_not_leak_into_a_month(client):
    acct = _account(client)
    _bc(client, "Food", ["Groceries"])
    _txn(client, acct["id"], "2026-08-31", -10.0, "Groceries")
    _txn(client, acct["id"], "2026-10-01", -20.0, "Groceries")
    assert _row(_snap(client, "2026-09"), "Food")["actual"] == 0


def test_fixed_and_variable_totals(client):
    acct = _account(client)
    rent = _bc(client, "Rent", ["Bills & Utilities"], expense_type="fixed")
    food = _bc(client, "Food", ["Groceries"], expense_type="variable")
    _bc(client, "Other", ["Gas"])
    _amount(client, rent, "2026-09", 1000)
    _amount(client, food, "2026-09", 400)
    _txn(client, acct["id"], "2026-09-01", -1000.0, "Bills & Utilities")
    _txn(client, acct["id"], "2026-09-05", -350.0, "Groceries")
    _txn(client, acct["id"], "2026-09-06", -50.0, "Gas")
    by = _snap(client, "2026-09")["totals"]["by_type"]
    assert by["fixed"] == {"budget": 1000.0, "actual": 1000.0}
    assert by["variable"] == {"budget": 400.0, "actual": 350.0}
    assert by["unclassified"]["actual"] == 50.0


def test_fixed_variable_can_be_changed_and_cleared_and_validated(client):
    bc = _bc(client, "Rent", ["Bills & Utilities"], expense_type="fixed")
    assert client.put(f"/api/expenses/budgets/{bc}", json={"expense_type": "variable"}).status_code == 200
    assert _row(_snap(client, "2026-09"), "Rent")["expense_type"] == "variable"
    assert client.put(f"/api/expenses/budgets/{bc}", json={"clear_expense_type": True}).status_code == 200
    assert _row(_snap(client, "2026-09"), "Rent")["expense_type"] is None
    assert client.put(f"/api/expenses/budgets/{bc}", json={"expense_type": "sometimes"}).status_code == 400


def test_year_view_totals_and_trips(client):
    acct = _account(client)
    bc = _bc(client, "Food", ["Groceries"], expense_type="variable")
    _amount(client, bc, "2026-01", 100)
    _txn(client, acct["id"], "2026-02-05", -50.0, "Groceries")
    _txn(client, acct["id"], "2026-03-05", 1000.0, None, kind="income")
    snap = _snap(client, "2026-03", "year")
    assert snap["totals"]["budget"] == 300 and snap["totals"]["actual"] == 50.0
    assert snap["totals"]["income"] == 1000.0 and snap["totals"]["net_saved"] == 950.0
    assert snap["totals"]["by_type"]["variable"] == {"budget": 300.0, "actual": 50.0}


# ── ledger scoping (membership itself is tested in test_ledgers.py) ──────────

def test_users_in_different_ledgers_never_see_each_others_budgets(client):
    _bc(client, "Mine", ["Groceries"])
    other, _ = _user_client("mom")
    assert other.get("/api/expenses/budgets/snapshot").json()["budget_categories"] == []
    bc_id = client.get("/api/expenses/budgets/snapshot").json()["budget_categories"][0]["id"]
    assert other.put(f"/api/expenses/budgets/{bc_id}", json={"name": "Hax"}).status_code == 404
    assert other.put(f"/api/expenses/budgets/{bc_id}/amounts", json={"entries": [
        {"month": "2026-09", "amount": 1}]}).status_code == 404
    assert other.delete(f"/api/expenses/budgets/{bc_id}").status_code == 404


def test_ledger_members_see_and_edit_the_same_budgets_and_spend(client):
    from ledger_helpers import make_user
    acct = _account(client)
    spouse, _spouse_id = make_user("wife")  # joins the default ledger, like any new user
    spouse_acct = spouse.post("/api/accounts", json={"name": "Her Card", "type": "Checking", "balance": 0}).json()
    bc = _bc(client, "Food", ["Groceries"])
    _txn(client, acct["id"], "2026-09-05", -10.0, "Groceries")
    _txn(spouse, spouse_acct["id"], "2026-09-06", -15.0, "Gas")

    for c in (client, spouse):
        snap = _snap(c, "2026-09")
        assert [r["name"] for r in snap["budget_categories"]] == ["Food"]
        assert snap["totals"]["actual"] == 25.0  # spend from BOTH members' accounts
    # Either member can edit.
    _amount(spouse, bc, "2026-09", 300)
    assert _budget(client, "Food", "2026-09") == 300


def test_budget_year_setting_is_per_ledger(client):
    other, _ = _user_client("mom")
    client.put("/api/expenses/ledger", json={"budget_year_start_month": 7})
    assert other.get("/api/expenses/ledger").json()["budget_year_start_month"] == 1
    assert client.get("/api/expenses/ledger").json()["budget_year_start_month"] == 7


def test_deleting_a_budget_category_removes_its_history(client, db):
    from models.budget_category import BudgetAmountModel, BudgetCategoryMemberModel
    bc = _bc(client, "Food", ["Groceries"])
    _amount(client, bc, "2026-08", 100)
    assert client.delete(f"/api/expenses/budgets/{bc}").status_code == 200
    assert db.query(BudgetAmountModel).count() == 0 and db.query(BudgetCategoryMemberModel).count() == 0
