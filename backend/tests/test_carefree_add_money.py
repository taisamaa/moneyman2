"""Money added to a Carefree fund from an income stream, and the fund as an expense of its own in the monthly budget (v0.16.0).

features/carefree_fund.md R15-R22."""
from datetime import date

import pytest

from core import clock
from core.database import SessionLocal
from ledger_helpers import user_in_new_ledger
from models.carefree import CarefreeFundModel

TODAY = clock.today()
THIS = TODAY.replace(day=1)
LAST = date(THIS.year - (THIS.month == 1), (THIS.month - 2) % 12 + 1, 1)


def _acct(client, name="Add Checking"):
    r = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": 0})
    assert r.status_code == 201, r.text
    return r.json()["id"]


def _cat(client, name, kind="expense"):
    return next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": kind}).json() if c["name"] == name)


def _txn(client, account_id, amount, kind="expense", day=None, category=None, **extra):
    body = {"account_id": account_id, "date": (day or TODAY).isoformat(), "amount": amount, "description": "t", "kind": kind, **extra}
    if category:
        body["category_id"] = _cat(client, category, kind)
    r = client.post("/api/expenses/transactions", json=body)
    assert r.status_code == 201, r.text
    return r.json()


def _fund(client, name="Fun", amount=200):
    r = client.post("/api/carefree/funds", json={"name": name, "monthly_amount": amount})
    assert r.status_code == 201, r.text
    return r.json()


def _stream(client, account_id, name="Bonus", **extra):
    r = client.post("/api/income-sources", json={"name": name, "account_id": account_id, **extra})
    assert r.status_code == 201, r.text
    return r.json()


def _add(client, fund_id, source_id, **body):
    return client.post(f"/api/carefree/funds/{fund_id}/additions", json={"income_source_id": source_id, **body})


def _stream_row(client, kind, id_):
    return next(s for s in client.get("/api/carefree/streams").json() if s["kind"] == kind and s["id"] == id_)


def _snap(client, month=THIS):
    r = client.get("/api/expenses/budgets/snapshot", params={"month": month.strftime("%Y-%m")})
    assert r.status_code == 200, r.text
    return r.json()


@pytest.fixture()
def world(client):
    a = _acct(client)
    src = _stream(client, a)
    _txn(client, a, 4000, kind="income")
    return a, src


# ---- adding money ------------------------------------------------------------------------------------------------------------

def test_adding_dollars_raises_the_balance_and_uses_up_the_stream(client, world):
    a, src = world
    fund = _fund(client)
    assert fund["balance"] == 200 and fund["extra_added"] == 0
    r = _add(client, fund["id"], src["id"], amount=300, note="Annual bonus")
    assert r.status_code == 201, r.text
    row = r.json()
    assert row["amount"] == 300 and row["percent"] is None and row["source_name"] == "Bonus" and row["note"] == "Annual bonus"
    d = client.get(f"/api/carefree/funds/{fund['id']}").json()
    assert d["balance"] == 500 and d["extra_added"] == 300 and d["topped_up"] == 200 and d["additions_count"] == 1
    stream = _stream_row(client, "source", src["id"])
    assert stream["deposits"] == 4000 and stream["set_aside"] == 300 and stream["available"] == 3700


def test_a_percentage_is_taken_from_the_months_deposits(client, world):
    a, src = world
    fund = _fund(client)
    row = _add(client, fund["id"], src["id"], percent=10).json()
    assert row["amount"] == 400 and row["percent"] == 10


def test_either_dollars_or_a_percentage_but_not_both_or_neither(client, world):
    a, src = world
    fund = _fund(client)
    assert _add(client, fund["id"], src["id"]).status_code == 400
    assert _add(client, fund["id"], src["id"], amount=5, percent=5).status_code == 400
    for bad in ({"amount": 0}, {"amount": -5}, {"percent": 0}, {"percent": 101}):
        assert _add(client, fund["id"], src["id"], **bad).status_code == 400


def test_several_funds_share_a_stream_until_it_runs_out(client, world):
    a, src = world
    fun, eat = _fund(client, "Fun"), _fund(client, "Eating out", 100)
    assert _add(client, fun["id"], src["id"], amount=3000).status_code == 201
    assert _add(client, eat["id"], src["id"], amount=900).status_code == 201
    r = _add(client, eat["id"], src["id"], amount=200)
    assert r.status_code == 400 and "$100.00 left" in r.json()["detail"]
    assert _add(client, eat["id"], src["id"], amount=100).status_code == 201       # exactly what is left
    assert _add(client, fun["id"], src["id"], percent=1).status_code == 400        # 1% of 4000 = 40, and nothing is left


def test_a_stream_with_no_deposits_this_month_has_nothing_to_set_aside(client):
    a = _acct(client)
    src = _stream(client, a, "Side gig")
    fund = _fund(client)
    r = _add(client, fund["id"], src["id"], amount=10)
    assert r.status_code == 400 and "no deposits" in r.json()["detail"]


def test_a_stream_with_an_income_category_only_counts_that_category(client):
    a = _acct(client)
    src = _stream(client, a, "Paycheck stream", income_category_id=_cat(client, "Paycheck", "income"))
    _txn(client, a, 1000, kind="income", category="Paycheck")
    _txn(client, a, 500, kind="income", category="Bonus")
    fund = _fund(client)
    assert _add(client, fund["id"], src["id"], amount=1200).status_code == 400
    assert _add(client, fund["id"], src["id"], amount=1000).status_code == 201


def test_deleting_or_editing_an_addition_changes_the_balance_and_frees_the_stream(client, world):
    a, src = world
    fund = _fund(client)
    row = _add(client, fund["id"], src["id"], amount=300).json()
    edited = client.put(f"/api/carefree/funds/{fund['id']}/additions/{row['id']}", json={"amount": 500}).json()
    assert edited["amount"] == 500
    assert client.get(f"/api/carefree/funds/{fund['id']}").json()["balance"] == 700
    assert client.put(f"/api/carefree/funds/{fund['id']}/additions/{row['id']}", json={"amount": 99999}).status_code == 400
    assert client.delete(f"/api/carefree/funds/{fund['id']}/additions/{row['id']}").status_code == 204
    assert client.get(f"/api/carefree/funds/{fund['id']}").json()["balance"] == 200
    assert client.get(f"/api/carefree/funds/{fund['id']}/additions").json() == []
    assert _stream_row(client, "source", src["id"])["available"] == 4000


def test_the_history_lists_additions_newest_first_and_survives_a_deleted_stream(client, world):
    a, src = world
    fund = _fund(client)
    _add(client, fund["id"], src["id"], amount=10, note="first")
    _add(client, fund["id"], src["id"], amount=20, note="second")
    rows = client.get(f"/api/carefree/funds/{fund['id']}/additions").json()
    assert [r["note"] for r in rows] == ["second", "first"]
    assert client.delete(f"/api/income-sources/{src['id']}").status_code in (200, 204)
    rows = client.get(f"/api/carefree/funds/{fund['id']}/additions").json()
    assert [r["source_name"] for r in rows] == ["Bonus", "Bonus"] and rows[0]["income_source_id"] is None
    assert client.get(f"/api/carefree/funds/{fund['id']}").json()["extra_added"] == 30


def test_a_future_month_a_nonsense_month_and_a_month_far_back_are_refused(client, world):
    a, src = world
    fund = _fund(client)
    future = date(THIS.year + (THIS.month == 12), THIS.month % 12 + 1, 1)
    assert _add(client, fund["id"], src["id"], amount=10, month=future.strftime("%Y-%m")).status_code == 400
    assert _add(client, fund["id"], src["id"], amount=10, month="nonsense").status_code == 400
    r = _add(client, fund["id"], src["id"], amount=10, month="1990-01")
    assert r.status_code == 400 and "too far back" in r.json()["detail"]


def test_another_ledgers_stream_or_fund_is_refused(client, world):
    a, src = world
    fund = _fund(client)
    other, _uid, _lid = user_in_new_ledger("add_money_outsider")
    assert other.post(f"/api/carefree/funds/{fund['id']}/additions", json={"income_source_id": src["id"], "amount": 1}).status_code == 404
    mine = _fund(other, "Mine")
    assert other.post(f"/api/carefree/funds/{mine['id']}/additions", json={"income_source_id": src["id"], "amount": 1}).status_code == 404
    theirs = other.get("/api/carefree/streams").json()
    assert not any(st["kind"] == "source" for st in theirs) and not any(st["deposits"] for st in theirs)    # none of my streams, no money of mine


# ---- the monthly budget ------------------------------------------------------------------------------------------------------

def test_money_set_aside_is_a_carefree_expense_in_the_monthly_budget(client, world):
    a, src = world
    fund = _fund(client, "Fun", 200)
    before = _snap(client)
    assert before["carefree"]["actual"] == 200 and before["totals"]["net_saved"] == 3800
    _add(client, fund["id"], src["id"], amount=300)
    snap = _snap(client)
    assert snap["carefree"]["actual"] == 500
    assert snap["carefree"]["funds"][0]["name"] == "Fun" and snap["carefree"]["funds"][0]["extra"] == 300 and snap["carefree"]["funds"][0]["monthly"] == 200
    assert snap["totals"]["actual"] == 500 and snap["totals"]["net_saved"] == 3500


def test_spending_paid_from_a_fund_leaves_its_category_and_is_not_counted_twice(client, world):
    a, src = world
    _fund(client, "Fun", 200)
    plain = _txn(client, a, 50, category="Groceries")
    tagged = _txn(client, a, 40, category="Groceries", carefree=True)
    assert tagged["carefree"] is True
    snap = _snap(client)
    assert snap["unbudgeted"]["actual"] == 50                      # only the untagged $50 is in a category
    assert snap["carefree"]["actual"] == 200                       # $40 comes out of what was set aside, not on top of it
    assert snap["totals"]["actual"] == 250 and snap["totals"]["net_saved"] == 3750
    progress = client.get("/api/expenses/budgets").json()
    assert progress["total_spent"] == 250 and progress["carefree"]["actual"] == 200
    assert plain["carefree"] is False


def test_spending_beyond_what_was_set_aside_is_charged_and_falls_away_as_it_is_recouped(client, world):
    a, src = world
    fund = _fund(client, "Fun", 200)
    _txn(client, a, 260, category="Groceries", carefree=True)
    snap = _snap(client)
    assert snap["carefree"]["actual"] == 260                       # $200 set aside plus the $60 it did not cover
    assert snap["carefree"]["funds"][0]["overspent"] == 60
    assert snap["totals"]["net_saved"] == 4000 - 260
    # money added now covers the overspend: nothing more is charged for the part that only repays it
    _add(client, fund["id"], src["id"], amount=100)
    snap = _snap(client)
    assert snap["carefree"]["funds"][0]["overspent"] == 0
    assert snap["carefree"]["actual"] == 300                       # set aside 300 in all; spending 260 is inside it
    assert snap["totals"]["net_saved"] == 3700


def test_earlier_months_keep_the_figures_they_always_had(client, world):
    a, src = world
    _fund(client, "Fun", 200)
    last = _txn(client, a, 70, category="Groceries", day=LAST, carefree=True)    # before the fund counted in the budget
    snap = _snap(client, LAST)
    assert snap["carefree"]["actual"] == 0
    assert snap["unbudgeted"]["actual"] == 70                      # still counted in its category, as before
    assert last["carefree"] is True


def test_a_fund_that_counts_from_a_later_month_is_not_charged_before_it(client, world):
    a, src = world
    fund = _fund(client, "Fun", 200)
    db = SessionLocal()
    try:
        f = db.query(CarefreeFundModel).filter(CarefreeFundModel.id == fund["id"]).one()
        f.budget_from = date(THIS.year + (THIS.month == 12), THIS.month % 12 + 1, 1)
        db.commit()
    finally:
        db.close()
    assert _snap(client)["carefree"]["actual"] == 0


def test_the_money_map_shows_carefree_as_a_bar_and_a_slice_and_the_slices_still_add_up(client, world):
    a, src = world
    fund = _fund(client, "Fun", 200)
    _add(client, fund["id"], src["id"], amount=300)
    _txn(client, a, 100, category="Groceries")
    r = client.get("/api/moneymap", params={"period": "month"})
    assert r.status_code == 200, r.text
    mm = r.json()
    layers = {layer["id"]: layer["amount"] for layer in mm["layers"]}
    assert layers["carefree"] == 500
    assert round(sum(layers.values()), 2) == round(mm["money_in"]["total"], 2) == 4000
    assert layers["left"] == 3400 and mm["spent"] == 600
    names = [c["name"] for g in mm["bars"]["groups"] for c in g["categories"]]
    assert "Carefree" in names


def test_two_funds_add_up_in_one_carefree_line(client, world):
    a, src = world
    fun, eat = _fund(client, "Fun", 200), _fund(client, "Eating out", 100)
    _add(client, eat["id"], src["id"], amount=50)
    snap = _snap(client)
    assert snap["carefree"]["actual"] == 350
    assert {f["name"]: f["charge"] for f in snap["carefree"]["funds"]} == {"Fun": 200, "Eating out": 150}


def test_the_year_view_adds_the_months(client, world):
    a, src = world
    _fund(client, "Fun", 200)
    r = client.get("/api/expenses/budgets/snapshot", params={"month": THIS.strftime("%Y-%m"), "view": "year"})
    assert r.status_code == 200 and r.json()["carefree"]["actual"] == 200


# ---- income categories as streams (they work for accounts that sync from a bank) ----------------------------------------------------

def test_an_income_category_with_deposits_is_a_stream_without_setting_anything_up(client):
    a = _acct(client)
    _txn(client, a, 3000, kind="income", category="Paycheck")
    _txn(client, a, 300, kind="income", category="Bonus")
    streams = {s["name"]: s for s in client.get("/api/carefree/streams").json()}
    assert streams["Paycheck"]["kind"] == "category" and streams["Paycheck"]["deposits"] == 3000
    assert streams["Bonus"]["available"] == 300
    assert streams["Side Income"]["deposits"] == 0 and streams["Side Income"]["available"] == 0    # every income stream is listed, even with nothing this month
    fund = _fund(client)
    bonus = _cat(client, "Bonus", "income")
    row = client.post(f"/api/carefree/funds/{fund['id']}/additions", json={"income_category_id": bonus, "amount": 300, "note": "Annual bonus"}).json()
    assert row["source_name"] == "Bonus" and row["income_category_id"] == bonus and row["income_source_id"] is None
    assert client.get(f"/api/carefree/funds/{fund['id']}").json()["balance"] == 500
    assert _stream_row(client, "category", bonus)["available"] == 0
    r = client.post(f"/api/carefree/funds/{fund['id']}/additions", json={"income_category_id": bonus, "amount": 1})
    assert r.status_code == 400 and "$0.00 left" in r.json()["detail"]
    assert _snap(client)["carefree"]["actual"] == 500


def test_a_category_that_belongs_to_an_income_source_is_not_offered_twice(client):
    a = _acct(client)
    _stream(client, a, "Acme paycheck", income_category_id=_cat(client, "Paycheck", "income"))
    _txn(client, a, 3000, kind="income", category="Paycheck")
    names = [(s["kind"], s["name"]) for s in client.get("/api/carefree/streams").json()]
    assert ("source", "Acme paycheck") in names and ("category", "Paycheck") not in names


def test_a_stream_is_either_a_source_or_a_category_not_both_nor_neither(client, world):
    a, src = world
    fund = _fund(client)
    bonus = _cat(client, "Bonus", "income")
    url = f"/api/carefree/funds/{fund['id']}/additions"
    assert client.post(url, json={"amount": 5}).status_code == 400
    assert client.post(url, json={"income_source_id": src["id"], "income_category_id": bonus, "amount": 5}).status_code == 400
    assert client.post(url, json={"income_category_id": _cat(client, "Groceries"), "amount": 5}).status_code == 404   # an expense category


def test_another_ledgers_category_is_refused(client):
    a = _acct(client)
    _txn(client, a, 300, kind="income", category="Bonus")
    fund = _fund(client)
    other, _uid, _lid = user_in_new_ledger("add_money_cat_outsider")
    mine = _fund(other, "Mine")
    r = other.post(f"/api/carefree/funds/{mine['id']}/additions", json={"income_category_id": _cat(client, "Bonus", "income"), "amount": 1})
    assert r.status_code == 404
    assert fund["id"] != mine["id"]


# ---- income from an earlier month (v0.16.2) --------------------------------------------------------------------------------------------

def _last_world(client):
    """Last month's bonus, and this month's pay, on one hand-entered account with a Bonus source."""
    a = _acct(client, "Earlier Checking")
    src = _stream(client, a, "Bonus")
    _txn(client, a, 1000, kind="income", day=LAST)
    _txn(client, a, 4000, kind="income")
    return a, src


def test_the_stream_list_can_be_asked_for_an_earlier_month(client):
    a, src = _last_world(client)
    this_month = _stream_row(client, "source", src["id"])
    assert this_month["deposits"] == 4000
    earlier = next(s for s in client.get("/api/carefree/streams", params={"month": LAST.strftime("%Y-%m")}).json() if s["id"] == src["id"])
    assert earlier["deposits"] == 1000 and earlier["available"] == 1000 and earlier["month"] == LAST.isoformat()


def test_money_can_be_taken_from_an_earlier_months_income_and_lands_in_this_months_budget(client):
    a, src = _last_world(client)
    fund = _fund(client, "Fun", 200)
    r = _add(client, fund["id"], src["id"], amount=300, month=LAST.strftime("%Y-%m"), note="Last month's bonus")
    assert r.status_code == 201, r.text
    row = r.json()
    assert row["income_month"] == LAST.isoformat() and row["month"] == THIS.isoformat()
    assert client.get(f"/api/carefree/funds/{fund['id']}").json()["balance"] == 500
    # it used up last month's pool, not this month's
    assert next(s for s in client.get("/api/carefree/streams", params={"month": LAST.strftime("%Y-%m")}).json() if s["id"] == src["id"])["available"] == 700
    assert _stream_row(client, "source", src["id"])["available"] == 4000
    # and it is a Carefree expense in the month it was added; last month's budget is as it was
    assert _snap(client)["carefree"]["funds"][0]["extra"] == 300 and _snap(client)["carefree"]["actual"] == 500
    assert _snap(client, LAST)["carefree"]["actual"] == 0


def test_a_percentage_is_taken_of_the_earlier_months_deposits(client):
    a, src = _last_world(client)
    fund = _fund(client)
    row = _add(client, fund["id"], src["id"], percent=10, month=LAST.strftime("%Y-%m")).json()
    assert row["amount"] == 100 and row["percent"] == 10      # 10% of last month's 1000, not of this month's 4000


def test_an_earlier_months_pool_is_shared_between_funds_and_cannot_be_overdrawn(client):
    a, src = _last_world(client)
    one, two = _fund(client, "One"), _fund(client, "Two")
    month = LAST.strftime("%Y-%m")
    assert _add(client, one["id"], src["id"], amount=800, month=month).status_code == 201
    r = _add(client, two["id"], src["id"], amount=300, month=month)
    assert r.status_code == 400 and "$200.00 left" in r.json()["detail"]
    assert _add(client, two["id"], src["id"], amount=200, month=month).status_code == 201


def test_an_earlier_month_with_no_deposits_has_nothing_to_set_aside(client):
    a, src = _last_world(client)
    fund = _fund(client)
    two_back = date(LAST.year - (LAST.month == 1), (LAST.month - 2) % 12 + 1, 1)
    r = _add(client, fund["id"], src["id"], amount=10, month=two_back.strftime("%Y-%m"))
    assert r.status_code == 400 and "no deposits" in r.json()["detail"]


def test_editing_an_addition_from_an_earlier_month_checks_that_months_pool(client):
    a, src = _last_world(client)
    fund = _fund(client)
    row = _add(client, fund["id"], src["id"], amount=300, month=LAST.strftime("%Y-%m")).json()
    ok = client.put(f"/api/carefree/funds/{fund['id']}/additions/{row['id']}", json={"amount": 1000})
    assert ok.status_code == 200 and ok.json()["amount"] == 1000 and ok.json()["income_month"] == LAST.isoformat()
    assert client.put(f"/api/carefree/funds/{fund['id']}/additions/{row['id']}", json={"amount": 1001}).status_code == 400


def test_an_addition_made_before_v0_16_2_still_reads_as_this_months_income(client, world):
    a, src = world
    fund = _fund(client)
    row = _add(client, fund["id"], src["id"], amount=50).json()
    db = SessionLocal()
    try:
        from models.carefree import CarefreeAdditionModel
        db.query(CarefreeAdditionModel).filter(CarefreeAdditionModel.id == row["id"]).update({"income_month": None})
        db.commit()
    finally:
        db.close()
    assert client.get(f"/api/carefree/funds/{fund['id']}/additions").json()[0]["income_month"] == THIS.isoformat()
    assert _stream_row(client, "source", src["id"])["set_aside"] == 50      # the old row still uses up this month's pool
