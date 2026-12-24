"""Trip tracking: create/backfill, ongoing auto-association on new
transactions, widen-scope re-backfill, manual override (trip_id/clear_trip),
and delete SET NULL-ing transactions.
"""

from core import config


def _account(client, name, type_="Checking Acc"):
    resp = client.post("/api/accounts", json={"name": name, "type": type_, "balance": 0.0})
    assert resp.status_code == 201, resp.text
    return resp.json()


def _expense(client, account_id, date, amount=50.0, description="Some spend"):
    resp = client.post("/api/expenses/transactions", json={
        "account_id": account_id,
        "date": date,
        "amount": amount,
        "description": description,
        "kind": "expense",
    })
    assert resp.status_code == 201, resp.text
    return resp.json()


def test_create_trip_backfills_existing_untagged_transactions(client):
    account = _account(client, "Travel Card")
    txn = _expense(client, account["id"], "2026-08-28", description="Hotel")

    resp = client.post("/api/trips", json={
        "name": "Tokyo",
        "location": "Tokyo, Japan",
        "start_date": "2026-08-27",
        "end_date": "2026-09-03",
        "account_ids": [account["id"]],
    })
    assert resp.status_code == 201, resp.text
    detail = resp.json()
    assert detail["total_spend"] == 50.0
    assert any(t["id"] == txn["id"] for t in detail["transactions"])


def test_new_transaction_auto_associates_to_active_trip(client):
    account = _account(client, "Travel Card 2")
    trip_resp = client.post("/api/trips", json={
        "name": "Paris",
        "start_date": "2026-08-27",
        "end_date": "2026-09-03",
        "account_ids": [account["id"]],
    })
    trip_id = trip_resp.json()["id"]

    # Created after the trip already exists — should auto-tag on write, not
    # require a later backfill.
    txn = _expense(client, account["id"], "2026-08-29", description="Croissant")
    assert txn["trip_id"] == trip_id


def test_transaction_outside_date_range_is_not_tagged(client):
    account = _account(client, "Travel Card 3")
    client.post("/api/trips", json={
        "name": "Rome",
        "start_date": "2026-08-27",
        "end_date": "2026-09-03",
        "account_ids": [account["id"]],
    })
    txn = _expense(client, account["id"], "2026-10-01", description="Not on the trip")
    assert txn["trip_id"] is None


def test_widening_scope_rebackfills_newly_matching_transactions(client):
    account = _account(client, "Travel Card 4")
    early_txn = _expense(client, account["id"], "2026-08-20", description="Early spend")

    trip_resp = client.post("/api/trips", json={
        "name": "Berlin",
        "start_date": "2026-08-27",
        "end_date": "2026-09-03",
        "account_ids": [account["id"]],
    })
    trip_id = trip_resp.json()["id"]
    assert not any(t["id"] == early_txn["id"] for t in trip_resp.json()["transactions"])

    update_resp = client.put(f"/api/trips/{trip_id}", json={"start_date": "2026-08-19"})
    assert update_resp.status_code == 200
    assert any(t["id"] == early_txn["id"] for t in update_resp.json()["transactions"])


def test_manual_reassign_and_clear_trip(client):
    account = _account(client, "Travel Card 5")
    trip_resp = client.post("/api/trips", json={
        "name": "Lisbon",
        "start_date": "2026-08-27",
        "end_date": "2026-09-03",
        "account_ids": [account["id"]],
    })
    trip_id = trip_resp.json()["id"]
    txn = _expense(client, account["id"], "2026-08-28")
    assert txn["trip_id"] == trip_id

    cleared = client.patch(f"/api/expenses/transactions/{txn['id']}", json={"clear_trip": True})
    assert cleared.status_code == 200
    assert cleared.json()["trip_id"] is None

    reassigned = client.patch(f"/api/expenses/transactions/{txn['id']}", json={"trip_id": trip_id})
    assert reassigned.status_code == 200
    assert reassigned.json()["trip_id"] == trip_id


def test_delete_trip_sets_null_on_transactions(client):
    account = _account(client, "Travel Card 6")
    trip_resp = client.post("/api/trips", json={
        "name": "Athens",
        "start_date": "2026-08-27",
        "end_date": "2026-09-03",
        "account_ids": [account["id"]],
    })
    trip_id = trip_resp.json()["id"]
    txn = _expense(client, account["id"], "2026-08-28")
    assert txn["trip_id"] == trip_id

    delete_resp = client.delete(f"/api/trips/{trip_id}")
    assert delete_resp.status_code == 204

    listed = client.get("/api/expenses/transactions").json()
    reloaded = next(t for t in listed if t["id"] == txn["id"])
    assert reloaded["trip_id"] is None


def test_overlapping_trips_tie_break_by_most_recently_created(client):
    account = _account(client, "Travel Card 7")
    first_trip = client.post("/api/trips", json={
        "name": "First",
        "start_date": "2026-08-01",
        "end_date": "2026-08-31",
        "account_ids": [account["id"]],
    }).json()
    second_trip = client.post("/api/trips", json={
        "name": "Second",
        "start_date": "2026-08-15",
        "end_date": "2026-08-20",
        "account_ids": [account["id"]],
    }).json()

    txn = _expense(client, account["id"], "2026-08-16")
    assert txn["trip_id"] == second_trip["id"]
    assert txn["trip_id"] != first_trip["id"]


def test_booking_hint_surfaces_for_untagged_flight_merchant(client):
    account = _account(client, "Travel Card 8")
    txn = _expense(client, account["id"], "2026-08-28", description="DELTA AIR LINES")
    assert txn["booking_hint"] == "flight"


def test_booking_hint_absent_once_tagged_to_a_trip(client):
    account = _account(client, "Travel Card 9")
    client.post("/api/trips", json={
        "name": "SkyTrip",
        "start_date": "2026-08-27",
        "end_date": "2026-09-03",
        "account_ids": [account["id"]],
    })
    txn = _expense(client, account["id"], "2026-08-28", description="DELTA AIR LINES")
    assert txn["trip_id"] is not None
    assert txn["booking_hint"] is None


def test_booking_hint_detects_lodging_merchant(client):
    account = _account(client, "Travel Card 10")
    txn = _expense(client, account["id"], "2026-08-28", description="MARRIOTT HOTELS")
    assert txn["booking_hint"] == "lodging"


def test_booking_hint_detects_airbnb(client):
    account = _account(client, "Travel Card 11")
    txn = _expense(client, account["id"], "2026-08-28", description="AIRBNB * HMABC123")
    assert txn["booking_hint"] == "lodging"


def test_location_auto_tags_expense_on_a_different_account(client):
    """Once a trip has a location, a matching expense on an account NOT in
    the trip's own account scope should still auto-tag — the location rule
    is deliberately account-agnostic (see trip_service.find_active_trip_for).
    """
    trip_account = _account(client, "Travel Card 12")
    other_account = _account(client, "Everyday Card 12")
    client.post("/api/trips", json={
        "name": "Paris Trip",
        "location": "Paris, France",
        "start_date": "2026-08-27",
        "end_date": "2026-09-03",
        "account_ids": [trip_account["id"]],
    })
    txn = _expense(
        client, other_account["id"], "2026-08-28", description="CAFE DE PARIS"
    )
    assert txn["trip_id"] is not None


def test_location_does_not_tag_unrelated_expense(client):
    trip_account = _account(client, "Travel Card 13")
    other_account = _account(client, "Everyday Card 13")
    client.post("/api/trips", json={
        "name": "Rome Trip",
        "location": "Rome, Italy",
        "start_date": "2026-08-27",
        "end_date": "2026-09-03",
        "account_ids": [trip_account["id"]],
    })
    txn = _expense(
        client, other_account["id"], "2026-08-28", description="LOCAL GROCERY STORE"
    )
    assert txn["trip_id"] is None


def test_setting_location_later_backfills_matching_transactions(client):
    trip_account = _account(client, "Travel Card 14")
    other_account = _account(client, "Everyday Card 14")
    early_txn = _expense(
        client, other_account["id"], "2026-08-28", description="TOKYO STATION KIOSK"
    )

    trip_resp = client.post("/api/trips", json={
        "name": "Japan Trip",
        "start_date": "2026-08-27",
        "end_date": "2026-09-03",
        "account_ids": [trip_account["id"]],
    })
    trip_id = trip_resp.json()["id"]
    assert not any(t["id"] == early_txn["id"] for t in trip_resp.json()["transactions"])

    update_resp = client.put(f"/api/trips/{trip_id}", json={"location": "Tokyo, Japan"})
    assert update_resp.status_code == 200
    assert any(t["id"] == early_txn["id"] for t in update_resp.json()["transactions"])


# -----------------------------------------------------------------------
# GET /api/trips/{id}/candidate-transactions — the "+ Add transaction"
# picker's candidate pool: on one of the trip's own accounts, in its date
# range, not already on a trip. A transaction created in that same window
# auto-tags at write time (see find_active_trip_for above), so getting an
# *untagged* one in scope/range for these tests means clearing it back off
# the trip first via PATCH .../clear_trip — the realistic way a transaction
# ends up untagged despite matching a trip is a user having manually
# untagged it (or, for cross-trip cases, it being tagged elsewhere).
# -----------------------------------------------------------------------


def test_candidate_transactions_includes_untagged_in_scope_and_range(client):
    account = _account(client, "Travel Card 15")
    trip_id = client.post("/api/trips", json={
        "name": "Candidates Trip",
        "start_date": "2026-08-27",
        "end_date": "2026-09-03",
        "account_ids": [account["id"]],
    }).json()["id"]
    txn = _expense(client, account["id"], "2026-08-28", description="Untag me")
    assert txn["trip_id"] == trip_id
    client.patch(f"/api/expenses/transactions/{txn['id']}", json={"clear_trip": True})

    resp = client.get(f"/api/trips/{trip_id}/candidate-transactions")
    assert resp.status_code == 200
    ids = [t["id"] for t in resp.json()]
    assert txn["id"] in ids


def test_candidate_transactions_excludes_already_tagged(client):
    account = _account(client, "Travel Card 16")
    trip_id = client.post("/api/trips", json={
        "name": "Already Tagged Trip",
        "start_date": "2026-08-27",
        "end_date": "2026-09-03",
        "account_ids": [account["id"]],
    }).json()["id"]
    txn = _expense(client, account["id"], "2026-08-28")
    assert txn["trip_id"] == trip_id  # auto-tagged, still tagged

    resp = client.get(f"/api/trips/{trip_id}/candidate-transactions")
    ids = [t["id"] for t in resp.json()]
    assert txn["id"] not in ids


def test_candidate_transactions_excludes_out_of_range(client):
    account = _account(client, "Travel Card 17")
    trip_id = client.post("/api/trips", json={
        "name": "Range Trip",
        "start_date": "2026-08-27",
        "end_date": "2026-09-03",
        "account_ids": [account["id"]],
    }).json()["id"]
    out_of_range = _expense(client, account["id"], "2026-10-15", description="Not on the trip")
    assert out_of_range["trip_id"] is None

    resp = client.get(f"/api/trips/{trip_id}/candidate-transactions")
    ids = [t["id"] for t in resp.json()]
    assert out_of_range["id"] not in ids


def test_candidate_transactions_excludes_non_trip_account(client):
    trip_account = _account(client, "Travel Card 18")
    other_account = _account(client, "Everyday Card 18")
    trip_id = client.post("/api/trips", json={
        "name": "Scope Trip",
        "start_date": "2026-08-27",
        "end_date": "2026-09-03",
        "account_ids": [trip_account["id"]],
    }).json()["id"]
    other_txn = _expense(client, other_account["id"], "2026-08-28", description="Wrong account")
    assert other_txn["trip_id"] is None

    resp = client.get(f"/api/trips/{trip_id}/candidate-transactions")
    ids = [t["id"] for t in resp.json()]
    assert other_txn["id"] not in ids


def test_candidate_transactions_empty_when_no_matches(client):
    account = _account(client, "Travel Card 19")
    trip_id = client.post("/api/trips", json={
        "name": "Empty Trip",
        "start_date": "2026-08-27",
        "end_date": "2026-09-03",
        "account_ids": [account["id"]],
    }).json()["id"]

    resp = client.get(f"/api/trips/{trip_id}/candidate-transactions")
    assert resp.status_code == 200
    assert resp.json() == []


def test_candidate_transactions_shape(client):
    account = _account(client, "Travel Card 20")
    trip_id = client.post("/api/trips", json={
        "name": "Shape Trip",
        "start_date": "2026-08-27",
        "end_date": "2026-09-03",
        "account_ids": [account["id"]],
    }).json()["id"]
    txn = _expense(client, account["id"], "2026-08-28", description="Shape check")
    client.patch(f"/api/expenses/transactions/{txn['id']}", json={"clear_trip": True})

    resp = client.get(f"/api/trips/{trip_id}/candidate-transactions")
    row = next(t for t in resp.json() if t["id"] == txn["id"])
    assert row["account_id"] == account["id"]
    assert row["account_name"] == "Travel Card 20"
    assert row["date"] == "2026-08-28"
    assert row["description"] == "Shape check"
    assert row["amount"] == txn["amount"]
    assert row["kind"] == "expense"


# -----------------------------------------------------------------------
# expense_mode gating — a trip's accounts must all match the current mode
# (all manual, or all Plaid-linked); the account-picker UI already only
# offers one or the other, this is the backend enforcement so a direct API
# call can't create a mixed/mismatched trip. See services/trip_service.py's
# _require_accounts and services/plaid_service.py's expense_mode.
# -----------------------------------------------------------------------


def _plaid_account(client, fake_plaid_client, plaid_account_id="acc-trip-1", name="Plaid Checking"):
    fake_plaid_client.item_public_token_exchange = lambda req: {
        "access_token": f"access-{plaid_account_id}", "item_id": f"item-{plaid_account_id}",
    }
    item_id = client.post("/api/plaid/exchange_public_token", json={"public_token": "pt"}).json()["item"]["id"]
    fake_plaid_client.accounts_get = lambda req: {"accounts": [{
        "account_id": plaid_account_id,
        "name": name,
        "mask": "1111",
        "type": "depository",
        "subtype": "checking",
        "balances": {"current": 0.0},
    }]}
    accounts = client.post(
        f"/api/plaid/items/{item_id}/accounts", json={"plaid_account_ids": [plaid_account_id]}
    ).json()
    return accounts[0]


def test_a_trip_can_use_bank_linked_and_hand_kept_accounts_together(client, fake_plaid_client):
    """v0.13.0: there is no Manual/Auto mode, so a trip is not limited to one kind of account."""
    plaid_account = _plaid_account(client, fake_plaid_client)
    manual = _account(client, "Cash For The Trip")
    for ids in ([plaid_account["id"]], [manual["id"]], [plaid_account["id"], manual["id"]]):
        resp = client.post("/api/trips", json={"name": f"Trip {len(ids)}-{ids[0]}", "start_date": "2026-08-27", "end_date": "2026-09-03", "account_ids": ids})
        assert resp.status_code == 201, resp.text


# -----------------------------------------------------------------------
# Candidate window: trip dates ±3 days by default, widened on request, and
# a search that reaches months back regardless of the window.
# -----------------------------------------------------------------------

def _untagged(client, account_id, day, description, amount=50.0, category_id=None):
    """A transaction on the given day that's guaranteed untagged (created,
    then cleared off any trip it auto-joined)."""
    body = {"account_id": account_id, "date": day, "amount": amount, "description": description, "kind": "expense"}
    if category_id:
        body["category_id"] = category_id
    txn = client.post("/api/expenses/transactions", json=body).json()
    if txn.get("trip_id"):
        client.patch(f"/api/expenses/transactions/{txn['id']}", json={"clear_trip": True})
    return txn


def _window_trip(client, name):
    account = _account(client, name + " Card")
    trip_id = client.post("/api/trips", json={
        "name": name, "start_date": "2026-08-10", "end_date": "2026-08-15", "account_ids": [account["id"]],
    }).json()["id"]
    return account, trip_id


def _candidate_ids(client, trip_id, **params):
    resp = client.get(f"/api/trips/{trip_id}/candidate-transactions", params=params)
    assert resp.status_code == 200, resp.text
    return {t["description"] for t in resp.json()}


def test_candidates_default_to_trip_dates_plus_minus_three_days(client):
    account, trip_id = _window_trip(client, "Margin")
    for day, desc in [("2026-08-06", "6th"), ("2026-08-07", "7th"), ("2026-08-12", "in trip"),
                      ("2026-08-18", "18th"), ("2026-08-19", "19th")]:
        _untagged(client, account["id"], day, desc)
    # trip 10th–15th ± 3 days = 7th–18th inclusive
    assert _candidate_ids(client, trip_id) == {"7th", "in trip", "18th"}


def test_candidate_window_can_be_widened_by_start_and_end(client):
    account, trip_id = _window_trip(client, "Widen")
    for day, desc in [("2026-07-31", "early"), ("2026-08-12", "mid"), ("2026-08-25", "late")]:
        _untagged(client, account["id"], day, desc)
    assert _candidate_ids(client, trip_id) == {"mid"}
    assert _candidate_ids(client, trip_id, start="2026-07-24") == {"early", "mid"}          # a week earlier
    assert _candidate_ids(client, trip_id, start="2026-07-24", end="2026-08-25") == {"early", "mid", "late"}


def test_search_finds_a_booking_made_months_before_the_trip(client):
    account, trip_id = _window_trip(client, "Search")
    _untagged(client, account["id"], "2026-06-20", "DELTA AIR LINES 0067", amount=640.0)
    _untagged(client, account["id"], "2026-08-12", "Local Cafe")
    assert _candidate_ids(client, trip_id) == {"Local Cafe"}                     # outside the default window
    assert _candidate_ids(client, trip_id, search="delta") == {"DELTA AIR LINES 0067"}   # …but searchable
    assert _candidate_ids(client, trip_id, search="nothing-matches") == set()


def test_search_matches_category_and_treats_wildcards_literally(client):
    account, trip_id = _window_trip(client, "Search2")
    _untagged(client, account["id"], "2026-05-01", "HOTEL 50% OFF PROMO")
    _untagged(client, account["id"], "2026-05-02", "HOTEL 50X OFF")
    assert _candidate_ids(client, trip_id, search="50%") == {"HOTEL 50% OFF PROMO"}
    assert _candidate_ids(client, trip_id, search="%") == {"HOTEL 50% OFF PROMO"}


def test_search_still_excludes_tagged_and_other_accounts(client):
    account, trip_id = _window_trip(client, "SearchScope")
    other = _account(client, "Everyday For Search")
    _untagged(client, other["id"], "2026-06-01", "DELTA on another card")
    tagged = client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-11", "amount": 9.0, "description": "DELTA already on trip",
        "kind": "expense"}).json()
    assert tagged["trip_id"] == trip_id
    assert _candidate_ids(client, trip_id, search="delta") == set()


def test_search_can_still_be_bounded_by_an_explicit_window(client):
    account, trip_id = _window_trip(client, "SearchBound")
    _untagged(client, account["id"], "2026-04-01", "FLIGHT A")
    _untagged(client, account["id"], "2026-06-01", "FLIGHT B")
    assert _candidate_ids(client, trip_id, search="flight") == {"FLIGHT A", "FLIGHT B"}
    assert _candidate_ids(client, trip_id, search="flight", start="2026-05-01") == {"FLIGHT B"}


def test_candidates_can_be_narrowed_to_some_of_the_trips_cards(client):
    card_a, card_b = _account(client, "Narrow A"), _account(client, "Narrow B")
    outsider = _account(client, "Narrow Outsider")
    trip_id = client.post("/api/trips", json={
        "name": "Narrow", "start_date": "2026-08-10", "end_date": "2026-08-15",
        "account_ids": [card_a["id"], card_b["id"]]}).json()["id"]
    for acct, desc in [(card_a, "on A"), (card_b, "on B"), (outsider, "on outsider")]:
        _untagged(client, acct["id"], "2026-08-12", desc)

    def ids(**params):
        resp = client.get(f"/api/trips/{trip_id}/candidate-transactions", params=params)
        assert resp.status_code == 200, resp.text
        return {t["description"] for t in resp.json()}

    assert ids() == {"on A", "on B"}
    assert ids(account_ids=[card_a["id"]]) == {"on A"}
    assert ids(account_ids=[card_a["id"], card_b["id"]]) == {"on A", "on B"}
    # naming a card that isn't on the trip never widens the pool
    assert ids(account_ids=[outsider["id"]]) == set()
    assert ids(account_ids=[card_b["id"], outsider["id"]]) == {"on B"}
    # and combines with search
    _untagged(client, card_a["id"], "2026-06-01", "FLIGHT on A")
    _untagged(client, card_b["id"], "2026-06-02", "FLIGHT on B")
    assert ids(search="flight", account_ids=[card_b["id"]]) == {"FLIGHT on B"}


def test_transactions_carry_the_card_name(client):
    account = _account(client, "Named Card")
    trip_id = client.post("/api/trips", json={
        "name": "Named", "start_date": "2026-08-10", "end_date": "2026-08-15", "account_ids": [account["id"]]}).json()["id"]
    txn = _expense(client, account["id"], "2026-08-12", description="Lunch")
    listed = client.get("/api/expenses/transactions").json()
    assert [t["account_name"] for t in listed if t["id"] == txn["id"]] == ["Named Card"]
    detail = client.get(f"/api/trips/{trip_id}").json()
    assert [t["account_name"] for t in detail["transactions"]] == ["Named Card"]
