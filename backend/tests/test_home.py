"""v0.11.0 Home planner support: the weekly average mortgage rates (fetched from FRED, cached, never invented), the figures the planner
can prefill from the ledger, and saved scenarios (private to the member who saved them). The planner's maths runs in the app."""
import json
from datetime import date, datetime, timedelta, timezone

import pytest

from ledger_helpers import make_user, user_in_new_ledger
from services import mortgage_rate_service as rates

CSV_30 = "observation_date,MORTGAGE30US\n2026-09-17,6.95\n2026-09-24,7.03\n2026-10-01,7.28\n"
CSV_15 = "observation_date,MORTGAGE15US\n2026-09-17,6.26\n2026-09-24,6.42\n2026-10-01,6.60\n"


@pytest.fixture
def fred(monkeypatch):
    """Fake FRED. `calls` records each series asked for; set `fred.fail = True` to simulate being offline."""
    state = type("F", (), {"calls": [], "fail": False, "now": datetime(2026, 10, 5, 12, 0, tzinfo=timezone.utc)})()

    def fake_fetch(series):
        state.calls.append(series)
        if state.fail:
            raise OSError("network is down")
        return {"MORTGAGE30US": CSV_30, "MORTGAGE15US": CSV_15}[series]

    monkeypatch.setattr(rates, "_fetch_csv", fake_fetch)
    monkeypatch.setattr(rates, "_now", lambda: state.now)
    return state


def _rates(client):
    resp = client.get("/api/home/rates")
    assert resp.status_code == 200, resp.text
    return resp.json()


# ------------------------------------------------------------------ rates

def test_parse_latest_takes_the_newest_row_with_a_number():
    assert rates.parse_latest(CSV_30) == ("2026-10-01", 7.28)
    assert rates.parse_latest("observation_date,X\n2026-09-24,7.03\n2026-10-01,.\n") == ("2026-09-24", 7.03)
    assert rates.parse_latest("observation_date,X\n") is None
    assert rates.parse_latest("") is None


def test_rates_come_from_the_survey_with_a_20_year_estimate(client, fred):
    r = _rates(client)
    assert r["rates"] == {"30": 7.28, "15": 6.6, "20": 6.94}
    assert r["as_of"] == "2026-10-01" and r["estimated"] == ["20"] and r["stale"] is False
    assert "Freddie Mac" in r["source"]


def test_rates_are_cached_so_the_survey_is_not_asked_on_every_request(client, fred):
    _rates(client)
    _rates(client)
    _rates(client)
    assert fred.calls == ["MORTGAGE30US", "MORTGAGE15US"]


def test_the_cache_is_refreshed_after_twelve_hours(client, fred):
    _rates(client)
    fred.now += timedelta(hours=13)
    _rates(client)
    assert len(fred.calls) == 4


def test_if_the_survey_cannot_be_reached_the_last_good_rates_are_returned(client, fred):
    _rates(client)
    fred.fail = True
    fred.now += timedelta(hours=13)
    r = _rates(client)
    assert r["rates"]["30"] == 7.28 and r["as_of"] == "2026-10-01"


def test_rates_are_marked_stale_when_we_have_been_offline_for_over_a_week(client, fred):
    _rates(client)
    fred.fail = True
    fred.now += timedelta(days=10)
    assert _rates(client)["stale"] is True


def test_with_no_cache_and_no_network_there_are_no_rates_and_nothing_is_invented(client, fred):
    fred.fail = True
    r = _rates(client)
    assert r["rates"] is None and r["as_of"] is None and r["stale"] is True


def test_a_failed_attempt_is_not_repeated_on_every_request(client, fred):
    fred.fail = True
    _rates(client)
    _rates(client)
    assert fred.calls == ["MORTGAGE30US"]            # one try, then wait an hour
    fred.now += timedelta(hours=2)
    _rates(client)
    assert fred.calls == ["MORTGAGE30US", "MORTGAGE30US"]


def test_it_recovers_once_the_survey_is_reachable_again(client, fred):
    fred.fail = True
    _rates(client)
    fred.fail = False
    fred.now += timedelta(hours=2)
    assert _rates(client)["rates"]["30"] == 7.28


def test_a_garbled_response_is_treated_as_unreachable(client, monkeypatch, fred):
    monkeypatch.setattr(rates, "_fetch_csv", lambda series: "<html>blocked</html>")
    assert _rates(client)["rates"] is None


def test_rates_are_the_same_for_every_ledger(client, fred):
    other, _uid, _lid = user_in_new_ledger("rates_outsider")
    assert _rates(client)["rates"] == other.get("/api/home/rates").json()["rates"]


# ------------------------------------------------------------------ prefill

def _account(client, name="Checking", **extra):
    resp = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": 0, **extra})
    assert resp.status_code == 201, resp.text
    return resp.json()


def _income(client, account_id, day, amount, category):
    cat = next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": "income"}).json() if c["name"] == category)
    resp = client.post("/api/expenses/transactions", json={"account_id": account_id, "date": day.isoformat(), "description": "pay",
                                                           "amount": amount, "kind": "income", "category_id": cat})
    assert resp.status_code == 201, resp.text


def test_prefill_with_nothing_in_the_ledger_has_nothing_to_fill(client):
    p = client.get("/api/home/prefill").json()
    assert p["monthly_take_home"] is None and p["estimated_annual_gross"] is None and p["goals"] == [] and p["suggested_goal_id"] is None


def test_prefill_uses_paycheck_deposits_and_estimates_pay_before_tax(client):
    acct = _account(client)
    today = date.today()
    for days in (10, 40, 70):                                   # 3 paychecks in 90 days: 3 x 3,000 = 9,000, i.e. 3,000 a month
        _income(client, acct["id"], today - timedelta(days=days), 3000, "Paycheck")
    _income(client, acct["id"], today - timedelta(days=5), 9999, "Side Income")      # not counted when Paycheck deposits exist
    p = client.get("/api/home/prefill").json()
    assert p["income_source"] == "Paycheck deposits" and p["monthly_take_home"] == 3000
    assert p["estimated_annual_gross"] == 48000                  # 3,000 x 12 / 0.75


def test_prefill_falls_back_to_all_income_when_there_are_no_paychecks(client):
    acct = _account(client)
    _income(client, acct["id"], date.today() - timedelta(days=3), 900, "Side Income")
    p = client.get("/api/home/prefill").json()
    assert p["income_source"] == "income deposits" and p["monthly_take_home"] == 300


def test_prefill_ignores_income_older_than_90_days(client):
    acct = _account(client)
    _income(client, acct["id"], date.today() - timedelta(days=200), 5000, "Paycheck")
    assert client.get("/api/home/prefill").json()["monthly_take_home"] is None


def test_prefill_lists_active_goals_and_suggests_the_house_one(client):
    _account(client)
    for name in ("Emergency fund", "House down payment", "Laptop"):
        client.post("/api/buckets", json={"name": name, "is_split_routing": False, "global_weight": 0,
                                          "allocations": [{"account_name": "Checking", "percentage": 5 if name == "Laptop" else 10}]})
    goals = client.get("/api/buckets").json()
    house = next(g for g in goals if g["name"] == "House down payment")
    client.put(f"/api/buckets/{next(g for g in goals if g['name'] == 'Laptop')['id']}",
               json={"allocations": [{"account_name": "Checking", "percentage": 5}], "status": "archived"})
    p = client.get("/api/home/prefill").json()
    assert [g["name"] for g in p["goals"]] == ["Emergency fund", "House down payment"]
    assert p["suggested_goal_id"] == house["id"]


def test_prefill_reports_what_is_owed_but_does_not_guess_monthly_payments(client):
    card = client.post("/api/accounts", json={"name": "Visa", "type": "Credit Card", "balance": 0, "is_liability": True}).json()
    client.put(f"/api/accounts/{card['id']}", json={"opening_balance": 1500.0})
    p = client.get("/api/home/prefill").json()
    assert p["liabilities_total"] == 1500 and "monthly_debts" not in p


def test_prefill_is_scoped_to_the_ledger(client):
    acct = _account(client)
    _income(client, acct["id"], date.today() - timedelta(days=3), 3000, "Paycheck")
    other, _uid, _lid = user_in_new_ledger("prefill_outsider")
    assert other.get("/api/home/prefill").json()["monthly_take_home"] is None


# ------------------------------------------------------------------ scenarios

def _scenario(client, name="Starter", **data):
    resp = client.post("/api/home/scenarios", json={"name": name, "data": {"price": 320000, "downPct": 15, **data}})
    assert resp.status_code == 201, resp.text
    return resp.json()


def test_save_list_and_delete_a_scenario(client):
    s = _scenario(client)
    assert s["name"] == "Starter" and s["data"]["price"] == 320000
    assert [x["id"] for x in client.get("/api/home/scenarios").json()] == [s["id"]]
    assert client.delete(f"/api/home/scenarios/{s['id']}").status_code == 200
    assert client.get("/api/home/scenarios").json() == []


def test_a_scenario_needs_a_name(client):
    assert client.post("/api/home/scenarios", json={"name": "", "data": {}}).status_code == 422
    assert client.post("/api/home/scenarios", json={"name": "   ", "data": {}}).status_code == 400


def test_a_member_can_keep_up_to_ten_scenarios(client):
    for i in range(10):
        _scenario(client, f"S{i}")
    over = client.post("/api/home/scenarios", json={"name": "S10", "data": {}})
    assert over.status_code == 400 and "up to 10" in over.json()["detail"]


def test_an_oversized_scenario_is_refused(client):
    big = client.post("/api/home/scenarios", json={"name": "Big", "data": {"blob": "x" * 7000}})
    assert big.status_code == 400 and "too large" in big.json()["detail"]


def test_scenarios_are_private_to_the_member_who_saved_them(client):
    mine = _scenario(client, "Mine")
    mate, _uid = make_user("scenario_mate")                       # same ledger, different member
    assert mate.get("/api/home/scenarios").json() == []
    assert mate.delete(f"/api/home/scenarios/{mine['id']}").status_code == 404
    theirs = mate.post("/api/home/scenarios", json={"name": "Theirs", "data": {}}).json()
    assert [s["name"] for s in client.get("/api/home/scenarios").json()] == ["Mine"]
    assert client.delete(f"/api/home/scenarios/{theirs['id']}").status_code == 404


def test_another_ledger_cannot_delete_my_scenario(client):
    mine = _scenario(client)
    other, _uid, _lid = user_in_new_ledger("scenario_outsider")
    assert other.delete(f"/api/home/scenarios/{mine['id']}").status_code == 404


# ------------------------------------------------------------------ version

def test_the_server_reports_its_release_version(client):
    import main
    body = client.get("/api/version").json()
    import re
    # Not pinned to one release: the three places that carry the version are kept in step by the Flutter test that reads them all
    # (frontend/test/core/app_version_test.dart); here the server only has to report its own, as major.minor.patch.
    assert body["app_version"] == main.APP_VERSION
    assert re.fullmatch(r"\d+\.\d+\.\d+", main.APP_VERSION)
    assert body["api_version"] == "4.0.0"          # the contract is unchanged: this release only adds
