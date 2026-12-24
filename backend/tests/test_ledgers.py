"""Ledgers (v0.10.2): the unit of data ownership and access. Resolving/switching the active
ledger (X-Ledger-Id), membership as the ONLY access rule (replacing per-account sharing), the
admin's ledger/membership powers (and their limits), join requests, one-admin transfer, and how
new users land in ledgers. See features/ledgers.md and docs/LEDGERS.md."""
import pytest
from fastapi.testclient import TestClient

import main
from core import security
from core.rate_limit import _invite_limiter
from ledger_helpers import make_ledger, make_user, user_in_new_ledger

@pytest.fixture(autouse=True)
def _reset_rate_limiter():
    """The invite limiter is a module-level singleton shared across tests (see test_invites.py)."""
    _invite_limiter._hits.clear()
    yield


ME = 1  # conftest's standard user: the (only) admin, a member of the default ledger


def _h(ledger_id):
    return {"X-Ledger-Id": str(ledger_id)}


def _default_ledger(client):
    return next(l["id"] for l in client.get("/api/ledgers").json()["ledgers"] if l["is_default"])


def _account(client, name="Joint Checking", balance=1000.0, ledger_id=None):
    resp = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": balance},
                       headers=_h(ledger_id) if ledger_id else None)
    assert resp.status_code == 201, resp.text
    return resp.json()


def _add_member(admin, ledger_id, user_id):
    resp = admin.post(f"/api/admin/ledgers/{ledger_id}/members", json={"user_id": user_id})
    assert resp.status_code == 201, resp.text


def _accounts(client, ledger_id=None):
    resp = client.get("/api/accounts", headers=_h(ledger_id) if ledger_id else None)
    assert resp.status_code == 200, resp.text
    return resp.json()


def _two_ledger_user(admin):
    """A user in the default ledger AND a second one, plus that second ledger's id."""
    second = make_ledger("Second")
    c, uid = make_user("twoledgers", [_default_ledger(admin), second])
    return c, uid, second


# ── a fresh install ──────────────────────────────────────────────────────────

def test_fresh_install_has_one_default_ledger_with_the_admin_in_it(client):
    data = client.get("/api/ledgers").json()
    assert len(data["ledgers"]) == 1 and data["ledgers"][0]["is_default"] is True
    assert data["active_ledger_id"] == data["ledgers"][0]["id"]
    admin_view = client.get("/api/admin/ledgers").json()
    assert [m["username"] for m in admin_view[0]["members"]] == ["testuser"]


def test_while_there_is_one_ledger_every_new_user_joins_it(client):
    c, uid = make_user("everyone")
    assert [l["name"] for l in c.get("/api/ledgers").json()["ledgers"]] == ["Default"]
    created = client.post("/api/auth/admin/users", json={"username": "viaadmin"})
    assert created.status_code == 201, created.text
    members = {m["username"] for m in client.get("/api/admin/ledgers").json()[0]["members"]}
    assert {"testuser", "everyone", "viaadmin"} <= members


# ── resolving and switching the active ledger ────────────────────────────────

def test_the_header_picks_the_ledger_and_each_ledger_has_its_own_data(client):
    c, _uid, second = _two_ledger_user(client)
    _account(c, "Default Acct")
    _account(c, "Second Acct", ledger_id=second)
    assert [a["name"] for a in _accounts(c)] == ["Default Acct"]  # no header -> default ledger
    assert [a["name"] for a in _accounts(c, second)] == ["Second Acct"]
    assert [a["name"] for a in _accounts(c, _default_ledger(client))] == ["Default Acct"]


def test_a_header_for_a_ledger_you_are_not_in_is_refused_and_never_trusted(client):
    other = make_ledger("Not Mine")
    resp = client.get("/api/accounts", headers=_h(other))
    assert resp.status_code == 403 and resp.json()["detail"]["code"] == "not_a_member"
    assert client.get("/api/accounts", headers=_h(999999)).status_code == 403  # an unknown id looks identical
    assert client.post("/api/accounts", json={"name": "x", "type": "Checking", "balance": 1}, headers=_h(other)).status_code == 403


def test_activating_a_ledger_sets_the_fallback_for_requests_that_name_none(client):
    c, _uid, second = _two_ledger_user(client)
    _account(c, "In Second", ledger_id=second)
    assert _accounts(c) == []  # default ledger is empty
    assert c.post(f"/api/ledgers/{second}/activate").status_code == 200
    assert [a["name"] for a in _accounts(c)] == ["In Second"]
    assert c.get("/api/ledgers").json()["active_ledger_id"] == second


def test_another_devices_activation_never_redirects_a_request_that_names_its_ledger(client):
    c, _uid, second = _two_ledger_user(client)
    default = _default_ledger(client)
    c.post(f"/api/ledgers/{second}/activate")  # "device B" switched to Second...
    _account(c, "Written Where I Said", ledger_id=default)  # ..."device A" still writes to Default explicitly
    assert [a["name"] for a in _accounts(c, default)] == ["Written Where I Said"]
    assert _accounts(c, second) == []


def test_activating_a_ledger_you_are_not_in_is_403(client):
    other = make_ledger("Elsewhere")
    assert client.post(f"/api/ledgers/{other}/activate").status_code == 403


def test_a_user_in_no_ledger_gets_the_no_ledger_error_but_can_still_log_in_and_ask(client):
    lid = make_ledger("Only Member Removed")
    c, uid = make_user("homeless", [lid])
    client.delete(f"/api/admin/ledgers/{lid}/members/{uid}")
    resp = c.get("/api/accounts")
    assert resp.status_code == 403 and resp.json()["detail"]["code"] == "no_ledger"
    assert c.get("/api/ledgers").json() == {"ledgers": [], "active_ledger_id": None, "pending_requests": []}
    assert c.get("/api/auth/me").status_code == 200


# ── membership is the access rule (this replaces per-account sharing) ────────

def test_members_of_a_ledger_see_each_others_accounts_and_can_edit_their_transactions(client):
    b, _bid = make_user("member_b")
    account = _account(client)
    assert [a["id"] for a in _accounts(b)] == [account["id"]]
    txn = client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-09-01", "description": "Groceries",
        "amount": 42.50, "kind": "expense"}).json()
    assert any(t["id"] == txn["id"] for t in b.get("/api/expenses/transactions", params={"account_id": [account["id"]]}).json())
    edit = b.patch(f"/api/expenses/transactions/{txn['id']}", json={"description": "Groceries (Costco)"})
    assert edit.status_code == 200 and edit.json()["description"] == "Groceries (Costco)"


def test_a_non_member_sees_and_touches_nothing_of_another_ledger(client):
    account = _account(client)
    txn = client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-09-01", "description": "x", "amount": 5, "kind": "expense"}).json()
    outsider, _uid, _lid = user_in_new_ledger("outsider")
    assert _accounts(outsider) == []
    assert outsider.get(f"/api/accounts/{account['id']}/history").status_code == 404
    assert outsider.patch(f"/api/expenses/transactions/{txn['id']}", json={"description": "no"}).status_code == 404
    assert outsider.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-09-01", "description": "y", "amount": 1, "kind": "expense"}).status_code == 404
    assert outsider.put(f"/api/accounts/{account['id']}", json={"name": "hijack"}).status_code == 404


def test_balance_history_investments_and_trips_follow_ledger_membership(client):
    b, _bid = make_user("member_c")
    outsider, _uid, _lid = user_in_new_ledger("outsider2")
    account = _account(client, "Trip Checking")
    inv = client.post("/api/accounts", json={"name": "Joint Brokerage", "type": "Stocks", "balance": 0, "is_investment": True}).json()
    assert client.post(f"/api/investments/{inv['id']}/lots", json={
        "ticker": "VTI", "shares": 10, "price_per_share": 200.0, "acquired_on": "2026-01-01"}).status_code == 201
    trip = client.post("/api/trips", json={"name": "T", "start_date": "2026-08-01", "end_date": "2026-08-10",
                                           "account_ids": [account["id"]]}).json()
    entry = client.post(f"/api/accounts/{account['id']}/history", json={"balance": 900.0, "recorded_at": "2026-08-01T00:00:00"})
    assert entry.status_code in (200, 201), entry.text

    assert b.get(f"/api/investments/{inv['id']}").status_code == 200
    assert b.get(f"/api/trips/{trip['id']}").status_code == 200
    assert trip["id"] in [t["id"] for t in b.get("/api/trips").json()]
    assert b.get(f"/api/accounts/{account['id']}/history").status_code == 200
    edited = b.put(f"/api/accounts/{account['id']}/history/{entry.json()['id']}", json={"balance": 950.0})
    assert edited.status_code == 200, edited.text  # any member may edit an entry another member recorded
    assert outsider.put(f"/api/accounts/{account['id']}/history/{entry.json()['id']}", json={"balance": 1.0}).status_code == 404
    assert outsider.get(f"/api/investments/{inv['id']}").status_code == 404
    assert outsider.get(f"/api/trips/{trip['id']}").status_code == 404
    assert trip["id"] not in [t["id"] for t in outsider.get("/api/trips").json()]


def test_categories_and_rules_belong_to_the_ledger_not_the_member(client):
    b, _bid = make_user("member_d")
    cat = client.post("/api/expenses/categories", json={"name": "Pets", "kind": "expense"})
    assert cat.status_code == 201, cat.text
    assert "Pets" in {c["name"] for c in b.get("/api/expenses/categories", params={"kind": "expense"}).json()}
    rule = b.post("/api/expenses/category-rules", json={"pattern": "petco", "category_id": cat.json()["id"]})
    assert rule.status_code == 201, rule.text
    assert "petco" in {r["pattern"] for r in client.get("/api/expenses/category-rules").json()}


def test_a_category_in_one_ledger_does_not_exist_in_another_and_names_can_repeat(client):
    other, _uid, other_lid = user_in_new_ledger("catother")
    client.post("/api/expenses/categories", json={"name": "Pets", "kind": "expense"})
    names = {c["name"] for c in other.get("/api/expenses/categories", params={"kind": "expense"}).json()}
    assert "Pets" not in names
    assert other.post("/api/expenses/categories", json={"name": "Pets", "kind": "expense"}).status_code == 201  # own copy
    assert client.post("/api/expenses/categories", json={"name": "Pets", "kind": "expense"}).status_code == 409  # same ledger: taken


def test_buckets_belong_to_the_ledger_and_are_shared_by_its_members(client):
    b, _bid = make_user("member_e")
    other, _uid, _lid = user_in_new_ledger("bucketother")
    account = _account(client, "Bucket Acct", 1000.0)
    created = client.post("/api/buckets", json={
        "name": "Vacation", "is_split_routing": False, "global_weight": 0,
        "allocations": [{"account_name": "Bucket Acct", "percentage": 10}]})
    assert created.status_code == 201, created.text
    assert [x["name"] for x in b.get("/api/buckets").json()] == ["Vacation"]
    assert other.get("/api/buckets").json() == []
    assert account


def test_account_names_are_unique_per_ledger_not_per_instance(client):
    other, _uid, _lid = user_in_new_ledger("nameother")
    _account(client, "Chase Checking")
    assert client.post("/api/accounts", json={"name": "Chase Checking", "type": "Checking", "balance": 1}).status_code == 400
    assert other.post("/api/accounts", json={"name": "Chase Checking", "type": "Checking", "balance": 1}).status_code == 201


def test_per_account_sharing_is_gone(client):
    account = _account(client)
    assert client.get(f"/api/accounts/{account['id']}/access").status_code in (404, 405)
    assert client.post(f"/api/accounts/{account['id']}/access", json={"user_id": 2}).status_code in (404, 405)
    assert client.get("/api/auth/users").status_code in (404, 405)


def test_the_old_expense_mode_is_derived_per_ledger_and_can_no_longer_be_set(client, monkeypatch):
    """v0.13.0 retired the ledger-wide Manual/Auto switch (syncing is per account). The old read still answers for older apps, per
    ledger, and the old write says where the setting went."""
    from core import config
    monkeypatch.setattr(config, "PLAID_CLIENT_ID", "env-id")
    monkeypatch.setattr(config, "PLAID_SECRET", "env-secret")
    b, _bid = make_user("member_f")
    other, _uid, _lid = user_in_new_ledger("modeother")
    refused = client.put("/api/plaid/expense-mode", json={"mode": "plaid"})
    assert refused.status_code == 400 and "per account" in refused.json()["detail"]
    assert b.get("/api/plaid/expense-mode").json() == {"mode": "manual"}      # nothing is syncing in this ledger
    assert other.get("/api/plaid/expense-mode").json() == {"mode": "manual"}


# ── the admin manages ledgers, not their contents ────────────────────────────

def test_admin_creates_an_empty_ledger_with_its_own_starter_categories(client):
    resp = client.post("/api/admin/ledgers", json={"name": "Parents"})
    assert resp.status_code == 201, resp.text
    lid = resp.json()["id"]
    listing = {l["name"]: l for l in client.get("/api/admin/ledgers").json()}
    assert listing["Parents"]["members"] == [] and listing["Parents"]["is_default"] is False
    # the admin is NOT in it, so the admin cannot see into it...
    assert client.get("/api/accounts", headers=_h(lid)).status_code == 403
    # ...until the admin adds themselves like anyone else
    _add_member(client, lid, ME)
    names = {c["name"] for c in client.get("/api/expenses/categories", params={"kind": "expense"}, headers=_h(lid)).json()}
    assert "Groceries" in names


def test_creating_a_ledger_does_not_move_existing_users(client):
    c, _uid = make_user("stays_put")
    before = [l["name"] for l in c.get("/api/ledgers").json()["ledgers"]]
    client.post("/api/admin/ledgers", json={"name": "Brand New"})
    assert [l["name"] for l in c.get("/api/ledgers").json()["ledgers"]] == before == ["Default"]


def test_ledger_names_are_validated_and_unique(client):
    assert client.post("/api/admin/ledgers", json={"name": "  "}).status_code == 400
    client.post("/api/admin/ledgers", json={"name": "Parents"})
    assert client.post("/api/admin/ledgers", json={"name": "parents"}).status_code == 400
    lid = client.post("/api/admin/ledgers", json={"name": "Other"}).json()["id"]
    assert client.patch(f"/api/admin/ledgers/{lid}", json={"name": "Parents"}).status_code == 400
    assert client.patch(f"/api/admin/ledgers/{lid}", json={"name": "Grandparents"}).json()["name"] == "Grandparents"


def test_only_the_admin_can_manage_ledgers(client):
    regular, _uid = make_user("regular_user")
    lid = make_ledger("Guarded")
    for call in (
        lambda: regular.get("/api/admin/ledgers"),
        lambda: regular.post("/api/admin/ledgers", json={"name": "x"}),
        lambda: regular.patch(f"/api/admin/ledgers/{lid}", json={"name": "x"}),
        lambda: regular.request("DELETE", f"/api/admin/ledgers/{lid}", json={"confirm_name": "Guarded"}),
        lambda: regular.post(f"/api/admin/ledgers/{lid}/members", json={"user_id": 1}),
        lambda: regular.get("/api/admin/join-requests"),
    ):
        assert call().status_code == 403


def test_admin_adds_and_removes_members(client):
    lid = make_ledger("Team")
    c, uid = make_user("joiner")
    _add_member(client, lid, uid)
    assert client.post(f"/api/admin/ledgers/{lid}/members", json={"user_id": uid}).status_code == 400  # already in
    assert client.post(f"/api/admin/ledgers/{lid}/members", json={"user_id": 999999}).status_code == 404
    assert {l["name"] for l in c.get("/api/ledgers").json()["ledgers"]} == {"Default", "Team"}
    assert client.delete(f"/api/admin/ledgers/{lid}/members/{uid}").status_code == 204
    assert {l["name"] for l in c.get("/api/ledgers").json()["ledgers"]} == {"Default"}
    assert client.delete(f"/api/admin/ledgers/{lid}/members/{uid}").status_code == 404


def test_removing_a_member_revokes_access_immediately_and_clears_their_last_used(client):
    c, uid, second = _two_ledger_user(client)
    c.post(f"/api/ledgers/{second}/activate")
    _account(c, "Secret", ledger_id=second)
    client.delete(f"/api/admin/ledgers/{second}/members/{uid}")
    assert c.get("/api/accounts", headers=_h(second)).status_code == 403
    assert c.get("/api/ledgers").json()["active_ledger_id"] == _default_ledger(client)  # fell back, not stuck on Second


def test_deleting_a_ledger_needs_its_exact_name_and_removes_everything_in_it(client):
    c, _uid, second = _two_ledger_user(client)
    _account(c, "Doomed", ledger_id=second)
    keep = _account(c, "Survivor")
    wrong = client.request("DELETE", f"/api/admin/ledgers/{second}", json={"confirm_name": "second "})
    assert wrong.status_code == 400
    assert client.request("DELETE", f"/api/admin/ledgers/{second}", json={"confirm_name": "Second"}).status_code == 204
    assert [l["name"] for l in c.get("/api/ledgers").json()["ledgers"]] == ["Default"]
    assert [a["id"] for a in _accounts(c)] == [keep["id"]]  # the other ledger is untouched
    assert c.get("/api/accounts", headers=_h(second)).status_code == 403


def test_the_default_ledger_cannot_be_deleted(client):
    resp = client.request("DELETE", f"/api/admin/ledgers/{_default_ledger(client)}", json={"confirm_name": "Default"})
    assert resp.status_code == 400


def test_deleting_a_ledger_clears_everyones_last_used_pointer(client):
    c, _uid, second = _two_ledger_user(client)
    c.post(f"/api/ledgers/{second}/activate")
    client.request("DELETE", f"/api/admin/ledgers/{second}", json={"confirm_name": "Second"})
    assert c.get("/api/ledgers").json()["active_ledger_id"] == _default_ledger(client)


# ── how new users land in ledgers ────────────────────────────────────────────

def test_a_new_user_joins_the_default_ledger_even_after_more_ledgers_exist(client):
    make_ledger("Extra")
    c, _uid = make_user("late_arrival")
    assert [l["name"] for l in c.get("/api/ledgers").json()["ledgers"]] == ["Default"]


def test_admin_can_create_a_user_straight_into_named_ledgers(client):
    a, b = make_ledger("A"), make_ledger("B")
    resp = client.post("/api/auth/admin/users", json={"username": "placed", "ledger_ids": [a, b]})
    assert resp.status_code == 201, resp.text
    listing = {l["name"]: [m["username"] for m in l["members"]] for l in client.get("/api/admin/ledgers").json()}
    assert "placed" in listing["A"] and "placed" in listing["B"] and "placed" not in listing["Default"]
    assert client.post("/api/auth/admin/users", json={"username": "bad", "ledger_ids": [999999]}).status_code == 404


def test_an_invite_carries_its_ledgers_and_the_invitee_joins_them(client):
    lid = make_ledger("Invited To")
    invite = client.post("/api/auth/admin/invites", json={"ledger_ids": [lid]})
    assert invite.status_code == 201, invite.text
    token = invite.json()["token"]
    accepted = client.post(f"/api/auth/invites/{token}/accept", json={"username": "invitee1", "password": "long-enough-pw"})
    assert accepted.status_code == 200, accepted.text
    c = TestClient(main.app)
    c.headers.update({"Authorization": f"Bearer {accepted.json()['access_token']}"})
    assert [l["name"] for l in c.get("/api/ledgers").json()["ledgers"]] == ["Invited To"]


def test_an_invite_without_ledgers_lands_in_the_default_ledger(client):
    token = client.post("/api/auth/admin/invites", json={}).json()["token"]
    accepted = client.post(f"/api/auth/invites/{token}/accept", json={"username": "invitee2", "password": "long-enough-pw"})
    c = TestClient(main.app)
    c.headers.update({"Authorization": f"Bearer {accepted.json()['access_token']}"})
    assert [l["name"] for l in c.get("/api/ledgers").json()["ledgers"]] == ["Default"]


# ── join requests ────────────────────────────────────────────────────────────

def _homeless(client, name="requester"):
    lid = make_ledger(f"temp-{name}")
    c, uid = make_user(name, [lid])
    client.delete(f"/api/admin/ledgers/{lid}/members/{uid}")
    return c, uid


def test_only_a_user_in_no_ledger_is_offered_ledger_names_to_request(client):
    member, _uid = make_user("already_in")
    assert member.get("/api/ledgers/requestable").json() == []
    homeless, _hid = _homeless(client)
    names = {l["name"] for l in homeless.get("/api/ledgers/requestable").json()}
    assert "Default" in names
    assert all(set(l) == {"id", "name"} for l in homeless.get("/api/ledgers/requestable").json())  # names only


def test_request_then_admin_approves_and_the_user_gets_in(client):
    homeless, hid = _homeless(client, "asker")
    default = _default_ledger(client)
    assert homeless.post(f"/api/ledgers/{default}/join-requests").status_code == 201
    assert homeless.post(f"/api/ledgers/{default}/join-requests").status_code == 201  # asking twice is harmless
    pending = client.get("/api/admin/join-requests").json()
    assert len(pending) == 1 and pending[0]["username"] == "asker" and pending[0]["ledger_name"] == "Default"
    assert homeless.get("/api/ledgers").json()["pending_requests"][0]["ledger_name"] == "Default"
    assert client.post(f"/api/admin/join-requests/{pending[0]['id']}/approve").status_code == 200
    assert homeless.get("/api/accounts").status_code == 200
    assert client.get("/api/admin/join-requests").json() == []


def test_admin_can_deny_a_request(client):
    homeless, _hid = _homeless(client, "denied_one")
    default = _default_ledger(client)
    homeless.post(f"/api/ledgers/{default}/join-requests")
    req = client.get("/api/admin/join-requests").json()[0]
    assert client.post(f"/api/admin/join-requests/{req['id']}/deny").status_code == 200
    assert homeless.get("/api/accounts").status_code == 403
    assert client.post(f"/api/admin/join-requests/{req['id']}/approve").status_code == 404  # already resolved


def test_adding_a_member_directly_also_clears_their_pending_request(client):
    homeless, hid = _homeless(client, "directly_added")
    default = _default_ledger(client)
    homeless.post(f"/api/ledgers/{default}/join-requests")
    _add_member(client, default, hid)
    assert client.get("/api/admin/join-requests").json() == []


def test_a_user_who_is_already_in_a_ledger_cannot_request_another(client):
    member, _uid = make_user("greedy")
    other = make_ledger("Somewhere Else")
    assert member.post(f"/api/ledgers/{other}/join-requests").status_code == 400


def test_requesting_a_missing_ledger_is_404(client):
    homeless, _hid = _homeless(client, "lost")
    assert homeless.post("/api/ledgers/999999/join-requests").status_code == 404


def test_only_the_admin_resolves_requests(client):
    homeless, _hid = _homeless(client, "needs_admin")
    homeless.post(f"/api/ledgers/{_default_ledger(client)}/join-requests")
    req = client.get("/api/admin/join-requests").json()[0]
    other, _uid = make_user("nosy")
    assert other.post(f"/api/admin/join-requests/{req['id']}/approve").status_code == 403


# ── one admin, transferable ──────────────────────────────────────────────────

def test_transfer_hands_the_admin_role_over_and_demotes_the_old_admin(client):
    target, tid = make_user("next_admin")
    resp = client.post("/api/auth/admin/transfer", json={"user_id": tid})
    assert resp.status_code == 200 and resp.json()["is_admin"] is True and resp.json()["username"] == "next_admin"
    assert client.get("/api/auth/me").json()["is_admin"] is False
    assert client.get("/api/admin/ledgers").status_code == 403  # the old admin lost the powers
    assert target.get("/api/admin/ledgers").status_code == 200


def test_there_is_always_exactly_one_admin(client, db):
    from models.user import UserModel
    _t, tid = make_user("sole_admin_check")
    client.post("/api/auth/admin/transfer", json={"user_id": tid})
    assert [u.username for u in db.query(UserModel).filter(UserModel.is_admin.is_(True))] == ["sole_admin_check"]


def test_transfer_rejects_self_unknown_and_inactive_targets(client):
    assert client.post("/api/auth/admin/transfer", json={"user_id": ME}).status_code == 400
    assert client.post("/api/auth/admin/transfer", json={"user_id": 999999}).status_code == 404
    _t, tid = make_user("deactivated")
    client.patch(f"/api/auth/admin/users/{tid}", json={"is_active": False})
    assert client.post("/api/auth/admin/transfer", json={"user_id": tid}).status_code == 404


def test_only_the_admin_can_transfer(client):
    other, _uid = make_user("not_admin")
    assert other.post("/api/auth/admin/transfer", json={"user_id": ME}).status_code == 403


def test_a_user_cannot_be_created_or_invited_as_an_admin(client, db):
    from models.user import UserModel
    resp = client.post("/api/auth/admin/users", json={"username": "wannabe", "is_admin": True})
    assert resp.status_code == 201 and resp.json()["user"]["is_admin"] is False
    token = client.post("/api/auth/admin/invites", json={"is_admin": True}).json()["token"]
    client.post(f"/api/auth/invites/{token}/accept", json={"username": "wannabe2", "password": "long-enough-pw"})
    assert db.query(UserModel).filter_by(username="wannabe2").one().is_admin is False


def test_the_budget_year_is_a_member_setting_per_ledger(client):
    second = make_ledger("Own Year")
    _add_member(client, second, ME)
    client.put("/api/expenses/ledger", json={"budget_year_start_month": 7})
    assert client.get("/api/expenses/ledger").json()["budget_year_start_month"] == 7
    assert client.get("/api/expenses/ledger", headers=_h(second)).json()["budget_year_start_month"] == 1


def test_deleting_a_ledger_revokes_its_plaid_links_at_plaid(client, db, fake_plaid_client):
    from core import plaid_crypto
    from models.plaid_item import PlaidItemModel
    removed = []
    fake_plaid_client.item_remove = lambda req: removed.append(req.access_token) or {}
    other_lid = make_ledger("Has Plaid")
    # the revoke is best effort and uses the Item's own keys; fake_plaid_client stands in for that client
    db.add(PlaidItemModel(user_id=1, ledger_id=other_lid, item_id="doomed-item", status="active",
                          access_token_encrypted=plaid_crypto.encrypt_token("access-doomed")))
    db.commit()
    assert client.request("DELETE", f"/api/admin/ledgers/{other_lid}", json={"confirm_name": "Has Plaid"}).status_code == 204
    assert removed == ["access-doomed"]
    assert db.query(PlaidItemModel).filter_by(item_id="doomed-item").count() == 0


def test_deleting_a_ledger_still_works_when_plaid_revocation_fails(client, db, fake_plaid_client):
    from core import plaid_crypto
    from models.plaid_item import PlaidItemModel

    def boom(req):
        raise RuntimeError("Plaid is down")

    fake_plaid_client.item_remove = boom
    other_lid = make_ledger("Plaid Down")
    db.add(PlaidItemModel(user_id=1, ledger_id=other_lid, item_id="stuck-item", status="active",
                          access_token_encrypted=plaid_crypto.encrypt_token("access-stuck")))
    db.commit()
    assert client.request("DELETE", f"/api/admin/ledgers/{other_lid}", json={"confirm_name": "Plaid Down"}).status_code == 204


def test_deleting_a_ledger_leaves_no_orphans_anywhere_and_touches_nothing_in_other_ledgers(client, db):
    """Every table that hangs off a ledger (directly or through an account/bucket/trip/holding) is emptied
    of that ledger's rows, and the default ledger's rows are exactly as they were."""
    from sqlalchemy import text

    admin_id = 1
    doomed = make_ledger("Cascade Me")
    _add_member(client, doomed, admin_id)
    keep_acct = _account(client, "Keeper")  # default ledger data that must survive

    def populate(headers):
        acct = client.post("/api/accounts", json={"name": "Doomed Checking", "type": "Checking", "balance": 500}, headers=headers).json()
        client.post(f"/api/accounts/{acct['id']}/history", json={"balance": 450, "recorded_at": "2026-08-01T00:00:00"}, headers=headers)
        client.post("/api/expenses/transactions", json={"account_id": acct["id"], "date": "2026-09-01", "description": "x",
                                                        "amount": 5, "kind": "expense"}, headers=headers)
        inv = client.post("/api/accounts", json={"name": "Doomed Brokerage", "type": "Stocks", "balance": 0, "is_investment": True}, headers=headers).json()
        client.post(f"/api/investments/{inv['id']}/lots", json={"ticker": "VTI", "shares": 1, "price_per_share": 10, "acquired_on": "2026-01-01"}, headers=headers)
        client.post("/api/buckets", json={"name": "Doomed Bucket", "is_split_routing": False, "global_weight": 0,
                                          "seeds": [{"account_name": "Doomed Checking", "amount": 100}],
                                          "allocations": [{"account_name": "Doomed Checking", "percentage": 10}]}, headers=headers)
        client.post("/api/trips", json={"name": "Doomed Trip", "start_date": "2026-09-01", "end_date": "2026-09-09",
                                        "account_ids": [acct["id"]]}, headers=headers)
        cat = client.post("/api/expenses/categories", json={"name": "Doomed Cat", "kind": "expense"}, headers=headers).json()
        client.post("/api/expenses/category-rules", json={"pattern": "doomed", "category_id": cat["id"]}, headers=headers)
        client.post("/api/expenses/budgets", json={"name": "Doomed Budget", "category_ids": [cat["id"]], "monthly_limit": 50}, headers=headers)
        client.post("/api/expenses/ignore-description", json={"description": "doomed junk"}, headers=headers)

    populate(_h(doomed))
    default_before = {
        t: db.execute(text(f"SELECT COUNT(*) FROM {t} WHERE ledger_id != :l"), {"l": doomed}).scalar()
        for t in ("accounts", "categories", "category_rules")
    }

    assert client.request("DELETE", f"/api/admin/ledgers/{doomed}", json={"confirm_name": "Cascade Me"}).status_code == 204
    db.expire_all()

    ledger_tables = ("accounts", "categories", "category_rules", "ignore_rules", "plaid_category_map", "buckets",
                     "trips", "plaid_items", "recurring_dismissals", "budget_categories", "ledger_members",
                     "trip_bucket_deductions", "ledger_join_requests")
    for t in ledger_tables:
        assert db.execute(text(f"SELECT COUNT(*) FROM {t} WHERE ledger_id = :l"), {"l": doomed}).scalar() == 0, t
    # rows that hang off those, via accounts / buckets / trips / holdings / budget categories
    orphan_checks = {
        "transactions": "account_id NOT IN (SELECT id FROM accounts)",
        "balance_history": "account_id NOT IN (SELECT id FROM accounts)",
        "holdings": "account_id NOT IN (SELECT id FROM accounts)",
        "investment_lots": "holding_id NOT IN (SELECT id FROM holdings)",
        "bucket_seeds": "bucket_id NOT IN (SELECT id FROM buckets)",
        "bucket_allocations": "bucket_id NOT IN (SELECT id FROM buckets)",
        "trip_accounts": "trip_id NOT IN (SELECT id FROM trips)",
        "budget_amounts": "budget_category_id NOT IN (SELECT id FROM budget_categories)",
        "budget_category_members": "budget_category_id NOT IN (SELECT id FROM budget_categories)",
    }
    for table, orphan in orphan_checks.items():
        assert db.execute(text(f"SELECT COUNT(*) FROM {table} WHERE {orphan}")).scalar() == 0, f"{table} left orphans"
    # nothing of the surviving ledger was touched
    for t, n in default_before.items():
        assert db.execute(text(f"SELECT COUNT(*) FROM {t} WHERE ledger_id != :l"), {"l": doomed}).scalar() == n, t
        assert n > 0, f"{t}: the surviving ledger should have had rows to compare"
    assert [a["id"] for a in _accounts(client)] == [keep_acct["id"]]
