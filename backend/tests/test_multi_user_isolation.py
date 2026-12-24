"""End-to-end proof that two different LEDGERS' data is fully isolated through the HTTP API:
a user in ledger B can never see, list, or mutate ledger A's accounts, transactions, or buckets,
and a lookup by id for a row in another ledger 404s (not a leaking 403, which would confirm the
row exists for someone else). (Before v0.10.2 the boundary was the individual user; it is the
ledger now — members of one ledger share everything, see test_ledgers.py.)
"""
from ledger_helpers import user_in_new_ledger


def _make_user_client(username: str):
    """A second, independent user — the only member of their own new ledger (own categories
    seeded) — and an authenticated TestClient for them."""
    client, _uid, _lid = user_in_new_ledger(username)
    return client


def test_no_bearer_token_is_rejected(unauthenticated_client):
    resp = unauthenticated_client.get("/api/accounts")
    assert resp.status_code == 401


def test_user_b_does_not_see_user_a_accounts(client):
    """`client` (conftest.py) is user A."""
    a_resp = client.post("/api/accounts", json={"name": "A's Checking", "type": "Checking", "balance": 100.0})
    assert a_resp.status_code == 201

    b = _make_user_client("user_b")
    b_resp = b.post("/api/accounts", json={"name": "B's Checking", "type": "Checking", "balance": 200.0})
    assert b_resp.status_code == 201

    a_names = {a["name"] for a in client.get("/api/accounts").json()}
    b_names = {a["name"] for a in b.get("/api/accounts").json()}
    assert a_names == {"A's Checking"}
    assert b_names == {"B's Checking"}


def test_user_b_cannot_read_update_or_delete_user_a_account_by_id(client):
    a_account = client.post(
        "/api/accounts", json={"name": "A Private", "type": "Checking", "balance": 500.0}
    ).json()

    b = _make_user_client("user_b_account_ops")

    # A PUT/DELETE by id against another user's row must 404 — not 200 (it
    # worked), not 403 (which would confirm the row exists for someone else).
    put_resp = b.put(f"/api/accounts/{a_account['id']}", json={"balance": 999.0})
    assert put_resp.status_code == 404

    delete_resp = b.delete(f"/api/accounts/{a_account['id']}")
    assert delete_resp.status_code == 404

    history_resp = b.get(f"/api/accounts/{a_account['id']}/history")
    assert history_resp.status_code == 404

    analysis_resp = b.get(f"/api/accounts/{a_account['id']}/analysis")
    assert analysis_resp.status_code == 404

    # And user A's account is untouched.
    still_there = client.get("/api/accounts").json()
    assert any(a["id"] == a_account["id"] and a["balance"] == 500.0 for a in still_there)


def test_user_b_cannot_see_or_delete_user_a_transaction(client):
    a_account = client.post(
        "/api/accounts", json={"name": "A Txn Acct", "type": "Checking", "balance": 1000.0}
    ).json()
    a_txn = client.post("/api/expenses/transactions", json={
        "account_id": a_account["id"], "date": "2026-08-01", "amount": 25.0,
        "description": "A's coffee", "kind": "expense",
    }).json()

    b = _make_user_client("user_b_txn_ops")

    # B's transaction list must not include A's transaction at all.
    b_txns = b.get("/api/expenses/transactions").json()
    assert all(t["id"] != a_txn["id"] for t in b_txns)

    # A PATCH by id against another user's transaction 404s.
    patch_resp = b.patch(f"/api/expenses/transactions/{a_txn['id']}", json={"description": "Hijacked"})
    assert patch_resp.status_code == 404

    # A bulk DELETE naming A's transaction id must not delete it (B doesn't
    # own it, so it's silently excluded from the batch — reports 0 deleted).
    delete_resp = b.request("DELETE", "/api/expenses/transactions", json={"ids": [a_txn["id"]]})
    assert delete_resp.status_code == 200
    assert delete_resp.json()["deleted"] == 0

    still_there = client.get("/api/expenses/transactions").json()
    assert any(t["id"] == a_txn["id"] for t in still_there)


def test_user_b_cannot_see_or_modify_user_a_bucket(client):
    a_account = client.post(
        "/api/accounts", json={"name": "A Bucket Source", "type": "Checking", "balance": 1000.0}
    ).json()
    a_bucket = client.post("/api/buckets", json={
        "name": "A's Vacation Fund",
        "is_split_routing": False,
        "global_weight": 0,
        "allocations": [{"account_name": "A Bucket Source", "percentage": 25}],
    }).json()

    b = _make_user_client("user_b_bucket_ops")

    b_buckets = b.get("/api/buckets").json()
    assert all(bk["id"] != a_bucket["id"] for bk in b_buckets)

    update_resp = b.put(f"/api/buckets/{a_bucket['id']}", json={
        "allocations": [{"account_name": "A Bucket Source", "percentage": 50}],
    })
    assert update_resp.status_code == 404

    delete_resp = b.delete(f"/api/buckets/{a_bucket['id']}")
    assert delete_resp.status_code == 404

    payment_resp = b.post(f"/api/buckets/{a_bucket['id']}/payments", json={"amount": 10.0})
    assert payment_resp.status_code == 404

    # A's bucket is untouched.
    a_buckets = client.get("/api/buckets").json()
    assert any(bk["id"] == a_bucket["id"] for bk in a_buckets)


def test_user_b_cannot_see_user_a_categories(client):
    """Categories are fully per-user now (each seeded independently) — user
    B must never see user A's custom category."""
    custom = client.post("/api/expenses/categories", json={
        "name": "A's Very Specific Hobby", "kind": "expense",
    })
    assert custom.status_code == 201

    b = _make_user_client("user_b_category_ops")
    b_categories = {c["name"] for c in b.get("/api/expenses/categories").json()}
    assert "A's Very Specific Hobby" not in b_categories


def test_user_b_cannot_add_read_update_or_delete_user_a_balance_history_entries(client):
    """The backfill-a-past-balance CRUD (POST/PUT/DELETE .../history[/{id}])
    must be scoped to the caller — user B can't create an entry against A's
    account, and can't update/delete an entry A already created."""
    a_account = client.post(
        "/api/accounts", json={"name": "A's HYSA", "type": "HYSA", "balance": 5000.0}
    ).json()
    a_entry = client.post(
        f"/api/accounts/{a_account['id']}/history",
        json={"balance": 4200.0, "recorded_at": "2026-03-15T00:00:00"},
    ).json()

    b = _make_user_client("user_b_balance_history")

    # B can't backfill an entry against A's account at all.
    create_resp = b.post(
        f"/api/accounts/{a_account['id']}/history",
        json={"balance": 1.0, "recorded_at": "2026-01-01T00:00:00"},
    )
    assert create_resp.status_code == 404

    # B can't update or delete A's existing entry, even knowing its id.
    update_resp = b.put(
        f"/api/accounts/{a_account['id']}/history/{a_entry['id']}",
        json={"balance": 999999.0},
    )
    assert update_resp.status_code == 404

    delete_resp = b.delete(f"/api/accounts/{a_account['id']}/history/{a_entry['id']}")
    assert delete_resp.status_code == 404

    # A's entry is untouched by any of the above.
    a_history = client.get(f"/api/accounts/{a_account['id']}/history").json()
    surviving = next(p for p in a_history["points"] if p["id"] == a_entry["id"])
    assert surviving["balance"] == 4200.0


def test_user_b_net_worth_history_excludes_user_a_accounts(client):
    """The aggregate net-worth-history endpoint must scope its query to the
    caller's own accounts — user B's series must reflect only B's balances,
    even though A's accounts (and history rows) exist in the same table."""
    a_resp = client.post(
        "/api/accounts", json={"name": "A's Brokerage", "type": "Stocks", "balance": 50000.0}
    )
    assert a_resp.status_code == 201

    b = _make_user_client("user_b_net_worth")
    # B has no accounts at all yet — must see an empty series, not A's data.
    b_empty = b.get("/api/accounts/net-worth-history")
    assert b_empty.status_code == 200
    assert b_empty.json()["points"] == []

    b_resp = b.post(
        "/api/accounts", json={"name": "B's Checking", "type": "Checking", "balance": 300.0}
    )
    assert b_resp.status_code == 201

    b_points = b.get("/api/accounts/net-worth-history").json()["points"]
    assert b_points[-1]["net_worth"] == 300.0

    # A's own view is unaffected by B's account creation.
    a_points = client.get("/api/accounts/net-worth-history").json()["points"]
    assert a_points[-1]["net_worth"] == 50000.0
