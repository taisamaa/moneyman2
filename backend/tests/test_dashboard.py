"""v0.11.0 Dashboard: each member's own Overview layout (default, customize, reset, privacy) and the aggregates its widgets need
(cash flow by month, runway, spending trend, what needs attention)."""
import json
from datetime import date, datetime, timedelta

import pytest

from core.database import SessionLocal
from ledger_helpers import ledger_of, make_user, user_in_new_ledger
from models.balance_history import BalanceHistoryModel
from models.dashboard_layout import DashboardLayoutModel
from models.plaid_item import PlaidItemModel
from services import dashboard_service


def _layout(client, **kw):
    resp = client.get("/api/dashboard/layout", **kw)
    assert resp.status_code == 200, resp.text
    return resp.json()


def _ids(layout, hidden=False):
    return [w["id"] for w in layout["widgets"] if w["hidden"] == hidden]


# ------------------------------------------------------------------ layout

def test_a_new_member_sees_the_moneyman_default(client):
    lay = _layout(client)
    assert lay["is_default"] is True
    assert _ids(lay)[:4] == ["nw", "runway", "savings", "goals"]
    assert _ids(lay, hidden=True) == ["invest", "trips"]
    assert {w["id"]: w["size"] for w in lay["widgets"]}["runway"] == "half"


def test_every_default_widget_uses_a_supported_size():
    for w in dashboard_service.default_layout():
        assert w["size"] in dashboard_service.WIDGETS[w["id"]]


def test_saving_a_layout_reorders_resizes_and_hides(client):
    lay = _layout(client)
    widgets = [dict(w) for w in lay["widgets"]]
    widgets.sort(key=lambda w: w["id"] != "goals")          # goals first
    next(w for w in widgets if w["id"] == "runway")["size"] = "full"
    next(w for w in widgets if w["id"] == "budget")["hidden"] = True
    resp = client.put("/api/dashboard/layout", json={"widgets": widgets})
    assert resp.status_code == 200, resp.text
    saved = _layout(client)
    assert saved["is_default"] is False and saved["widgets"][0]["id"] == "goals"
    assert next(w for w in saved["widgets"] if w["id"] == "runway")["size"] == "full"
    assert "budget" in _ids(saved, hidden=True)


def test_saving_the_default_layout_again_counts_as_default(client):
    widgets = _layout(client)["widgets"]
    client.put("/api/dashboard/layout", json={"widgets": list(reversed(widgets))})
    assert _layout(client)["is_default"] is False
    client.put("/api/dashboard/layout", json={"widgets": widgets})
    assert _layout(client)["is_default"] is True


def test_reset_returns_to_the_default(client):
    widgets = _layout(client)["widgets"]
    client.put("/api/dashboard/layout", json={"widgets": list(reversed(widgets))})
    reset = client.delete("/api/dashboard/layout")
    assert reset.status_code == 200 and reset.json()["is_default"] is True
    assert _ids(_layout(client)) == _ids({"widgets": dashboard_service.default_layout()})


@pytest.mark.parametrize("body,fragment", [
    ({"widgets": [{"id": "nope", "size": "full"}]}, "Unknown widget"),
    ({"widgets": [{"id": "nw", "size": "half"}]}, "cannot be shown at size"),
    ({"widgets": [{"id": "nw", "size": "full"}, {"id": "nw", "size": "full"}]}, "only appear once"),
])
def test_invalid_layouts_are_rejected(client, body, fragment):
    resp = client.put("/api/dashboard/layout", json=body)
    assert resp.status_code == 400 and fragment in resp.json()["detail"]


def test_an_empty_layout_is_allowed_and_means_everything_is_in_the_add_list(client):
    resp = client.put("/api/dashboard/layout", json={"widgets": []})
    assert resp.status_code == 200
    lay = _layout(client)
    assert _ids(lay) == [] and len(_ids(lay, hidden=True)) == len(dashboard_service.WIDGETS)


def test_layouts_are_private_to_each_member_of_the_same_ledger(client):
    other, _uid = make_user("layout_mate")                       # joins the same (default) ledger
    mine = _layout(client)["widgets"]
    client.put("/api/dashboard/layout", json={"widgets": list(reversed(mine))})
    assert _layout(other)["is_default"] is True                    # the other member is unaffected
    theirs = [dict(w) for w in _layout(other)["widgets"]]
    next(w for w in theirs if w["id"] == "nw")["hidden"] = True
    other.put("/api/dashboard/layout", json={"widgets": theirs})
    assert _layout(client)["widgets"][0]["id"] == mine[-1]["id"]    # still mine, in my order
    other.delete("/api/dashboard/layout")
    assert _layout(client)["is_default"] is False                   # their reset did not touch mine


def test_a_member_has_a_separate_layout_in_each_ledger(client):
    from ledger_helpers import make_ledger
    from services import ledger_service
    second = make_ledger("Second ledger")
    db = SessionLocal()
    try:
        ledger_service.add_member(db, second, 1)
    finally:
        db.close()
    first = ledger_of(1)
    widgets = _layout(client)["widgets"]
    client.put("/api/dashboard/layout", json={"widgets": list(reversed(widgets))}, headers={"X-Ledger-Id": str(first)})
    in_first = client.get("/api/dashboard/layout", headers={"X-Ledger-Id": str(first)}).json()
    in_second = client.get("/api/dashboard/layout", headers={"X-Ledger-Id": str(second)}).json()
    assert in_first["is_default"] is False and in_second["is_default"] is True


def test_a_widget_added_in_a_later_release_appears_hidden_without_moving_the_rest(client):
    db = SessionLocal()
    try:
        old = [{"id": "goals", "size": "full", "hidden": False}, {"id": "nw", "size": "full", "hidden": False}]
        db.add(DashboardLayoutModel(ledger_id=ledger_of(1), user_id=1, layout=json.dumps(old)))
        db.commit()
    finally:
        db.close()
    lay = _layout(client)
    assert _ids(lay) == ["goals", "nw"]                              # their order, untouched
    assert set(_ids(lay, hidden=True)) == set(dashboard_service.WIDGETS) - {"goals", "nw"}


def test_stored_layouts_with_retired_widgets_or_bad_sizes_are_repaired(client):
    db = SessionLocal()
    try:
        stored = [{"id": "retired", "size": "full"}, {"id": "nw", "size": "half"}, {"id": "nw", "size": "full"},
                  {"id": "runway", "size": "huge", "hidden": True}]
        db.add(DashboardLayoutModel(ledger_id=ledger_of(1), user_id=1, layout=json.dumps(stored)))
        db.commit()
    finally:
        db.close()
    widgets = {w["id"]: w for w in _layout(client)["widgets"]}
    assert "retired" not in widgets and widgets["nw"]["size"] == "full"
    assert widgets["runway"]["size"] in dashboard_service.WIDGETS["runway"] and widgets["runway"]["hidden"] is True


def test_a_corrupt_stored_layout_falls_back_to_something_usable(client):
    db = SessionLocal()
    try:
        db.add(DashboardLayoutModel(ledger_id=ledger_of(1), user_id=1, layout="{not json"))
        db.commit()
    finally:
        db.close()
    assert len(_layout(client)["widgets"]) == len(dashboard_service.WIDGETS)


# ------------------------------------------------------------------ overview

def _account(client, name="Checking", balance=0.0):
    resp = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": balance})
    assert resp.status_code == 201, resp.text
    return resp.json()


def _cat(client, name, kind):
    return next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": kind}).json() if c["name"] == name)


def _txn(client, account_id, day, amount, kind="expense", category=None, cat_kind=None):
    body = {"account_id": account_id, "date": day.isoformat(), "description": "t", "amount": amount, "kind": kind}
    if category:
        body["category_id"] = _cat(client, category, cat_kind or kind)
    resp = client.post("/api/expenses/transactions", json=body)
    assert resp.status_code == 201, resp.text
    return resp.json()


def _raw_txn(account_id, day, amount, kind):
    """Kinds the manual-entry API refuses (they come from Plaid and imports) are inserted directly."""
    from models.transaction import TransactionModel
    db = SessionLocal()
    try:
        db.add(TransactionModel(user_id=1, account_id=account_id, date=day, description="raw", amount=amount, kind=kind, source="plaid",
                                external_id=f"{kind}-{amount}-{day}"))
        db.commit()
    finally:
        db.close()


def _overview(client):
    resp = client.get("/api/dashboard/overview")
    assert resp.status_code == 200, resp.text
    return resp.json()


def test_cash_flow_has_six_months_oldest_first_ending_with_this_month(client):
    months = _overview(client)["cash_flow"]["months"]
    assert len(months) == 6
    assert [m["month"] for m in months] == sorted(m["month"] for m in months)
    assert months[-1]["month"] == date.today().strftime("%Y-%m")


def test_cash_flow_sums_income_and_spending_by_month(client):
    acct = _account(client)
    today = date.today()
    _txn(client, acct["id"], today, 100, "expense", "Groceries")
    _txn(client, acct["id"], today, 2000, "income", "Paycheck")
    prev = (today.replace(day=1) - timedelta(days=1)).replace(day=15)
    _txn(client, acct["id"], prev, 40, "expense", "Gas")
    months = {m["month"]: m for m in _overview(client)["cash_flow"]["months"]}
    this, last = months[today.strftime("%Y-%m")], months[prev.strftime("%Y-%m")]
    assert (this["income"], this["expense"]) == (2000, 100) and (last["income"], last["expense"]) == (0, 40)


def test_cash_flow_leaves_out_ignored_categories_and_other_kinds(client):
    acct = _account(client)
    today = date.today()
    _txn(client, acct["id"], today, 500, "expense", "Ignored")
    _raw_txn(acct["id"], today, 75, "credit")
    _raw_txn(acct["id"], today, -200, "billpay")
    _txn(client, acct["id"], today, 60, "expense", "Groceries")
    this = _overview(client)["cash_flow"]["months"][-1]
    assert this["expense"] == 60 and this["income"] == 0


def test_savings_rate_is_what_was_kept_of_the_last_30_days_income(client):
    acct = _account(client)
    today = date.today()
    _txn(client, acct["id"], today - timedelta(days=3), 4000, "income", "Paycheck")
    _txn(client, acct["id"], today - timedelta(days=2), 1000, "expense", "Groceries")
    last = _overview(client)["cash_flow"]["last_30"]
    assert last["income"] == 4000 and last["expense"] == 1000 and last["net"] == 3000 and last["savings_rate"] == 75.0


def test_there_is_no_savings_rate_without_income(client):
    acct = _account(client)
    _txn(client, acct["id"], date.today(), 50, "expense", "Groceries")
    assert _overview(client)["cash_flow"]["last_30"]["savings_rate"] is None


def test_average_monthly_spend_covers_the_last_three_months(client):
    acct = _account(client)
    today = date.today()
    _txn(client, acct["id"], today - timedelta(days=10), 900, "expense", "Groceries")
    _txn(client, acct["id"], today - timedelta(days=50), 600, "expense", "Groceries")
    _txn(client, acct["id"], today - timedelta(days=150), 9999, "expense", "Groceries")
    assert _overview(client)["cash_flow"]["avg_monthly_spend"] == pytest.approx(500, abs=0.01)


def test_runway_is_the_emergency_fund_over_monthly_spending(client):
    acct = _account(client, balance=5000)
    client.post("/api/buckets", json={"name": "Emergency fund", "is_split_routing": False, "global_weight": 0,
                                      "seeds": [{"account_name": "Checking", "amount": 3000}],
                                      "allocations": [{"account_name": "Checking", "percentage": 5}]})
    _txn(client, acct["id"], date.today() - timedelta(days=5), 3000, "expense", "Groceries")        # 1,000 a month over 3 months
    runway = _overview(client)["runway"]
    assert runway["bucket_name"] == "Emergency fund" and runway["balance"] == 3000 and runway["months"] == 3.0


def test_no_runway_without_an_emergency_fund_or_spending(client):
    acct = _account(client, balance=5000)
    _txn(client, acct["id"], date.today(), 100, "expense", "Groceries")
    assert _overview(client)["runway"] is None
    client.post("/api/buckets", json={"name": "Emergency fund", "is_split_routing": False, "global_weight": 0,
                                      "allocations": [{"account_name": "Checking", "percentage": 5}]})
    client2 = _overview(client)
    assert client2["runway"]["months"] == 0.0


def test_spending_trend_compares_with_the_previous_30_days(client):
    acct = _account(client)
    today = date.today()
    _txn(client, acct["id"], today - timedelta(days=5), 300, "expense", "Groceries")
    _txn(client, acct["id"], today - timedelta(days=40), 200, "expense", "Groceries")
    _txn(client, acct["id"], today - timedelta(days=4), 80, "expense", "Gas")
    rows = {r["category_name"]: r for r in _overview(client)["spending"]}
    assert rows["Groceries"]["amount"] == 300 and rows["Groceries"]["previous"] == 200 and rows["Groceries"]["delta_pct"] == 50
    assert rows["Gas"]["previous"] is None and rows["Gas"]["delta_pct"] is None


def test_spending_trend_lists_at_most_five_categories_largest_first(client):
    acct = _account(client)
    for i, cat in enumerate(["Groceries", "Gas", "Shopping", "Travel", "Health", "Entertainment"]):
        _txn(client, acct["id"], date.today(), 10 + i, "expense", cat)
    rows = _overview(client)["spending"]
    assert len(rows) == 5 and [r["amount"] for r in rows] == sorted((r["amount"] for r in rows), reverse=True)


def test_attention_counts_lines_waiting_for_a_decision(client):
    acct = _account(client)
    _raw_txn(acct["id"], date.today(), -25, "uncategorized")
    _raw_txn(acct["id"], date.today(), -35, "uncategorized")
    assert _overview(client)["attention"]["uncategorized_count"] == 2


def test_attention_lists_manual_balances_not_updated_for_30_days(client):
    fresh, stale = _account(client, "Fresh", 10), _account(client, "Stale", 10)
    db = SessionLocal()
    try:
        db.query(BalanceHistoryModel).filter(BalanceHistoryModel.account_id == stale["id"]).delete()
        db.add(BalanceHistoryModel(user_id=1, account_id=stale["id"], balance=10, source="manual",
                                   recorded_at=datetime.now() - timedelta(days=45)))
        db.commit()
    finally:
        db.close()
    rows = _overview(client)["attention"]["stale_accounts"]
    assert [r["name"] for r in rows] == ["Stale"] and rows[0]["days"] >= 45


def test_attention_lists_banks_that_need_you_to_sign_in_again(client):
    db = SessionLocal()
    try:
        db.add(PlaidItemModel(user_id=1, ledger_id=ledger_of(1), item_id="broken", status="login_required",
                              institution_name="Chase", last_error="ITEM_LOGIN_REQUIRED"))
        db.add(PlaidItemModel(user_id=1, ledger_id=ledger_of(1), item_id="fine", status="active", institution_name="Ally"))
        db.commit()
    finally:
        db.close()
    plaid = _overview(client)["attention"]["plaid_problems"]
    assert [p["name"] for p in plaid] == ["Chase"] and plaid[0]["error"] == "ITEM_LOGIN_REQUIRED"


def test_the_overview_only_counts_this_ledgers_data(client):
    acct = _account(client)
    _txn(client, acct["id"], date.today(), 100, "expense", "Groceries")
    other, _uid, _lid = user_in_new_ledger("overview_outsider")
    flow = other.get("/api/dashboard/overview").json()["cash_flow"]
    assert all(m["expense"] == 0 for m in flow["months"]) and flow["avg_monthly_spend"] == 0


def _bank(db, item_id, **kw):
    db.add(PlaidItemModel(user_id=1, ledger_id=ledger_of(1), item_id=item_id, institution_name=kw.pop("name", item_id), **kw))


def test_attention_names_the_problem_in_plain_words_and_the_button_that_fixes_it(client):
    db = SessionLocal()
    try:
        _bank(db, "chase", name="Chase", status="error", health="needs_login", error_code="ITEM_LOGIN_REQUIRED", last_error="ITEM_LOGIN_REQUIRED: x")
        db.commit()
    finally:
        db.close()
    row = _overview(client)["attention"]["plaid_problems"][0]
    assert (row["name"], row["health"], row["action"]) == ("Chase", "needs_login", "repair")
    assert "sign in" in row["title"].lower() and "ITEM_LOGIN" not in row["title"] + row["what"]


def test_attention_ignores_a_passing_hiccup_but_shows_one_that_lasted_a_day_and_never_a_removed_bank(client):
    now = datetime.utcnow()
    db = SessionLocal()
    try:
        _bank(db, "blip", name="Blip", status="error", health="delayed", error_code="INSTITUTION_DOWN", failure_count=1, first_failed_at=now - timedelta(hours=2))
        _bank(db, "long", name="Long", status="error", health="delayed", error_code="INSTITUTION_DOWN", failure_count=9, first_failed_at=now - timedelta(hours=30))
        _bank(db, "gone", name="Gone", status="disconnected", health="healthy")
        _bank(db, "soon", name="Soon", status="active", health="expiring", consent_expires_at=now + timedelta(days=5))
        db.commit()
    finally:
        db.close()
    names = sorted(p["name"] for p in _overview(client)["attention"]["plaid_problems"])
    assert names == ["Long", "Soon"]


def test_cash_flow_counts_a_spread_expense_by_the_months_it_covers(client):
    acct = _account(client)
    today = date.today()
    first = today.replace(day=1)
    paid = _txn(client, acct["id"], first - timedelta(days=200), -600.0)     # paid before the six-month window
    resp = client.put(f"/api/spreads/{paid['id']}", json={"start_month": first.strftime("%Y-%m"), "months": 6})
    assert resp.status_code == 200, resp.text
    flow = _overview(client)["cash_flow"]
    assert flow["months"][-1]["expense"] == 100.0
    assert flow["avg_monthly_spend"] == round(100.0 / 3, 2)
    summary = client.get("/api/expenses/summary",
                         params={"start": first.isoformat(), "end": today.isoformat()}).json()
    assert summary["total_expense"] == flow["months"][-1]["expense"]
