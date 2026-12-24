"""Buckets: creation validation (100% cap, seed earmarks), deposit routing
(percentage / fixed / date windows / max-limit gate), and payment routing
(single vs. multi-account / split-routing). This is real-money routing logic
that had never been regression-tested before this suite."""


def _account(client, name, balance=1000.0, type_="Checking"):
    resp = client.post("/api/accounts", json={"name": name, "type": type_, "balance": balance})
    assert resp.status_code == 201, resp.text
    return resp.json()


def _bucket(client, name, allocations, **kw):
    payload = {
        "name": name,
        "is_split_routing": kw.pop("is_split_routing", False),
        "global_weight": kw.pop("global_weight", 0),
        "allocations": allocations,
        **kw,
    }
    resp = client.post("/api/buckets", json=payload)
    return resp


# ---------------------------------------------------------------------------
# Creation validation
# ---------------------------------------------------------------------------

def test_create_bucket_basic(client):
    _account(client, "Checking A")
    resp = _bucket(client, "Vacation", [{"account_name": "Checking A", "percentage": 20}])
    assert resp.status_code == 201, resp.text
    body = resp.json()
    assert body["balance"] == 0.0
    assert body["allocations"][0]["percentage"] == 20


def test_create_bucket_duplicate_name_rejected(client):
    _account(client, "Checking A")
    _bucket(client, "Vacation", [{"account_name": "Checking A", "percentage": 10}])
    resp = _bucket(client, "Vacation", [{"account_name": "Checking A", "percentage": 10}])
    assert resp.status_code == 400


def test_create_bucket_over_100_percent_single_row_rejected(client):
    _account(client, "Checking A")
    # AllocationSchema itself rejects >100% per row at the pydantic layer.
    resp = _bucket(client, "Over", [{"account_name": "Checking A", "percentage": 150}])
    assert resp.status_code == 422


def test_create_bucket_over_100_percent_across_two_buckets_rejected(client):
    _account(client, "Checking A")
    ok = _bucket(client, "First", [{"account_name": "Checking A", "percentage": 70}])
    assert ok.status_code == 201
    over = _bucket(client, "Second", [{"account_name": "Checking A", "percentage": 40}])
    assert over.status_code == 400
    assert "100%" in over.json()["detail"]


def test_create_bucket_two_rows_same_account_same_request_over_100_rejected(client):
    """Two allocation rows for the same account within ONE create request must
    also be capped jointly — each row alone might look fine against the DB."""
    _account(client, "Checking A")
    resp = _bucket(
        client,
        "Split Self",
        [
            {"account_name": "Checking A", "percentage": 60},
            {"account_name": "Checking A", "percentage": 60},
        ],
    )
    assert resp.status_code == 400


def test_create_bucket_zero_allocation_rejected(client):
    _account(client, "Checking A")
    resp = _bucket(client, "Zero", [{"account_name": "Checking A", "percentage": 0}])
    assert resp.status_code == 422


def test_create_bucket_unknown_account_rejected(client):
    resp = _bucket(client, "Ghost", [{"account_name": "Does Not Exist", "percentage": 10}])
    assert resp.status_code == 400


def test_create_bucket_seed_exceeding_balance_rejected(client):
    _account(client, "Checking A", balance=100.0)
    resp = _bucket(
        client,
        "Overseed",
        [{"account_name": "Checking A", "percentage": 10}],
        seeds=[{"account_name": "Checking A", "amount": 500.0}],
    )
    assert resp.status_code == 400


def test_create_bucket_seed_sets_initial_balance(client):
    _account(client, "Checking A", balance=1000.0)
    resp = _bucket(
        client,
        "Seeded",
        [{"account_name": "Checking A", "percentage": 10}],
        seeds=[{"account_name": "Checking A", "amount": 300.0}],
    )
    assert resp.status_code == 201
    assert resp.json()["balance"] == 300.0


def test_seed_equal_to_the_whole_account_balance_is_accepted(client):
    """The "Use account balance" button fills in the balance exactly — e.g. a
    retirement bucket taking 100% of a 401k. That exact figure (cents and all)
    must be accepted, and one cent more must not."""
    _account(client, "My 401k", balance=104695.52, type_="401k")
    assert _bucket(client, "Retirement", [{"account_name": "My 401k", "percentage": 100}],
                   seeds=[{"account_name": "My 401k", "amount": 104695.53}]).status_code == 400
    resp = _bucket(client, "Retirement", [{"account_name": "My 401k", "percentage": 100}],
                   seeds=[{"account_name": "My 401k", "amount": 104695.52}])
    assert resp.status_code == 201, resp.text
    assert resp.json()["balance"] == 104695.52


def test_seed_button_uses_what_other_buckets_have_not_already_earmarked(client):
    """With part of the balance already earmarked, "use available" (balance
    minus existing earmarks) is exactly the most a new bucket can take."""
    _account(client, "Checking A", balance=1000.0)
    assert _bucket(client, "First", [{"account_name": "Checking A", "percentage": 50}],
                   seeds=[{"account_name": "Checking A", "amount": 400.0}]).status_code == 201
    assert _bucket(client, "Second", [{"account_name": "Checking A", "percentage": 50}],
                   seeds=[{"account_name": "Checking A", "amount": 600.01}]).status_code == 400
    assert _bucket(client, "Second", [{"account_name": "Checking A", "percentage": 50}],
                   seeds=[{"account_name": "Checking A", "amount": 600.0}]).status_code == 201


def test_create_bucket_seed_from_unlinked_account_rejected(client):
    _account(client, "Checking A")
    _account(client, "Checking B")
    resp = _bucket(
        client,
        "Bad Seed",
        [{"account_name": "Checking A", "percentage": 10}],
        seeds=[{"account_name": "Checking B", "amount": 10.0}],
    )
    assert resp.status_code == 400


# ---------------------------------------------------------------------------
# Deposit routing (percentage / fixed / date window / max-limit)
# ---------------------------------------------------------------------------

def test_deposit_routes_by_percentage(client):
    acct = _account(client, "Checking A", balance=1000.0)
    _bucket(client, "Savings", [{"account_name": "Checking A", "percentage": 25}])
    resp = client.post(f"/api/accounts/{acct['id']}/deposit", json={"amount": 200.0})
    assert resp.status_code == 200
    assert resp.json()["balance"] == 1200.0
    bucket = client.get("/api/buckets").json()[0]
    assert bucket["balance"] == 50.0  # 25% of 200


def test_deposit_fixed_amount_routing(client):
    acct = _account(client, "Checking A", balance=1000.0)
    _bucket(
        client,
        "Rent",
        [{"account_name": "Checking A", "fixed_amount": 75.0}],
    )
    client.post(f"/api/accounts/{acct['id']}/deposit", json={"amount": 200.0})
    bucket = client.get("/api/buckets").json()[0]
    assert bucket["balance"] == 75.0


def test_deposit_too_small_for_fixed_amount_rejected(client):
    acct = _account(client, "Checking A", balance=1000.0)
    _bucket(client, "Rent", [{"account_name": "Checking A", "fixed_amount": 500.0}])
    resp = client.post(f"/api/accounts/{acct['id']}/deposit", json={"amount": 50.0})
    assert resp.status_code == 400


def test_deposit_respects_max_limit_gate(client):
    """Once a bucket reaches its cap, further contributions pause entirely
    until the balance drops back below the cap."""
    acct = _account(client, "Checking A", balance=1000.0)
    b = _bucket(
        client,
        "Capped",
        [{"account_name": "Checking A", "percentage": 100}],
        max_limit=150.0,
    ).json()

    client.post(f"/api/accounts/{acct['id']}/deposit", json={"amount": 100.0})
    after_first = client.get("/api/buckets").json()[0]
    assert after_first["balance"] == 100.0  # under cap, full 100% applied

    client.post(f"/api/accounts/{acct['id']}/deposit", json={"amount": 100.0})
    after_second = client.get("/api/buckets").json()[0]
    # 100 + 100 = 200 > 150 cap, but the deposit that CROSSED the cap still
    # fully applies (only the *next* one after being at/over cap is paused).
    assert after_second["balance"] == 200.0

    client.post(f"/api/accounts/{acct['id']}/deposit", json={"amount": 100.0})
    after_third = client.get("/api/buckets").json()[0]
    assert after_third["balance"] == 200.0  # paused: already >= cap

    # Debit back below the cap, then confirm contributions resume.
    client.post(f"/api/buckets/{b['id']}/payments", json={"amount": 100.0})
    client.post(f"/api/accounts/{acct['id']}/deposit", json={"amount": 50.0})
    resumed = client.get("/api/buckets").json()[0]
    assert resumed["balance"] == 150.0  # 200-100+50


def test_deposit_skips_allocation_outside_date_window(client):
    acct = _account(client, "Checking A", balance=1000.0)
    _bucket(
        client,
        "Future Only",
        [{
            "account_name": "Checking A",
            "percentage": 100,
            "start_date": "2999-01-01",
        }],
    )
    client.post(f"/api/accounts/{acct['id']}/deposit", json={"amount": 100.0})
    bucket = client.get("/api/buckets").json()[0]
    assert bucket["balance"] == 0.0  # window hasn't started yet


# ---------------------------------------------------------------------------
# Payment routing (single account vs. multi-account / split-routing)
# ---------------------------------------------------------------------------

def test_payment_single_account_bucket(client):
    acct = _account(client, "Checking A", balance=1000.0)
    b = _bucket(client, "Groceries", [{"account_name": "Checking A", "percentage": 50}]).json()
    client.post(f"/api/accounts/{acct['id']}/deposit", json={"amount": 200.0})  # bucket -> 100

    resp = client.post(f"/api/buckets/{b['id']}/payments", json={"amount": 40.0})
    assert resp.status_code == 200
    assert resp.json()["bucket"]["balance"] == 60.0
    assert resp.json()["account"]["balance"] == 1160.0  # 1200 - 40


def test_payment_multi_account_bucket_requires_source(client):
    _account(client, "Checking A", balance=1000.0)
    _account(client, "Checking B", balance=1000.0)
    b = _bucket(
        client,
        "Shared",
        [
            {"account_name": "Checking A", "percentage": 10},
            {"account_name": "Checking B", "percentage": 10},
        ],
    ).json()
    resp = client.post(f"/api/buckets/{b['id']}/payments", json={"amount": 10.0})
    assert resp.status_code == 400


def test_payment_multi_account_bucket_with_source_succeeds(client):
    _account(client, "Checking A", balance=1000.0)
    _account(client, "Checking B", balance=1000.0)
    b = _bucket(
        client,
        "Shared",
        [
            {"account_name": "Checking A", "percentage": 10},
            {"account_name": "Checking B", "percentage": 10},
        ],
    ).json()
    resp = client.post(
        f"/api/buckets/{b['id']}/payments",
        json={"amount": 10.0, "source_account_name": "Checking B"},
    )
    assert resp.status_code == 200
    assert resp.json()["account"]["name"] == "Checking B"
    assert resp.json()["account"]["balance"] == 990.0


def test_payment_source_not_linked_to_bucket_rejected(client):
    _account(client, "Checking A", balance=1000.0)
    _account(client, "Checking C", balance=1000.0)
    b = _bucket(
        client,
        "Shared2",
        [{"account_name": "Checking A", "percentage": 10}],
        is_split_routing=True,
    ).json()
    resp = client.post(
        f"/api/buckets/{b['id']}/payments",
        json={"amount": 10.0, "source_account_name": "Checking C"},
    )
    assert resp.status_code == 400


# ---------------------------------------------------------------------------
# Update bucket: rename uniqueness + allocation replacement re-check
# ---------------------------------------------------------------------------

def test_update_bucket_rename_uniqueness(client):
    _account(client, "Checking A")
    _bucket(client, "First", [{"account_name": "Checking A", "percentage": 10}])
    b2 = _bucket(client, "Second", [{"account_name": "Checking A", "percentage": 10}]).json()
    resp = client.put(
        f"/api/buckets/{b2['id']}",
        json={"allocations": [{"account_name": "Checking A", "percentage": 10}], "name": "First"},
    )
    assert resp.status_code == 400


def test_update_bucket_allocations_replace_and_recheck_cap(client):
    _account(client, "Checking A")
    b1 = _bucket(client, "Alpha", [{"account_name": "Checking A", "percentage": 60}]).json()
    b2 = _bucket(client, "Beta", [{"account_name": "Checking A", "percentage": 30}]).json()

    # Beta tries to bump to 50% while Alpha still holds 60% -> 110% total, rejected.
    resp = client.put(
        f"/api/buckets/{b2['id']}",
        json={"allocations": [{"account_name": "Checking A", "percentage": 50}]},
    )
    assert resp.status_code == 400

    # Reducing Alpha first frees up room; Beta's bump should now succeed.
    client.put(
        f"/api/buckets/{b1['id']}",
        json={"allocations": [{"account_name": "Checking A", "percentage": 40}]},
    )
    resp2 = client.put(
        f"/api/buckets/{b2['id']}",
        json={"allocations": [{"account_name": "Checking A", "percentage": 50}]},
    )
    assert resp2.status_code == 200
    assert resp2.json()["allocations"][0]["percentage"] == 50


def test_delete_bucket(client):
    _account(client, "Checking A")
    b = _bucket(client, "Temp", [{"account_name": "Checking A", "percentage": 10}]).json()
    resp = client.delete(f"/api/buckets/{b['id']}")
    assert resp.status_code == 200
    assert client.get("/api/buckets").json() == []


def test_the_only_bucket_can_be_deleted_and_nothing_depends_on_having_one(client):
    """The app used to refuse to delete the last bucket (a UI-only rule). The
    server has no such requirement: with zero buckets deposits still land in
    the account in full, and the account can be managed and deleted."""
    account = _account(client, "Checking A", balance=1000.0)
    b = _bucket(client, "Only One", [{"account_name": "Checking A", "percentage": 100}],
                seeds=[{"account_name": "Checking A", "amount": 400.0}]).json()
    assert client.delete(f"/api/buckets/{b['id']}").status_code == 200
    assert client.get("/api/buckets").json() == []

    # the account is untouched by the bucket's deletion…
    assert next(a for a in client.get("/api/accounts").json() if a["id"] == account["id"])["balance"] == 1000.0
    # …a deposit still lands in it in full…
    assert client.post(f"/api/accounts/{account['id']}/deposit", json={"amount": 250.0}).status_code == 200
    assert next(a for a in client.get("/api/accounts").json() if a["id"] == account["id"])["balance"] == 1250.0
    # …and the earmark went with the bucket, so the full balance is available to a new one
    assert _bucket(client, "Again", [{"account_name": "Checking A", "percentage": 100}],
                   seeds=[{"account_name": "Checking A", "amount": 1250.0}]).status_code == 201
