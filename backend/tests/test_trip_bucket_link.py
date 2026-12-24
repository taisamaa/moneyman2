"""Trip spend deducted from a linked bucket (e.g. "Travel"). The deduction is
driven by an idempotent reconcile (services/trip_bucket_service.py), so these
tests hammer every way a trip transaction can change after the fact — edit,
delete, un-tag, re-tag, bulk backfill, unlink, relink — and assert the bucket
always ends up exactly right, never drifting or double-deducting. See
features/trip_bucket_link.md."""
from fastapi.testclient import TestClient

import main
from core import security
from core.database import SessionLocal
from models.user import UserModel
from services.expense_seed_service import seed_expense_categories


def _account(client, name="Travel Card", balance=1000.0):
    resp = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": balance})
    assert resp.status_code == 201, resp.text
    return resp.json()


def _bucket(client, account_name, name="Travel", seed=500.0):
    resp = client.post("/api/buckets", json={
        "name": name, "is_split_routing": False, "global_weight": 0,
        "seeds": [{"account_name": account_name, "amount": seed}],
        "allocations": [{"account_name": account_name, "percentage": 10}],
    })
    assert resp.status_code == 201, resp.text
    return resp.json()


def _trip(client, account_id, start="2026-09-01", end="2026-09-30", name="Tokyo"):
    resp = client.post("/api/trips", json={"name": name, "start_date": start, "end_date": end,
                                           "account_ids": [account_id]})
    assert resp.status_code == 201, resp.text
    return resp.json()["id"]


def _cat(client, name):
    return next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": "expense"}).json() if c["name"] == name)


def _txn(client, account_id, day, amount, category="Travel"):
    resp = client.post("/api/expenses/transactions", json={
        "account_id": account_id, "date": day, "amount": amount, "description": "t",
        "kind": "expense", "category_id": _cat(client, category)})
    assert resp.status_code == 201, resp.text
    return resp.json()


def _balance(client, bucket_id):
    return next(b["balance"] for b in client.get("/api/buckets").json() if b["id"] == bucket_id)


def _link(client, bucket_id):
    resp = client.put("/api/expenses/ledger/trip-bucket", json={"bucket_id": bucket_id})
    assert resp.status_code == 200, resp.text
    return resp.json()


def _account_balance(client, account_id):
    return next(a["balance"] for a in client.get("/api/accounts").json() if a["id"] == account_id)


def _user_client(username):
    """A user who joins the DEFAULT ledger like any newly created user (a member alongside the test user)."""
    from ledger_helpers import make_user
    return make_user(username)[0]


def _client_in_other_ledger(username):
    """A user alone in a DIFFERENT ledger — must never see this ledger's buckets."""
    from ledger_helpers import user_in_new_ledger
    return user_in_new_ledger(username)[0]


def test_nothing_is_deducted_until_a_bucket_is_linked(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    _trip(client, acct["id"])
    _txn(client, acct["id"], "2026-09-05", -80.0)
    assert _balance(client, b["id"]) == 500.0
    assert client.get("/api/expenses/ledger/trip-bucket").json()["linked"] is None


def test_linking_deducts_all_existing_trip_spend(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    _trip(client, acct["id"])
    _txn(client, acct["id"], "2026-09-05", -80.0)
    _txn(client, acct["id"], "2026-09-06", -20.0)
    _txn(client, acct["id"], "2026-10-15", -999.0)  # outside the trip: not a trip expense
    view = _link(client, b["id"])
    assert view["linked"]["balance"] == 400.0 and view["linked"]["deducted_total"] == 100.0
    assert _balance(client, b["id"]) == 400.0


def test_new_trip_expenses_are_deducted_as_they_are_recorded(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    _trip(client, acct["id"])
    _link(client, b["id"])
    _txn(client, acct["id"], "2026-09-05", -75.5)
    assert _balance(client, b["id"]) == 424.5


def test_account_balance_is_never_touched_by_the_deduction(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    _trip(client, acct["id"])
    _txn(client, acct["id"], "2026-09-05", -80.0)
    before = _account_balance(client, acct["id"])
    _link(client, b["id"])
    _balance(client, b["id"])
    assert _account_balance(client, acct["id"]) == before


def test_reading_repeatedly_never_double_deducts(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    _trip(client, acct["id"])
    _txn(client, acct["id"], "2026-09-05", -80.0)
    _link(client, b["id"])
    assert [_balance(client, b["id"]) for _ in range(4)] == [420.0] * 4
    assert client.get("/api/expenses/budgets/snapshot", params={"month": "2026-09"}).status_code == 200
    assert _balance(client, b["id"]) == 420.0


def test_reclassifying_a_trip_expense_as_income_refunds_the_bucket(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    _trip(client, acct["id"])
    _link(client, b["id"])
    txn = _txn(client, acct["id"], "2026-09-05", -80.0)
    assert _balance(client, b["id"]) == 420.0
    assert client.patch(f"/api/expenses/transactions/{txn['id']}", json={"kind": "income"}).status_code == 200
    assert _balance(client, b["id"]) == 500.0
    assert client.patch(f"/api/expenses/transactions/{txn['id']}", json={"kind": "expense"}).status_code == 200
    assert _balance(client, b["id"]) == 420.0


def test_recategorizing_a_trip_expense_into_ignored_refunds_the_bucket(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    _trip(client, acct["id"])
    _link(client, b["id"])
    txn = _txn(client, acct["id"], "2026-09-05", -80.0)
    assert _balance(client, b["id"]) == 420.0
    client.patch(f"/api/expenses/transactions/{txn['id']}", json={"category_id": _cat(client, "Ignored")})
    assert _balance(client, b["id"]) == 500.0


def test_deleting_a_trip_transaction_refunds_the_bucket(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    _trip(client, acct["id"])
    _link(client, b["id"])
    txn = _txn(client, acct["id"], "2026-09-05", -80.0)
    other = _txn(client, acct["id"], "2026-09-06", -20.0)
    assert _balance(client, b["id"]) == 400.0
    resp = client.request("DELETE", "/api/expenses/transactions", json={"ids": [txn["id"]]})
    assert resp.status_code == 200 and resp.json()["deleted"] == 1
    assert _balance(client, b["id"]) == 480.0  # only the deleted one came back
    assert other


def test_untagging_a_transaction_from_its_trip_refunds_and_retagging_deducts_again(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    trip_id = _trip(client, acct["id"])
    _link(client, b["id"])
    txn = _txn(client, acct["id"], "2026-09-05", -80.0)
    client.patch(f"/api/expenses/transactions/{txn['id']}", json={"clear_trip": True})
    assert _balance(client, b["id"]) == 500.0
    client.patch(f"/api/expenses/transactions/{txn['id']}", json={"trip_id": trip_id})
    assert _balance(client, b["id"]) == 420.0


def test_deleting_the_trip_refunds_everything(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    trip_id = _trip(client, acct["id"])
    _txn(client, acct["id"], "2026-09-05", -80.0)
    _link(client, b["id"])
    assert _balance(client, b["id"]) == 420.0
    assert client.delete(f"/api/trips/{trip_id}").status_code in (200, 204)
    assert _balance(client, b["id"]) == 500.0


def test_creating_a_trip_later_sweeps_existing_transactions_and_deducts(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    _link(client, b["id"])
    _txn(client, acct["id"], "2026-09-05", -80.0)  # no trip yet
    assert _balance(client, b["id"]) == 500.0
    _trip(client, acct["id"])  # bulk backfill tags it
    assert _balance(client, b["id"]) == 420.0


def test_unlinking_refunds_everything_that_was_deducted(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    _trip(client, acct["id"])
    _txn(client, acct["id"], "2026-09-05", -80.0)
    _link(client, b["id"])
    _txn(client, acct["id"], "2026-09-06", -20.0)
    assert _balance(client, b["id"]) == 400.0
    view = _link(client, None)
    assert view["linked"] is None and _balance(client, b["id"]) == 500.0
    _txn(client, acct["id"], "2026-09-07", -10.0)  # no longer deducted
    assert _balance(client, b["id"]) == 500.0


def test_switching_the_link_moves_the_deduction_between_buckets(client):
    acct = _account(client)
    a = _bucket(client, "Travel Card", name="Travel")
    other = _bucket(client, "Travel Card", name="Holiday", seed=300.0)
    _trip(client, acct["id"])
    _txn(client, acct["id"], "2026-09-05", -80.0)
    _link(client, a["id"])
    _link(client, other["id"])
    assert _balance(client, a["id"]) == 500.0 and _balance(client, other["id"]) == 220.0


def test_relinking_the_same_bucket_is_a_noop(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    _trip(client, acct["id"])
    _txn(client, acct["id"], "2026-09-05", -80.0)
    _link(client, b["id"])
    _link(client, b["id"])
    assert _balance(client, b["id"]) == 420.0


def test_balance_can_go_negative_when_trips_exceed_the_bucket(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card", seed=50.0)
    _trip(client, acct["id"])
    _txn(client, acct["id"], "2026-09-05", -80.0)
    assert _link(client, b["id"])["linked"]["balance"] == -30.0


def test_deposits_top_the_bucket_up_on_top_of_the_deductions(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")  # 10% of deposits
    _trip(client, acct["id"])
    _txn(client, acct["id"], "2026-09-05", -80.0)
    _link(client, b["id"])
    assert client.post(f"/api/accounts/{acct['id']}/deposit", json={"amount": 1000.0}).status_code == 200
    assert _balance(client, b["id"]) == 520.0  # 500 - 80 + 10% of 1000


def test_ignored_category_trip_spend_is_not_deducted(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    _trip(client, acct["id"])
    _txn(client, acct["id"], "2026-09-05", -80.0, category="Ignored")
    assert _link(client, b["id"])["linked"]["balance"] == 500.0


def test_deleting_the_linked_bucket_clears_the_link_safely(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    _trip(client, acct["id"])
    _txn(client, acct["id"], "2026-09-05", -80.0)
    _link(client, b["id"])
    assert client.delete(f"/api/buckets/{b['id']}").status_code == 200
    view = client.get("/api/expenses/ledger/trip-bucket").json()
    assert view["linked"] is None
    assert client.get("/api/expenses/budgets/snapshot", params={"month": "2026-09"}).status_code == 200


def test_preview_reports_the_effect_without_changing_anything(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    _trip(client, acct["id"])
    _txn(client, acct["id"], "2026-09-05", -80.0)
    p = client.get("/api/expenses/ledger/trip-bucket/preview", params={"bucket_id": b["id"]}).json()
    assert p["action"] == "link" and p["amount"] == 80.0 and p["balance_before"] == 500.0 and p["balance_after"] == 420.0
    assert _balance(client, b["id"]) == 500.0
    _link(client, b["id"])
    u = client.get("/api/expenses/ledger/trip-bucket/preview").json()
    assert u["action"] == "unlink" and u["amount"] == 80.0 and u["balance_after"] == 500.0
    assert _balance(client, b["id"]) == 420.0


def test_snapshot_trips_row_carries_the_bucket_remaining(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    _trip(client, acct["id"])
    _txn(client, acct["id"], "2026-09-05", -80.0)
    snap = client.get("/api/expenses/budgets/snapshot", params={"month": "2026-09"}).json()
    assert snap["trips"]["bucket"] is None
    _link(client, b["id"])
    snap = client.get("/api/expenses/budgets/snapshot", params={"month": "2026-09"}).json()
    assert snap["trips"]["actual"] == 80.0
    assert snap["trips"]["bucket"]["name"] == "Travel" and snap["trips"]["bucket"]["balance"] == 420.0
    # The bucket balance is all-time: another month's Trips row shows the same remaining.
    assert client.get("/api/expenses/budgets/snapshot", params={"month": "2026-12"}).json()["trips"]["bucket"]["balance"] == 420.0


def test_ledger_members_share_the_link_regardless_of_who_created_the_bucket(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    wife = _user_client("wife")  # a member of the same ledger: no "owner" of the bucket matters
    _trip(client, acct["id"])
    _txn(client, acct["id"], "2026-09-05", -80.0)
    assert any(x["id"] == b["id"] for x in wife.get("/api/expenses/ledger/trip-bucket").json()["linkable_buckets"])
    wife.put("/api/expenses/ledger/trip-bucket", json={"bucket_id": b["id"]})
    for c in (client, wife):
        snap = c.get("/api/expenses/budgets/snapshot", params={"month": "2026-09"}).json()
        assert snap["trips"]["bucket"]["balance"] == 420.0


def test_other_ledgers_cannot_link_or_see_my_bucket(client):
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    mom = _client_in_other_ledger("mom")
    assert mom.get("/api/expenses/ledger/trip-bucket").json()["linkable_buckets"] == []
    assert mom.put("/api/expenses/ledger/trip-bucket", json={"bucket_id": b["id"]}).status_code == 404
    assert mom.get("/api/expenses/ledger/trip-bucket/preview", params={"bucket_id": b["id"]}).status_code == 404
    assert acct and _balance(client, b["id"]) == 500.0


def test_a_removed_members_accounts_stay_with_the_ledger_and_their_trip_spend_still_counts(client):
    """Accounts belong to the LEDGER, not to whoever created them: removing a member does not
    take their accounts' trip spend out of the ledger's Travel bucket."""
    from ledger_helpers import make_user
    acct = _account(client)
    b = _bucket(client, "Travel Card")
    wife, wife_id = make_user("wife")
    wife_acct = wife.post("/api/accounts", json={"name": "Hers", "type": "Checking", "balance": 0}).json()
    _trip(client, acct["id"])
    wtrip = wife.post("/api/trips", json={"name": "W", "start_date": "2026-09-01", "end_date": "2026-09-30",
                                          "account_ids": [wife_acct["id"]]})
    assert wtrip.status_code == 201
    _txn(wife, wife_acct["id"], "2026-09-05", -40.0)
    _link(client, b["id"])
    assert _balance(client, b["id"]) == 460.0
    ledger_id = client.get("/api/ledgers").json()["active_ledger_id"]
    assert client.delete(f"/api/admin/ledgers/{ledger_id}/members/{wife_id}").status_code == 204
    assert _balance(client, b["id"]) == 460.0
