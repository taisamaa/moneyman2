"""v0.11.0 goals: a bucket may have a target amount and date, an icon and colour; it reports progress and a pace status; every balance
change is kept as history; and it can be completed, archived and restored. A bucket with none of these behaves exactly as before."""
from datetime import date, datetime, timedelta

import pytest

from models.bucket import BucketModel
from models.bucket_history import BucketHistoryModel
from services import goal_service


def _account(client, name="Checking", balance=1000.0):
    resp = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": balance})
    assert resp.status_code == 201, resp.text
    return resp.json()


def _bucket(client, name="Vacation", pct=20, **extra):
    payload = {"name": name, "is_split_routing": False, "global_weight": 0,
               "allocations": [{"account_name": "Checking", "percentage": pct}], **extra}
    resp = client.post("/api/buckets", json=payload)
    assert resp.status_code == 201, resp.text
    return resp.json()


def _fake(balance, target=None, target_date=None, started_on=None, status="active"):
    return BucketModel(name="g", balance=balance, target_amount=target, target_date=target_date, started_on=started_on, status=status)


def _hist(kind, amount, days_ago, today):
    return BucketHistoryModel(kind=kind, amount=amount, balance_after=0, created_at=datetime.combine(today - timedelta(days=days_ago), datetime.min.time()))


# ---------------------------------------------------------------- pace maths (pure)

TODAY = date(2026, 10, 5)


def test_no_target_means_no_pace():
    info = goal_service.pace_info(_fake(500), [], None, True, TODAY)
    assert info["pace"] == "no_target" and info["progress_pct"] is None and info["needed_per_month"] is None


def test_a_target_without_a_date_reports_progress_but_no_pace():
    info = goal_service.pace_info(_fake(500, target=2000), [], 0, True, TODAY)
    assert info["pace"] == "no_date" and info["progress_pct"] == 25.0 and info["remaining"] == 1500.0
    assert info["needed_per_month"] is None


def test_reaching_the_target_is_complete_even_if_not_marked():
    info = goal_service.pace_info(_fake(2000, target=2000, target_date=date(2027, 1, 1), started_on=date(2026, 1, 1)), [], 0, True, TODAY)
    assert info["pace"] == "complete" and info["progress_pct"] == 100.0 and info["remaining"] == 0.0


def test_a_completed_bucket_is_complete_below_its_target():
    info = goal_service.pace_info(_fake(900, target=2000, status="completed"), [], 0, True, TODAY)
    assert info["pace"] == "complete"


def test_on_the_line_is_on_track_above_it_is_ahead_below_it_is_behind():
    # started 2026-01-01 with nothing, target 12,000 on 2027-01-01: the line passes through 9,106.85 on 2026-10-05
    def pace(balance):
        return goal_service.pace_info(_fake(balance, 12000, date(2027, 1, 1), date(2026, 1, 1)), [], 0, True, TODAY)["pace"]
    expected = goal_service.pace_info(_fake(0, 12000, date(2027, 1, 1), date(2026, 1, 1)), [], 0, True, TODAY)["expected_amount"]
    assert expected == pytest.approx(12000 * 277 / 365, abs=0.01)   # 277 of 365 days have passed
    assert pace(expected) == "on_track"
    assert pace(expected + 1000) == "ahead"
    assert pace(expected - 1000) == "behind"
    # within 5% of the distance (600) either way is still on track
    assert pace(expected + 500) == "on_track" and pace(expected - 500) == "on_track"


def test_pace_starts_from_the_balance_the_bucket_began_with():
    # Began with 5,000 (an opening row): the line runs from 5,000, not from 0, so 5,000 on day one is on track.
    began = date(2026, 10, 5)
    info = goal_service.pace_info(_fake(5000, 10000, date(2027, 10, 5), began), [_hist("opening", 5000, 0, TODAY)], 0, True, TODAY)
    assert info["pace"] == "on_track" and info["expected_amount"] == 5000.0


def test_past_the_target_date_is_past_due_and_needs_the_whole_remainder():
    info = goal_service.pace_info(_fake(500, 2000, date(2026, 9, 1), date(2026, 1, 1)), [], 0, True, TODAY)
    assert info["pace"] == "past_due" and info["needed_per_month"] == 1500.0 and info["months_left"] == 0.0


def test_monthly_amount_needed_is_the_remainder_over_the_months_left():
    info = goal_service.pace_info(_fake(3000, 6000, date(2027, 1, 5), date(2026, 4, 5)), [], 0, True, TODAY)
    # 3,000 over 3 months (92 days / 30.4 = 3.03)
    assert info["needed_per_month"] == pytest.approx(3000 / (92 / 30.4), abs=1.0)


def test_average_saving_ignores_the_starting_balance_and_old_history():
    hist = [_hist("opening", 5000, 120, TODAY), _hist("deposit", 300, 60, TODAY), _hist("deposit", 300, 30, TODAY),
            _hist("payment", -100, 10, TODAY), _hist("deposit", 9999, 200, TODAY)]
    bucket = _fake(5500, 10000, date(2027, 1, 1), date(2026, 1, 1))
    info = goal_service.pace_info(bucket, hist, 0, True, TODAY)
    assert info["avg_monthly"] == pytest.approx((300 + 300 - 100) / 3.0, abs=0.01)


def test_projected_date_uses_the_saving_pace():
    hist = [_hist("deposit", 300, 60, TODAY), _hist("deposit", 300, 30, TODAY), _hist("deposit", 300, 5, TODAY)]
    info = goal_service.pace_info(_fake(900, 2400, date(2028, 1, 1), date(2026, 1, 1)), hist, 0, True, TODAY)
    # 1,500 left at 300 a month (900 over the last 3 months) = 5 months
    assert abs((date.fromisoformat(info["projected_date"]) - (TODAY + timedelta(days=152))).days) <= 3


def test_no_projection_when_nothing_is_being_saved():
    info = goal_service.pace_info(_fake(900, 2400, date(2028, 1, 1), date(2026, 1, 1)), [], 0, True, TODAY)
    assert info["projected_date"] is None


# ---------------------------------------------------------------- API

def test_a_plain_bucket_is_unchanged_and_has_no_goal_fields_set(client):
    _account(client)
    b = _bucket(client)
    assert b["target_amount"] is None and b["target_date"] is None and b["status"] == "active"
    assert b["pace"]["pace"] == "no_target"
    assert b["started_on"] == date.today().isoformat()


def test_create_a_goal_with_target_date_icon_and_colour(client):
    _account(client)
    b = _bucket(client, target_amount=5000, target_date=(date.today() + timedelta(days=200)).isoformat(), icon="home", color="violet")
    assert b["target_amount"] == 5000 and b["icon"] == "home" and b["color"] == "violet"
    assert b["pace"]["pace"] == "on_track"          # started today with nothing: on the line
    assert b["pace"]["needed_per_month"] > 0


def test_a_target_must_be_positive(client):
    _account(client)
    resp = client.post("/api/buckets", json={"name": "Bad", "is_split_routing": False, "global_weight": 0, "target_amount": 0,
                                             "allocations": [{"account_name": "Checking", "percentage": 5}]})
    assert resp.status_code == 422


def test_goal_fields_can_be_changed_and_cleared(client):
    _account(client)
    b = _bucket(client, target_amount=5000)
    resp = client.put(f"/api/buckets/{b['id']}", json={"allocations": [{"account_name": "Checking", "percentage": 20}],
                                                       "target_amount": 8000, "icon": "plane", "color": "green"})
    assert resp.status_code == 200
    assert resp.json()["target_amount"] == 8000 and resp.json()["icon"] == "plane"
    cleared = client.put(f"/api/buckets/{b['id']}", json={"allocations": [{"account_name": "Checking", "percentage": 20}],
                                                          "target_amount": None}).json()
    assert cleared["target_amount"] is None and cleared["pace"]["pace"] == "no_target"
    assert cleared["icon"] == "plane"   # untouched: only fields that were sent change


def test_an_unknown_status_is_rejected(client):
    _account(client)
    b = _bucket(client)
    resp = client.put(f"/api/buckets/{b['id']}", json={"allocations": [{"account_name": "Checking", "percentage": 20}], "status": "done"})
    assert resp.status_code == 422


def test_complete_archive_and_restore(client):
    _account(client)
    b = _bucket(client, target_amount=1000)
    body = {"allocations": [{"account_name": "Checking", "percentage": 20}]}
    done = client.put(f"/api/buckets/{b['id']}", json={**body, "status": "completed"}).json()
    assert done["status"] == "completed" and done["completed_at"] == date.today().isoformat() and done["pace"]["pace"] == "complete"
    back = client.put(f"/api/buckets/{b['id']}", json={**body, "status": "active"}).json()
    assert back["status"] == "active" and back["completed_at"] is None
    arch = client.put(f"/api/buckets/{b['id']}", json={**body, "status": "archived"}).json()
    assert arch["status"] == "archived"


def test_a_completed_goal_stops_receiving_deposits(client):
    acct = _account(client, balance=0)
    done = _bucket(client, "Done", 30)
    live = _bucket(client, "Live", 30)
    client.put(f"/api/buckets/{done['id']}", json={"allocations": [{"account_name": "Checking", "percentage": 30}], "status": "completed"})
    assert client.post(f"/api/accounts/{acct['id']}/deposit", json={"amount": 1000}).status_code == 200
    by_name = {x["name"]: x for x in client.get("/api/buckets").json()}
    assert by_name["Done"]["balance"] == 0 and by_name["Live"]["balance"] == 300


def test_restoring_a_goal_resumes_deposits(client):
    acct = _account(client, balance=0)
    b = _bucket(client, "Back", 50)
    body = {"allocations": [{"account_name": "Checking", "percentage": 50}]}
    client.put(f"/api/buckets/{b['id']}", json={**body, "status": "archived"})
    client.post(f"/api/accounts/{acct['id']}/deposit", json={"amount": 100})
    client.put(f"/api/buckets/{b['id']}", json={**body, "status": "active"})
    client.post(f"/api/accounts/{acct['id']}/deposit", json={"amount": 100})
    assert client.get("/api/buckets").json()[0]["balance"] == 50


# ---------------------------------------------------------------- history

def _history(client, bucket_id, **params):
    resp = client.get(f"/api/buckets/{bucket_id}/history", params=params)
    assert resp.status_code == 200, resp.text
    return resp.json()


def test_creating_a_bucket_with_a_starting_balance_records_a_seed_row(client):
    _account(client, balance=1000)
    b = _bucket(client, seeds=[{"account_name": "Checking", "amount": 250}])
    rows = _history(client, b["id"])
    assert [(r["kind"], r["amount"], r["balance_after"]) for r in rows] == [("seed", 250, 250)]


def test_a_bucket_with_no_starting_balance_has_no_history_yet(client):
    _account(client)
    assert _history(client, _bucket(client)["id"]) == []


def test_deposits_payments_and_manual_edits_are_all_recorded_in_order(client):
    acct = _account(client, balance=0)
    b = _bucket(client, "Trip", 50)
    client.post(f"/api/accounts/{acct['id']}/deposit", json={"amount": 1000})        # +500
    client.post(f"/api/buckets/{b['id']}/payments", json={"amount": 120})            # -120
    client.put(f"/api/buckets/{b['id']}", json={"allocations": [{"account_name": "Checking", "percentage": 50}], "balance": 400})  # +140
    rows = list(reversed(_history(client, b["id"])))                                  # oldest first
    assert [(r["kind"], r["amount"], r["balance_after"]) for r in rows] == [
        ("deposit", 500, 500), ("payment", -120, 380), ("manual", 20, 400)]
    assert rows[0]["note"] == "Checking"


def test_a_balance_update_that_changes_nothing_adds_no_row(client):
    acct = _account(client, balance=0)
    b = _bucket(client, "Same", 50)
    client.post(f"/api/accounts/{acct['id']}/deposit", json={"amount": 100})
    client.put(f"/api/buckets/{b['id']}", json={"allocations": [{"account_name": "Checking", "percentage": 50}], "balance": 50})
    assert len(_history(client, b["id"])) == 1


def test_history_limit_returns_the_newest_rows(client):
    acct = _account(client, balance=0)
    b = _bucket(client, "Many", 10)
    for _ in range(4):
        client.post(f"/api/accounts/{acct['id']}/deposit", json={"amount": 100})
    assert len(_history(client, b["id"], limit=2)) == 2


def test_history_of_another_ledgers_bucket_is_a_404(client):
    from ledger_helpers import user_in_new_ledger
    _account(client)
    b = _bucket(client)
    other, _uid, _lid = user_in_new_ledger("outsider_goals")
    assert other.get(f"/api/buckets/{b['id']}/history").status_code == 404


def test_trip_spend_and_its_refund_are_recorded_in_the_linked_buckets_history(client):
    acct = _account(client, "Travel Card", balance=1000)
    bucket = client.post("/api/buckets", json={
        "name": "Travel", "is_split_routing": False, "global_weight": 0,
        "seeds": [{"account_name": "Travel Card", "amount": 500}],
        "allocations": [{"account_name": "Travel Card", "percentage": 10}]}).json()
    trip = client.post("/api/trips", json={"name": "Tokyo", "start_date": "2026-09-01", "end_date": "2026-09-30",
                                           "account_ids": [acct["id"]]}).json()
    cat = next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": "expense"}).json() if c["name"] == "Travel")
    txn = client.post("/api/expenses/transactions", json={"account_id": acct["id"], "date": "2026-09-03", "amount": 120,
                                                          "description": "Flight", "kind": "expense", "category_id": cat}).json()
    assert client.put("/api/expenses/ledger/trip-bucket", json={"bucket_id": bucket["id"]}).status_code == 200
    rows = list(reversed(_history(client, bucket["id"])))
    assert [(r["kind"], r["amount"]) for r in rows] == [("seed", 500), ("trip", -120)]
    assert rows[1]["balance_after"] == 380
    # unlinking gives the money back, and that is in the history too
    assert client.put("/api/expenses/ledger/trip-bucket", json={"bucket_id": None}).status_code == 200
    rows = list(reversed(_history(client, bucket["id"])))
    assert [(r["kind"], r["amount"]) for r in rows] == [("seed", 500), ("trip", -120), ("trip", 120)]
    assert rows[-1]["balance_after"] == 500
