"""Bank connection health: what happens to a link when Plaid or the bank misbehaves, and how it comes back. Every Plaid call is a
monkeypatched fake; nothing here reaches Plaid. Times are passed in so backoff and probing are exact."""
import json
from datetime import datetime, timedelta

import plaid
import pytest
from cryptography.fernet import Fernet

from core import config, plaid_crypto
from core import plaid_errors as pe
from models.account import AccountModel
from models.plaid_item import PlaidItemEventModel, PlaidItemModel
from services import plaid_health_service as hs
from services import plaid_sync_service
from ledger_helpers import ledger_of

T0 = datetime(2026, 10, 6, 12, 0, 0)


@pytest.fixture(autouse=True)
def _encryption_key(monkeypatch):
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())


@pytest.fixture(autouse=True)
def _quiet_plaid(fake_plaid_client):
    fake_plaid_client.accounts_get = lambda req: {"accounts": []}
    fake_plaid_client.transactions_sync = lambda req: {"added": [], "modified": [], "removed": [], "has_more": False, "next_cursor": "c1"}
    fake_plaid_client.item_get = lambda req: {"item": {"error": None, "consent_expiration_time": None}}


def _err(code, status=400, message="a message from plaid"):
    exc = plaid.ApiException(status=status, reason=message)
    exc.body = json.dumps({"error_code": code, "error_message": message, "error_type": "ITEM_ERROR"})
    return exc


def _raise(code):
    def f(req):
        raise _err(code)
    return f


def _item(db, user_id, item_id="item-1", token="tok-1", **kw):
    item = PlaidItemModel(user_id=user_id, ledger_id=ledger_of(user_id), item_id=item_id, access_token_encrypted=plaid_crypto.encrypt_token(token),
                          institution_name="Platypus Bank", status="active", **kw)
    db.add(item)
    db.commit()
    db.add(AccountModel(user_id=user_id, ledger_id=ledger_of(user_id), name=f"Checking {item_id}", type="checking", balance=0.0, is_plaid_linked=True,
                        plaid_item_id=item.id, plaid_account_id=f"acc-{item_id}"))
    db.commit()
    db.refresh(item)
    return item


def _probe(db, item, now):
    found = hs.probe(db, item, now)
    db.commit()
    return found


def _events(db, item):
    db.expire_all()
    return [e.kind for e in db.query(PlaidItemEventModel).filter(PlaidItemEventModel.item_id == item.id).order_by(PlaidItemEventModel.id)]


def _fresh(db, item):
    db.expire_all()
    return db.query(PlaidItemModel).filter(PlaidItemModel.id == item.id).one()


# ---------------------------------------------------------------- transient trouble ------------------------------------------------

def test_a_transient_failure_marks_the_bank_delayed_and_schedules_a_retry_in_about_five_minutes(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.transactions_sync = _raise("INSTITUTION_DOWN")
    with pytest.raises(Exception):
        hs.sync_item_tracked(db, item, T0)
    item = _fresh(db, item)
    assert (item.health, item.error_code, item.failure_count, item.status) == (pe.DELAYED, "INSTITUTION_DOWN", 1, "error")
    assert item.first_failed_at == T0
    assert timedelta(minutes=4) <= item.next_retry_at - T0 <= timedelta(minutes=6)
    assert _events(db, item) == ["failed"]


def test_repeated_failures_back_off_longer_each_time_and_do_not_spam_the_timeline(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.transactions_sync = _raise("INSTITUTION_NOT_RESPONDING")
    gaps = []
    now = T0
    for _ in range(5):
        with pytest.raises(Exception):
            hs.sync_item_tracked(db, item, now)
        item = _fresh(db, item)
        gaps.append(item.next_retry_at - now)
        now = item.next_retry_at
    assert gaps == sorted(gaps) and gaps[-1] > gaps[0] * 8
    assert item.failure_count == 5
    assert _events(db, item) == ["failed"]            # one entry for the kind of trouble, not one per retry


def test_a_transient_failure_that_lasts_a_day_is_flagged_as_needing_attention(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.transactions_sync = _raise("INSTITUTION_DOWN")
    with pytest.raises(Exception):
        hs.sync_item_tracked(db, item, T0)
    item = _fresh(db, item)
    assert hs.describe(item, T0 + timedelta(hours=2))["attention"] is False       # a passing hiccup is not alarming
    assert hs.describe(item, T0 + timedelta(hours=25))["attention"] is True


def test_a_later_success_clears_everything_and_records_the_recovery(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.transactions_sync = _raise("INSTITUTION_DOWN")
    with pytest.raises(Exception):
        hs.sync_item_tracked(db, item, T0)
    fake_plaid_client.transactions_sync = lambda req: {"added": [], "modified": [], "removed": [], "has_more": False, "next_cursor": "c2"}
    hs.sync_item_tracked(db, _fresh(db, item), T0 + timedelta(minutes=6))
    item = _fresh(db, item)
    assert (item.health, item.failure_count, item.error_code, item.next_retry_at, item.first_failed_at, item.status) == (pe.HEALTHY, 0, None, None, None, "active")
    assert item.last_success_at == T0 + timedelta(minutes=6)
    assert _events(db, item) == ["failed", "recovered"]


def test_the_scheduler_leaves_a_delayed_bank_alone_until_its_retry_time(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    calls = []
    def sync(req):
        calls.append(1)
        raise _err("INSTITUTION_DOWN")
    fake_plaid_client.transactions_sync = sync
    hs.run_due_items(T0)
    assert len(calls) == 1
    retry_at = _fresh(db, item).next_retry_at
    hs.run_due_items(T0 + timedelta(minutes=1))
    assert len(calls) == 1                                                       # too soon: nothing was asked of the bank
    hs.run_due_items(retry_at + timedelta(seconds=1))
    assert len(calls) == 2


def test_a_network_failure_on_our_side_is_retried_not_blamed_on_the_bank(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    def down(req):
        raise ConnectionError("network unreachable")
    fake_plaid_client.transactions_sync = down
    with pytest.raises(Exception):
        hs.sync_item_tracked(db, item, T0)
    item = _fresh(db, item)
    assert (item.health, item.error_code) == (pe.DELAYED, "NETWORK")


# ---------------------------------------------------------------- needs the member, and healing by itself --------------------------

def test_a_login_required_bank_stops_syncing_and_is_only_probed(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    sync_calls, probe_calls = [], []
    def sync(req):
        sync_calls.append(1)
        raise _err("ITEM_LOGIN_REQUIRED")
    state = {"broken": False}
    def get(req):
        probe_calls.append(1)
        if not state["broken"]:
            return {"item": {"error": None, "consent_expiration_time": None}}     # the first look is clean; the sync finds the problem
        return {"item": {"error": {"error_code": "ITEM_LOGIN_REQUIRED", "error_message": "still needs login"}, "consent_expiration_time": None}}
    fake_plaid_client.transactions_sync = sync
    fake_plaid_client.item_get = get
    hs.run_due_items(T0)
    state["broken"] = True
    item = _fresh(db, item)
    assert (item.health, item.status) == (pe.NEEDS_LOGIN, "error")
    assert item.next_retry_at - T0 == pe.PROBE_EVERY
    n_probe_before = len(probe_calls)
    hs.run_due_items(T0 + timedelta(hours=1))                       # not due: neither sync nor probe
    assert len(sync_calls) == 1 and len(probe_calls) == n_probe_before
    hs.run_due_items(T0 + pe.PROBE_EVERY + timedelta(minutes=1))    # due: probed, never synced against a bank that will refuse it
    assert len(sync_calls) == 1 and len(probe_calls) == n_probe_before + 1
    assert _fresh(db, item).health == pe.NEEDS_LOGIN


def test_a_login_required_bank_heals_itself_when_plaid_stops_reporting_the_problem(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.transactions_sync = _raise("ITEM_LOGIN_REQUIRED")
    hs.run_due_items(T0)
    assert _fresh(db, item).health == pe.NEEDS_LOGIN
    # The bank fixes its side (or the member signed in elsewhere): item/get is clean and a sync works again.
    fake_plaid_client.transactions_sync = lambda req: {"added": [], "modified": [], "removed": [], "has_more": False, "next_cursor": "c9"}
    summary = hs.run_due_items(T0 + pe.PROBE_EVERY + timedelta(minutes=1))
    item = _fresh(db, item)
    assert (item.health, item.status, item.failure_count) == (pe.HEALTHY, "active", 0)
    assert summary["probed"] == 1 and summary["synced"] == 1
    assert _events(db, item) == ["failed", "probe", "recovered"]


def test_a_clear_probe_does_not_claim_health_until_a_sync_actually_works(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.transactions_sync = _raise("ITEM_LOGIN_REQUIRED")
    hs.run_due_items(T0)
    hs.run_due_items(T0 + pe.PROBE_EVERY + timedelta(minutes=1))     # item/get is clean, but the sync still fails
    item = _fresh(db, item)
    assert item.health == pe.NEEDS_LOGIN                              # the app keeps telling the truth


def test_an_unreachable_probe_changes_nothing(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.transactions_sync = _raise("ITEM_LOGIN_REQUIRED")
    hs.run_due_items(T0)
    def down(req):
        raise ConnectionError("no route to plaid")
    fake_plaid_client.item_get = down
    found = _probe(db, _fresh(db, item), T0 + pe.PROBE_EVERY)
    assert found == "unreachable"
    assert _fresh(db, item).health == pe.NEEDS_LOGIN


# ---------------------------------------------------------------- revoked and misconfigured -----------------------------------------

def test_a_revoked_link_is_never_touched_again(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    calls = []
    def sync(req):
        calls.append("sync")
        raise _err("USER_PERMISSION_REVOKED")
    fake_plaid_client.transactions_sync = sync
    fake_plaid_client.item_get = lambda req: calls.append("probe") or {"item": {}}
    hs.run_due_items(T0)
    item = _fresh(db, item)
    assert (item.health, item.next_retry_at) == (pe.REVOKED, None)
    asked = list(calls)
    hs.run_due_items(T0 + timedelta(days=30))
    assert calls == asked                                            # never touched again
    assert hs.describe(item, T0)["action"] == pe.ACTION_RELINK


def test_bad_server_keys_are_reported_as_a_configuration_problem(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.transactions_sync = _raise("INVALID_API_KEYS")
    hs.run_due_items(T0)
    item = _fresh(db, item)
    d = hs.describe(item, T0)
    assert (item.health, d["action"], d["attention"]) == (pe.CONFIG, pe.ACTION_ADMIN, True)


def test_item_get_saying_the_link_is_gone_marks_it_revoked(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.item_get = _raise("ITEM_NOT_FOUND")
    assert _probe(db, item, T0) == "error"
    assert _fresh(db, item).health == pe.REVOKED


# ---------------------------------------------------------------- consent that is about to end -------------------------------------

def test_a_bank_whose_access_ends_within_two_weeks_is_flagged_but_keeps_syncing(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.item_get = lambda req: {"item": {"error": None, "consent_expiration_time": T0 + timedelta(days=10)}}
    summary = hs.run_due_items(T0)
    item = _fresh(db, item)
    assert item.health == pe.EXPIRING and item.consent_expires_at == T0 + timedelta(days=10)
    assert summary["synced"] == 1                                    # still works; the warning is early
    d = hs.describe(item, T0)
    assert (d["action"], d["attention"]) == (pe.ACTION_REPAIR, True)
    hs.sync_item_tracked(db, item, T0 + timedelta(hours=1))
    assert _fresh(db, item).health == pe.EXPIRING                    # a good sync does not hide an approaching deadline


def test_a_far_off_expiry_is_not_a_warning_and_a_reconfirmation_clears_one(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.item_get = lambda req: {"item": {"error": None, "consent_expiration_time": T0 + timedelta(days=200)}}
    _probe(db, item, T0)
    assert _fresh(db, item).health == pe.HEALTHY
    fake_plaid_client.item_get = lambda req: {"item": {"error": None, "consent_expiration_time": T0 + timedelta(days=5)}}
    _probe(db, _fresh(db, item), T0 + timedelta(days=1))
    assert _fresh(db, item).health == pe.EXPIRING
    fake_plaid_client.item_get = lambda req: {"item": {"error": None, "consent_expiration_time": T0 + timedelta(days=370)}}
    _probe(db, _fresh(db, item), T0 + timedelta(days=2))
    assert _fresh(db, item).health == pe.HEALTHY


def test_a_healthy_bank_is_asked_for_its_own_state_about_twice_a_day_not_every_run(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    asked = []
    fake_plaid_client.item_get = lambda req: asked.append(1) or {"item": {"error": None, "consent_expiration_time": None}}
    hs.run_due_items(T0)
    hs.run_due_items(T0 + timedelta(minutes=30))
    hs.run_due_items(T0 + timedelta(hours=6))
    assert len(asked) == 1
    hs.run_due_items(T0 + timedelta(hours=13))
    assert len(asked) == 2


def test_a_problem_only_item_get_can_see_is_caught_before_the_next_sync_fails(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    syncs = []
    fake_plaid_client.transactions_sync = lambda req: syncs.append(1) or {"added": [], "modified": [], "removed": [], "has_more": False, "next_cursor": "c"}
    fake_plaid_client.item_get = lambda req: {"item": {"error": {"error_code": "ITEM_LOGIN_REQUIRED", "error_message": "x"}, "consent_expiration_time": None}}
    hs.run_due_items(T0)
    assert _fresh(db, item).health == pe.NEEDS_LOGIN and syncs == []


# ---------------------------------------------------------------- bookkeeping --------------------------------------------------

def test_disconnected_banks_are_skipped(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    item.status = "disconnected"
    db.commit()
    assert hs.should_act(item, T0) == "skip"
    assert hs.describe(item, T0)["health"] == pe.DISCONNECTED


def test_the_timeline_keeps_only_the_latest_fifty_events(db, test_user_id):
    item = _item(db, test_user_id)
    for i in range(70):
        hs.add_event(db, item, "failed", "X", f"event {i}", T0 + timedelta(minutes=i))
    db.commit()
    events = hs.list_events(db, item.id)
    assert len(events) == hs.EVENTS_KEPT and events[0].message == "event 69"


def test_two_scheduler_runs_never_overlap(db, test_user_id):
    assert hs._run_lock.acquire(blocking=False)
    try:
        assert hs.run_due_items(T0) == {"skipped": True}
    finally:
        hs._run_lock.release()


def test_one_banks_crash_does_not_stop_the_others(db, fake_plaid_client, test_user_id):
    bad = _item(db, test_user_id, item_id="item-bad", token="tok-bad")
    good = _item(db, test_user_id, item_id="item-good", token="tok-good")
    def sync(req):
        if req.access_token == "tok-bad":
            raise ValueError("a bug in one bank's data")
        return {"added": [], "modified": [], "removed": [], "has_more": False, "next_cursor": "ok"}
    fake_plaid_client.transactions_sync = sync
    summary = hs.run_due_items(T0)
    assert summary["synced"] == 1 and summary["failed"] == 1
    assert _fresh(db, good).health == pe.HEALTHY
    assert _fresh(db, bad).health == pe.DELAYED and _fresh(db, bad).error_code == "UNKNOWN"


def test_the_old_scheduler_entry_point_still_runs_the_new_logic(db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.transactions_sync = _raise("INSTITUTION_DOWN")
    plaid_sync_service.run_plaid_sync_all()
    assert _fresh(db, item).health == pe.DELAYED


# ---------------------------------------------------------------- the API --------------------------------------------------------

def test_items_carry_their_health_and_plain_language_guidance(client, db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.transactions_sync = _raise("ITEM_LOGIN_REQUIRED")
    hs.run_due_items(T0)
    body = client.get("/api/plaid/items").json()[0]
    assert body["health"] == "needs_login" and body["action"] == "repair" and body["attention"] is True
    assert body["health_title"] and body["health_what"] and len(body["health_steps"]) >= 2
    assert "ITEM_LOGIN_REQUIRED" not in body["health_title"] + body["health_what"]     # raw codes are for the details view only
    assert body["error_code"] == "ITEM_LOGIN_REQUIRED" and body["next_retry_at"]


def test_manual_sync_failure_says_what_happened_in_plain_words(client, db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.transactions_sync = _raise("INSTITUTION_DOWN")
    resp = client.post(f"/api/plaid/items/{item.id}/sync")
    assert resp.status_code == 400
    assert "bank is down" in resp.json()["detail"] and "{" not in resp.json()["detail"]


def test_try_again_ignores_the_retry_delay_and_returns_the_state_never_an_error(client, db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.transactions_sync = _raise("INSTITUTION_DOWN")
    hs.run_due_items()                                               # now delayed, next retry minutes away
    assert _fresh(db, item).next_retry_at is not None
    ok = lambda req: {"added": [], "modified": [], "removed": [], "has_more": False, "next_cursor": "c"}
    fake_plaid_client.transactions_sync = ok
    resp = client.post(f"/api/plaid/items/{item.id}/check")
    assert resp.status_code == 200 and resp.json()["health"] == "healthy"
    fake_plaid_client.transactions_sync = _raise("INSTITUTION_DOWN")
    again = client.post(f"/api/plaid/items/{item.id}/check")
    assert again.status_code == 200 and again.json()["health"] == "delayed"
    assert "retry_now" in _events(db, item)


def test_try_again_on_a_bank_waiting_for_the_member_probes_it_without_hammering_it(client, db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.transactions_sync = _raise("ITEM_LOGIN_REQUIRED")
    hs.run_due_items()
    syncs = []
    fake_plaid_client.transactions_sync = lambda req: syncs.append(1) or _raise("ITEM_LOGIN_REQUIRED")(req)
    fake_plaid_client.item_get = lambda req: {"item": {"error": {"error_code": "ITEM_LOGIN_REQUIRED", "error_message": "x"}, "consent_expiration_time": None}}
    body = client.post(f"/api/plaid/items/{item.id}/check").json()
    assert body["health"] == "needs_login" and syncs == []


def test_repair_gives_an_update_mode_token_for_the_same_item_with_no_new_products(client, db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id, token="the-access-token")
    fake_plaid_client.transactions_sync = _raise("ITEM_LOGIN_REQUIRED")
    hs.run_due_items()
    seen = {}
    def make(req):
        seen["req"] = req
        return {"link_token": "link-update-1"}
    fake_plaid_client.link_token_create = make
    resp = client.post(f"/api/plaid/items/{item.id}/repair-link-token")
    assert resp.status_code == 200 and resp.json()["link_token"] == "link-update-1"
    req = seen["req"]
    assert req.access_token == "the-access-token"               # update mode: the existing link
    assert not getattr(req, "products", None)                    # nothing new is requested
    assert db.query(PlaidItemModel).count() == 1                 # and no second connection was created


def test_a_revoked_link_cannot_be_repaired_only_connected_again(client, db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.transactions_sync = _raise("USER_PERMISSION_REVOKED")
    hs.run_due_items()
    resp = client.post(f"/api/plaid/items/{item.id}/repair-link-token")
    assert resp.status_code == 400 and "Connect the bank again" in resp.json()["detail"]


def test_after_the_member_signs_in_again_the_same_item_syncs_and_recovers(client, db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.transactions_sync = _raise("ITEM_LOGIN_REQUIRED")
    hs.run_due_items()
    fake_plaid_client.transactions_sync = lambda req: {"added": [], "modified": [], "removed": [], "has_more": False, "next_cursor": "after-repair"}
    body = client.post(f"/api/plaid/items/{item.id}/repaired").json()
    assert body["id"] == item.id and body["health"] == "healthy" and body["status"] == "active"
    assert _fresh(db, item).cursor == "after-repair"
    assert _events(db, item) == ["failed", "repaired", "recovered"]


def test_repaired_reports_a_bank_that_is_still_not_fine_instead_of_pretending(client, db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.transactions_sync = _raise("ITEM_LOGIN_REQUIRED")
    hs.run_due_items()
    fake_plaid_client.item_get = lambda req: {"item": {"error": {"error_code": "ITEM_LOGIN_REQUIRED", "error_message": "x"}, "consent_expiration_time": None}}
    resp = client.post(f"/api/plaid/items/{item.id}/repaired")
    assert resp.status_code == 200 and resp.json()["health"] == "needs_login"


def test_repairing_an_expiring_login_reads_the_new_consent_date(client, db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    soon = datetime.utcnow() + timedelta(days=3)
    fake_plaid_client.item_get = lambda req: {"item": {"error": None, "consent_expiration_time": soon}}
    hs.run_due_items()
    assert _fresh(db, item).health == pe.EXPIRING
    later = datetime.utcnow() + timedelta(days=365)
    fake_plaid_client.item_get = lambda req: {"item": {"error": None, "consent_expiration_time": later}}
    body = client.post(f"/api/plaid/items/{item.id}/repaired").json()
    assert body["health"] == "healthy"


def test_the_events_endpoint_lists_what_happened_newest_first(client, db, fake_plaid_client, test_user_id):
    item = _item(db, test_user_id)
    fake_plaid_client.transactions_sync = _raise("INSTITUTION_DOWN")
    hs.run_due_items()
    fake_plaid_client.transactions_sync = lambda req: {"added": [], "modified": [], "removed": [], "has_more": False, "next_cursor": "c"}
    client.post(f"/api/plaid/items/{item.id}/check")
    kinds = [e["kind"] for e in client.get(f"/api/plaid/items/{item.id}/events").json()]
    assert kinds[:2] == ["recovered", "retry_now"] or kinds[0] == "recovered"
    assert "failed" in kinds
    failed = [e for e in client.get(f"/api/plaid/items/{item.id}/events").json() if e["kind"] == "failed"][0]
    assert failed["title"] == "Your bank is down for the moment" and failed["code"] == "INSTITUTION_DOWN"
