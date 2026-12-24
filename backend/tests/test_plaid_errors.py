"""The classifier decides what a Plaid failure means; a wrong answer means a member told to do something pointless, or a bank left
broken in silence. Every code in the table is checked, plus the shapes an error arrives in."""
import json
import random
import socket
from datetime import timedelta

import plaid
import pytest

from core import plaid_errors as pe


def _api(code=None, status=400, message="boom", body=None):
    exc = plaid.ApiException(status=status, reason=message)
    exc.body = json.dumps(body if body is not None else ({"error_code": code, "error_message": message} if code else {}))
    return exc


@pytest.mark.parametrize("code", [
    "INSTITUTION_DOWN", "INSTITUTION_NOT_RESPONDING", "INSTITUTION_NOT_AVAILABLE", "PLANNED_MAINTENANCE", "INTERNAL_SERVER_ERROR",
    "PRODUCT_NOT_READY", "RATE_LIMIT_EXCEEDED", "TRANSACTIONS_SYNC_LIMIT", "TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION",
])
def test_transient_codes_are_retried_by_the_server_and_ask_nothing_of_the_member(code):
    g = pe.classify(_api(code)).guidance
    assert (g.health, g.action, g.auto_retry) == (pe.DELAYED, pe.ACTION_NONE, True)


@pytest.mark.parametrize("code", [
    "ITEM_LOGIN_REQUIRED", "ITEM_LOCKED", "INVALID_CREDENTIALS", "INVALID_MFA", "NO_ACCOUNTS", "USER_SETUP_REQUIRED", "MFA_NOT_SUPPORTED",
    "ACCESS_NOT_GRANTED", "ADDITIONAL_CONSENT_REQUIRED",
])
def test_codes_that_need_the_member_offer_the_in_place_repair_and_stop_auto_retry(code):
    g = pe.classify(_api(code)).guidance
    assert (g.health, g.action, g.auto_retry) == (pe.NEEDS_LOGIN, pe.ACTION_REPAIR, False)
    assert g.steps and all(s.strip() for s in g.steps)


def test_expiring_consent_has_its_own_state_but_the_same_repair():
    g = pe.guidance_for("PENDING_EXPIRATION")
    assert (g.health, g.action) == (pe.EXPIRING, pe.ACTION_REPAIR)


@pytest.mark.parametrize("code", ["USER_PERMISSION_REVOKED", "ITEM_NOT_FOUND", "INVALID_ACCESS_TOKEN", "ITEM_NOT_SUPPORTED", "INSTITUTION_NO_LONGER_SUPPORTED"])
def test_revoked_links_cannot_be_repaired_only_connected_again(code):
    g = pe.classify(_api(code)).guidance
    assert (g.health, g.action, g.auto_retry) == (pe.REVOKED, pe.ACTION_RELINK, False)


@pytest.mark.parametrize("code", ["INVALID_API_KEYS", "INVALID_CLIENT_ID", "INVALID_SECRET", "UNAUTHORIZED_ENVIRONMENT", "UNAUTHORIZED_PRODUCT", "INVALID_PRODUCT"])
def test_server_configuration_problems_go_to_the_admin(code):
    g = pe.classify(_api(code)).guidance
    assert (g.health, g.action) == (pe.CONFIG, pe.ACTION_ADMIN)


def test_an_unlisted_code_is_treated_as_transient_with_a_manual_retry_never_as_fatal():
    c = pe.classify(_api("SOMETHING_NEW_FROM_PLAID"))
    assert c.code == "SOMETHING_NEW_FROM_PLAID"
    assert (c.guidance.health, c.guidance.auto_retry) == (pe.DELAYED, True)


def test_a_ledger_with_no_plaid_keys_is_a_configuration_problem_for_the_admin_not_an_unknown_error():
    # Found on a device: "Try again now" on a bank in a ledger whose keys were removed read as "Sync ran into a problem".
    from fastapi import HTTPException
    c = pe.classify(HTTPException(status_code=400, detail="Plaid isn't set up for this ledger yet \u2014 ask your admin to add Plaid keys for it."))
    assert c.code == "NOT_CONFIGURED"
    assert (c.guidance.health, c.guidance.action, c.guidance.auto_retry) == (pe.CONFIG, pe.ACTION_ADMIN, False)
    # an unrelated 400 is not mistaken for it
    assert pe.classify(HTTPException(status_code=400, detail="This Plaid item is disconnected.")).code == "UNKNOWN"


def test_the_message_plaid_sent_is_kept_but_is_never_the_main_text():
    c = pe.classify(_api("ITEM_LOGIN_REQUIRED", message="the login details of this item have changed"))
    assert "login details" in c.message
    assert "login details" not in c.guidance.title and "login details" not in c.guidance.what


def test_a_wrapped_exception_is_unwrapped_to_the_plaid_error_underneath():
    # services/plaid_sync_service.py raises RuntimeError("Plaid transactions_sync failed: ...") from e
    try:
        try:
            raise _api("ITEM_LOGIN_REQUIRED")
        except plaid.ApiException as e:
            raise RuntimeError("Plaid transactions_sync failed") from e
    except RuntimeError as wrapped:
        assert pe.classify(wrapped).code == "ITEM_LOGIN_REQUIRED"


@pytest.mark.parametrize("status,expected", [(401, "INVALID_API_KEYS"), (403, "INVALID_API_KEYS"), (429, "RATE_LIMIT_EXCEEDED"), (500, "INTERNAL_SERVER_ERROR"), (503, "INTERNAL_SERVER_ERROR")])
def test_an_error_with_no_body_is_judged_by_its_http_status(status, expected):
    assert pe.classify(_api(None, status=status, body={})).code == expected


def test_an_unparseable_body_does_not_crash_the_classifier():
    exc = plaid.ApiException(status=502, reason="bad gateway")
    exc.body = "<html>502</html>"
    assert pe.classify(exc).code == "INTERNAL_SERVER_ERROR"


def test_network_trouble_is_transient():
    assert pe.classify(ConnectionError("connection reset")).code == "NETWORK"
    assert pe.classify(socket.gaierror("name resolution failed")).guidance.health == pe.DELAYED
    assert pe.classify(TimeoutError("read timed out")).code == "TIMEOUT"


def test_an_unrelated_exception_is_unknown_and_retried_not_hidden():
    c = pe.classify(ValueError("oops"))
    assert (c.code, c.guidance.health, c.guidance.action) == ("UNKNOWN", pe.DELAYED, pe.ACTION_RETRY)


def test_guidance_is_complete_for_every_code():
    for code, g in pe._BY_CODE.items():
        assert g.title and g.what and g.steps, code
        assert g.health in {pe.DELAYED, pe.NEEDS_LOGIN, pe.EXPIRING, pe.REVOKED, pe.CONFIG}, code
        assert g.action in {pe.ACTION_NONE, pe.ACTION_RETRY, pe.ACTION_REPAIR, pe.ACTION_RELINK, pe.ACTION_ADMIN}, code


def test_backoff_doubles_from_five_minutes_and_is_capped_at_six_hours():
    rng = random.Random(1)
    minutes = [pe.backoff(n, rng).total_seconds() / 60 for n in range(1, 12)]
    nominal = [5, 10, 20, 40, 80, 160, 320, 360, 360, 360, 360]
    for got, want in zip(minutes, nominal):
        assert want * 0.8 - 0.01 <= got <= want * 1.2 + 0.01, (got, want)
    assert max(minutes) <= 360 * 1.2 + 0.01


def test_backoff_has_jitter_so_banks_do_not_retry_in_lockstep_and_never_goes_below_a_minute():
    seen = {round(pe.backoff(3).total_seconds()) for _ in range(30)}
    assert len(seen) > 5
    assert pe.backoff(0) >= timedelta(minutes=1) and pe.backoff(-5) >= timedelta(minutes=1)
