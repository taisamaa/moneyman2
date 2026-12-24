"""v0.11.0 Routing: how each income is split between goals, what that adds up to per month, the issues worth fixing, and applying a fix
(with the previous rules returned so the app can offer Undo). Nothing here moves money."""
from datetime import date, datetime, timedelta

import pytest

from core.database import SessionLocal
from ledger_helpers import ledger_of, user_in_new_ledger
from models.income_source import AccountDepositModel


def _account(client, name="Checking"):
    resp = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": 0})
    assert resp.status_code == 201, resp.text
    return resp.json()


def _source(client, account_id, name="Sam paycheck", monthly=None, **extra):
    body = {"name": name, "account_id": account_id, **extra}
    if monthly is not None:
        body["monthly_amount"] = monthly
    resp = client.post("/api/income-sources", json=body)
    assert resp.status_code == 201, resp.text
    return resp.json()


def _goal(client, name, rules, target=None, months=None, **extra):
    body = {"name": name, "is_split_routing": False, "global_weight": 0, "allocations": rules, **extra}
    if target:
        body["target_amount"] = target
    if months:
        body["target_date"] = (date.today() + timedelta(days=round(months * 30.4))).isoformat()
    resp = client.post("/api/buckets", json=body)
    assert resp.status_code == 201, resp.text
    return resp.json()


def _record_deposits(user_id, account_id, source_id, amounts, days_ago_start=85, spacing=14):
    """Insert deposits into the log directly, oldest first, so the three-month figures are predictable."""
    db = SessionLocal()
    try:
        lid = ledger_of(user_id)
        for i, amount in enumerate(amounts):
            db.add(AccountDepositModel(ledger_id=lid, account_id=account_id, income_source_id=source_id, user_id=user_id, amount=amount,
                                       created_at=datetime.now() - timedelta(days=days_ago_start - i * spacing)))
        db.commit()
    finally:
        db.close()


def _routing(client):
    resp = client.get("/api/routing")
    assert resp.status_code == 200, resp.text
    return resp.json()


def _stream(routing, name):
    return next(s for s in routing["streams"] if s["name"] == name)


# ------------------------------------------------------------------ streams

def test_no_goals_and_no_sources_is_an_empty_routing(client):
    r = _routing(client)
    assert r["streams"] == [] and r["issues"] == [] and r["summary"]["routed_pct"] is None


def test_a_source_with_a_monthly_amount_splits_it_between_goals(client):
    acct = _account(client)
    sam = _source(client, acct["id"], monthly=4000)
    _goal(client, "Emergency", [{"account_name": "Checking", "percentage": 10, "income_source_id": sam["id"]}])
    _goal(client, "House", [{"account_name": "Checking", "percentage": 15, "income_source_id": sam["id"]}])
    s = _stream(_routing(client), "Sam paycheck")
    assert s["base_monthly"] == 4000 and s["base_known"] is True
    assert {r["bucket_name"]: r["monthly"] for r in s["rules"]} == {"Emergency": 400, "House": 600}
    assert s["routed_monthly"] == 1000 and s["left_monthly"] == 3000 and s["routed_pct"] == 25.0 and s["status"] == "ok"


def test_without_a_monthly_amount_the_deposits_of_the_last_90_days_decide(client, test_user_id):
    acct = _account(client)
    sam = _source(client, acct["id"])
    _goal(client, "Emergency", [{"account_name": "Checking", "percentage": 10, "income_source_id": sam["id"]}])
    _record_deposits(test_user_id, acct["id"], sam["id"], [2000] * 6, days_ago_start=89, spacing=15)   # twice a month, 12,000 in all
    s = _stream(_routing(client), "Sam paycheck")
    assert s["base_monthly"] == pytest.approx(4000, rel=0.05) and s["deposits_per_month"] == pytest.approx(2.0, rel=0.05)
    assert s["rules"][0]["monthly"] == pytest.approx(400, rel=0.05)


def test_older_deposits_are_ignored(client, test_user_id):
    acct = _account(client)
    sam = _source(client, acct["id"])
    _goal(client, "G", [{"account_name": "Checking", "percentage": 10, "income_source_id": sam["id"]}])
    _record_deposits(test_user_id, acct["id"], sam["id"], [5000], days_ago_start=200)
    s = _stream(_routing(client), "Sam paycheck")
    assert s["base_known"] is False and s["status"] == "unknown"


def test_with_no_amount_and_no_deposits_a_percentage_has_no_dollar_figure(client):
    acct = _account(client)
    sam = _source(client, acct["id"])
    _goal(client, "G", [{"account_name": "Checking", "percentage": 10, "income_source_id": sam["id"]}])
    s = _stream(_routing(client), "Sam paycheck")
    assert s["base_monthly"] is None and s["rules"][0]["monthly"] is None and s["routed_pct"] is None


def test_a_fixed_amount_counts_once_a_deposit_and_uses_how_often_they_arrive(client, test_user_id):
    acct = _account(client)
    sam = _source(client, acct["id"], monthly=4000)
    _goal(client, "G", [{"account_name": "Checking", "fixed_amount": 150, "income_source_id": sam["id"]}])
    assert _stream(_routing(client), "Sam paycheck")["rules"][0]["monthly"] == 150      # none recorded yet: one a month
    _record_deposits(test_user_id, acct["id"], sam["id"], [2000] * 6, days_ago_start=89, spacing=15)  # twice a month
    assert _stream(_routing(client), "Sam paycheck")["rules"][0]["monthly"] == pytest.approx(300, rel=0.05)


def test_rules_outside_their_dates_do_not_count(client):
    acct = _account(client)
    sam = _source(client, acct["id"], monthly=1000)
    past = (date.today() - timedelta(days=5)).isoformat()
    _goal(client, "Old", [{"account_name": "Checking", "percentage": 50, "end_date": past, "income_source_id": sam["id"]}])
    s = _stream(_routing(client), "Sam paycheck")
    assert s["rules"][0]["active"] is False and s["routed_monthly"] == 0


def test_rules_with_no_source_form_their_own_stream_per_account(client, test_user_id):
    acct = _account(client)
    _goal(client, "Any", [{"account_name": "Checking", "percentage": 10}])
    r = _routing(client)
    s = _stream(r, "Every deposit into Checking")
    assert s["source_id"] is None and s["rules"][0]["bucket_name"] == "Any"


def test_a_source_stream_lists_the_no_source_rules_it_inherits_and_counts_them(client):
    acct = _account(client)
    sam = _source(client, acct["id"], monthly=1000)
    _goal(client, "Tied", [{"account_name": "Checking", "percentage": 10, "income_source_id": sam["id"]}])
    _goal(client, "Any", [{"account_name": "Checking", "percentage": 20}])
    s = _stream(_routing(client), "Sam paycheck")
    assert [r["bucket_name"] for r in s["rules"]] == ["Tied"] and [r["bucket_name"] for r in s["inherited_rules"]] == ["Any"]
    assert s["routed_monthly"] == 300 and s["routed_pct"] == 30.0


def test_an_account_with_named_incomes_has_no_extra_every_deposit_stream_and_nothing_is_counted_twice(client, test_user_id):
    # Found on a device: Acme $5,200 + Side gig $900 + "Every deposit into Checking" showed $11,750 a month of income,
    # and the no-source goal's share was added once per stream.
    acct = _account(client)
    sam = _source(client, acct["id"], monthly=5200)
    gig = _source(client, acct["id"], name="Side gig", monthly=900)
    _goal(client, "Any", [{"account_name": "Checking", "percentage": 10}])
    _goal(client, "Tied", [{"account_name": "Checking", "percentage": 20, "income_source_id": sam["id"]}])
    r = _routing(client)
    assert [s["name"] for s in r["streams"]] == ["Sam paycheck", "Side gig"]
    assert r["summary"]["base_monthly"] == 6100
    assert r["summary"]["routed_monthly"] == 1040 + 520 + 90          # Tied 20% of 5,200 + Any 10% of 5,200 and of 900
    assert r["summary"]["routed_pct"] == pytest.approx(27.0, abs=0.1)


def test_archived_goals_are_not_part_of_routing(client):
    acct = _account(client)
    sam = _source(client, acct["id"], monthly=1000)
    b = _goal(client, "Gone", [{"account_name": "Checking", "percentage": 10, "income_source_id": sam["id"]}])
    client.put(f"/api/buckets/{b['id']}", json={"allocations": [{"account_name": "Checking", "percentage": 10, "income_source_id": sam["id"]}],
                                                "status": "archived"})
    assert _stream(_routing(client), "Sam paycheck")["rules"] == []


def test_the_status_says_when_an_income_is_nearly_fully_routed(client):
    acct = _account(client)
    sam = _source(client, acct["id"], monthly=1000)
    _goal(client, "A", [{"account_name": "Checking", "percentage": 96, "income_source_id": sam["id"]}])
    assert _stream(_routing(client), "Sam paycheck")["status"] == "full"


def test_fixed_amounts_larger_than_the_income_make_it_over_committed(client):
    acct = _account(client)
    sam = _source(client, acct["id"], monthly=500)
    _goal(client, "A", [{"account_name": "Checking", "fixed_amount": 400, "income_source_id": sam["id"]}])
    _goal(client, "B", [{"account_name": "Checking", "fixed_amount": 300, "income_source_id": sam["id"]}])
    r = _routing(client)
    assert _stream(r, "Sam paycheck")["status"] == "over"
    assert any(i["type"] == "over" and "Sam paycheck" in i["title"] for i in r["issues"])


def test_the_summary_adds_up_every_income(client):
    acct = _account(client)
    a, b = _source(client, acct["id"], "A", monthly=1000), _source(client, acct["id"], "B", monthly=3000)
    _goal(client, "G", [{"account_name": "Checking", "percentage": 10, "income_source_id": a["id"]},
                        {"account_name": "Checking", "percentage": 20, "income_source_id": b["id"]}])
    assert _routing(client)["summary"] == {"base_monthly": 4000, "routed_monthly": 700, "routed_pct": 17.5}


# ------------------------------------------------------------------ issues

def test_a_goal_with_no_rules_is_flagged(client):
    acct = _account(client)
    sam = _source(client, acct["id"], monthly=1000)
    g = _goal(client, "Orphan", [{"account_name": "Checking", "percentage": 5, "income_source_id": sam["id"]}])
    client.put(f"/api/buckets/{g['id']}", json={"allocations": [{"account_name": "Checking", "percentage": 5,
                                                                 "income_source_id": sam["id"], "end_date": "2020-01-01"}]})
    issues = _routing(client)["issues"]
    assert [i["type"] for i in issues] == ["no_source"] and "Orphan" in issues[0]["title"]


def test_a_goal_short_of_its_pace_is_flagged_with_the_gap(client):
    acct = _account(client)
    sam = _source(client, acct["id"], monthly=4000)
    _goal(client, "House", [{"account_name": "Checking", "percentage": 10, "income_source_id": sam["id"]}], target=24000, months=12)
    issues = _routing(client)["issues"]
    short = next(i for i in issues if i["type"] == "short")
    # needs about 24,000 / 12 = 2,000 a month; the rule sends 400
    assert 1590 <= short["gap"] <= 1610 and short["options"]


def test_a_goal_covered_by_its_sources_is_not_flagged(client):
    acct = _account(client)
    sam = _source(client, acct["id"], monthly=4000)
    _goal(client, "House", [{"account_name": "Checking", "percentage": 60, "income_source_id": sam["id"]}], target=24000, months=12)
    assert [i for i in _routing(client)["issues"] if i["type"] == "short"] == []


def test_goals_without_a_target_date_are_never_flagged_as_short(client):
    acct = _account(client)
    sam = _source(client, acct["id"], monthly=4000)
    _goal(client, "A", [{"account_name": "Checking", "percentage": 1, "income_source_id": sam["id"]}], target=24000)
    _goal(client, "B", [{"account_name": "Checking", "percentage": 1, "income_source_id": sam["id"]}])
    assert _routing(client)["issues"] == []


def test_a_goal_whose_amounts_are_unknown_is_not_flagged_as_short(client):
    acct = _account(client)
    sam = _source(client, acct["id"])   # no monthly amount, no deposits: the percentage has no dollar figure
    _goal(client, "House", [{"account_name": "Checking", "percentage": 10, "income_source_id": sam["id"]}], target=24000, months=12)
    assert _routing(client)["issues"] == []


# ------------------------------------------------------------------ fix options

def _short_house(client, pct=10, monthly=4000, **extra):
    acct = _account(client)
    sam = _source(client, acct["id"], monthly=monthly)
    g = _goal(client, "House", [{"account_name": "Checking", "percentage": pct, "income_source_id": sam["id"]}], target=24000, months=12)
    return acct, sam, g


def test_the_best_fix_raises_the_percentage_of_a_rule_the_goal_already_has(client):
    _acct, sam, g = _short_house(client)
    short = next(i for i in _routing(client)["issues"] if i["type"] == "short")
    top = short["options"][0]
    assert top["kind"] == "raise" and top["value_kind"] == "%" and top["from_value"] == 10
    assert top["to_value"] == 10 + 40 and top["monthly_gain"] == pytest.approx(1600, rel=0.01)
    assert "Raise Sam paycheck from 10% to 50%" == top["title"]


def test_a_fixed_amount_rule_is_raised_per_deposit(client, test_user_id):
    acct = _account(client)
    sam = _source(client, acct["id"], monthly=4000)
    _record_deposits(test_user_id, acct["id"], sam["id"], [2000] * 6)
    _goal(client, "House", [{"account_name": "Checking", "fixed_amount": 100, "income_source_id": sam["id"]}], target=24000, months=12)
    top = next(i for i in _routing(client)["issues"] if i["type"] == "short")["options"][0]
    assert top["kind"] == "raise" and top["value_kind"] == "$" and top["from_value"] == 100 and top["to_value"] > 100


def test_another_income_with_room_is_offered_as_a_new_rule(client):
    acct = _account(client)
    sam, priya = _source(client, acct["id"], "Sam", monthly=500), _source(client, acct["id"], "Priya", monthly=4000)
    _goal(client, "House", [{"account_name": "Checking", "percentage": 10, "income_source_id": sam["id"]}], target=24000, months=12)
    short = next(i for i in _routing(client)["issues"] if i["type"] == "short")
    kinds = [(o["kind"], o["source_id"]) for o in short["options"]]
    assert ("new", priya["id"]) in kinds
    assert ("raise", sam["id"]) not in kinds          # Sam does not have enough left to cover the gap


def test_an_income_without_enough_room_is_not_offered(client):
    _short_house(client, pct=95, monthly=1000)          # only 50 a month left in the only income
    assert next(i for i in _routing(client)["issues"] if i["type"] == "short")["options"] == []


def test_raise_options_come_before_new_rule_options(client):
    acct = _account(client)
    sam, priya = _source(client, acct["id"], "Sam", monthly=4000), _source(client, acct["id"], "Priya", monthly=4000)
    _goal(client, "House", [{"account_name": "Checking", "percentage": 10, "income_source_id": sam["id"]}], target=24000, months=12)
    opts = next(i for i in _routing(client)["issues"] if i["type"] == "short")["options"]
    assert [o["kind"] for o in opts] == ["raise", "new"]


# ------------------------------------------------------------------ applying a fix

def test_applying_a_fix_raises_the_rule_and_the_goal_is_no_longer_short(client):
    _acct, sam, g = _short_house(client)
    resp = client.post("/api/routing/fix", json={"bucket_id": g["id"]})
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body["applied"]["to_value"] == 50 and body["bucket"]["allocations"][0]["percentage"] == 50
    assert body["undo"][0]["percentage"] == 10 and body["undo"][0]["income_source_id"] == sam["id"]
    assert [i for i in _routing(client)["issues"] if i["type"] == "short"] == []


def test_the_undo_payload_restores_the_previous_rules(client):
    _acct, sam, g = _short_house(client)
    undo = client.post("/api/routing/fix", json={"bucket_id": g["id"]}).json()["undo"]
    restored = client.put(f"/api/buckets/{g['id']}", json={"allocations": undo})
    assert restored.status_code == 200 and restored.json()["allocations"][0]["percentage"] == 10
    assert any(i["type"] == "short" for i in _routing(client)["issues"])


def test_applying_the_second_option_starts_a_new_rule(client):
    acct = _account(client)
    sam, priya = _source(client, acct["id"], "Sam", monthly=4000), _source(client, acct["id"], "Priya", monthly=4000)
    g = _goal(client, "House", [{"account_name": "Checking", "percentage": 10, "income_source_id": sam["id"]}], target=24000, months=12)
    body = client.post("/api/routing/fix", json={"bucket_id": g["id"], "option_index": 1}).json()
    assert body["applied"]["kind"] == "new"
    assert sorted((a["income_source_name"], a["percentage"]) for a in body["bucket"]["allocations"]) == [("Priya", 40), ("Sam", 10)]


def test_a_fix_for_a_goal_that_is_not_short_is_refused(client):
    acct = _account(client)
    sam = _source(client, acct["id"], monthly=4000)
    g = _goal(client, "Fine", [{"account_name": "Checking", "percentage": 60, "income_source_id": sam["id"]}], target=24000, months=12)
    resp = client.post("/api/routing/fix", json={"bucket_id": g["id"]})
    assert resp.status_code == 400 and "nothing to fix" in resp.json()["detail"]


def test_an_option_index_that_does_not_exist_is_refused(client):
    _acct, _sam, g = _short_house(client)
    assert client.post("/api/routing/fix", json={"bucket_id": g["id"], "option_index": 7}).status_code == 400


def test_a_fix_never_pushes_an_income_past_100_percent(client):
    acct = _account(client)
    sam = _source(client, acct["id"], monthly=4000)
    _goal(client, "Other", [{"account_name": "Checking", "percentage": 55, "income_source_id": sam["id"]}])
    g = _goal(client, "House", [{"account_name": "Checking", "percentage": 5, "income_source_id": sam["id"]}], target=24000, months=12)
    short = next(i for i in _routing(client)["issues"] if i["type"] == "short")
    assert all(o["to_value"] <= 45 for o in short["options"] if o["kind"] == "raise")      # 100 - 55 = 45 at most for this goal


def test_a_fix_for_another_ledgers_goal_is_a_404(client):
    _acct, _sam, g = _short_house(client)
    other, _uid, _lid = user_in_new_ledger("routing_outsider")
    assert other.post("/api/routing/fix", json={"bucket_id": g["id"]}).status_code == 404
    assert other.get("/api/routing").json()["streams"] == []
