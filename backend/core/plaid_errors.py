"""What a Plaid failure means, and what to do about it.

Every failure on a bank link (a sync, a balance refresh, an ``item/get`` check) ends up here to be classified, so the app can say something
useful instead of printing raw JSON, and the scheduler can decide whether to retry, wait for the member, or stop.

Four kinds of trouble, because they need four different responses:

* ``delayed``     — transient: the bank or Plaid is having a bad moment. Nobody needs to do anything; the server retries by itself with a
  growing delay and the member is only told if it lasts.
* ``needs_login`` — the bank wants the member back (new password, a security question, expired or new consent). Plaid does not let a server do
  this silently, so the member repairs it in place with Plaid Link's *update mode*, on the same bank link (no new connection is used up).
* ``revoked``     — the link is gone (access withdrawn, item removed). It cannot be repaired; a new link is needed, and the app re-attaches the
  existing accounts to it.
* ``config``      — the Plaid keys or products on this server are wrong. Only an admin can fix it.

Only the classification lives here. Where it is stored and when to retry are in ``services/plaid_health_service.py``.
"""
from __future__ import annotations

import json
import random
import socket
from dataclasses import dataclass
from datetime import timedelta
from typing import Optional, Tuple

import plaid

HEALTHY = "healthy"
DELAYED = "delayed"
NEEDS_LOGIN = "needs_login"
EXPIRING = "expiring"
REVOKED = "revoked"
CONFIG = "config"
DISCONNECTED = "disconnected"

# What the app should offer for each state.
ACTION_NONE = "none"        # nothing to do, the server is handling it
ACTION_RETRY = "retry"      # "Try again now"
ACTION_REPAIR = "repair"    # open Plaid Link in update mode
ACTION_RELINK = "relink"    # connect the bank again; existing accounts are re-attached
ACTION_ADMIN = "admin"      # ask the instance admin


@dataclass(frozen=True)
class Guidance:
    health: str
    title: str
    what: str
    steps: Tuple[str, ...]
    action: str
    auto_retry: bool  # does the server keep trying by itself?


@dataclass(frozen=True)
class Classified:
    code: str            # Plaid's error_code, or one of ours (NETWORK, TIMEOUT, UNKNOWN)
    guidance: Guidance
    message: str         # Plaid's own message (kept short; never shown as the main text)


_TRANSIENT_WHAT = "Your bank, or Plaid, is not answering properly right now. This usually clears up on its own."
_TRANSIENT_STEPS = ("There is nothing to do.", "MoneyMan keeps trying in the background and will catch up as soon as it works.")

_TRANSIENT = Guidance(DELAYED, "Your bank is slow to respond", _TRANSIENT_WHAT, _TRANSIENT_STEPS, ACTION_NONE, True)

_LOGIN = Guidance(
    NEEDS_LOGIN,
    "Your bank needs you to sign in again",
    "The bank has asked for fresh sign-in details, for example after a password change, a security prompt or expired access. "
    "Until then MoneyMan cannot get new transactions.",
    (
        "Tap Fix now.",
        "Sign in to your bank in the window that opens and finish any security check.",
        "That is all: your accounts and history stay as they are.",
    ),
    ACTION_REPAIR,
    False,
)

_CONSENT = Guidance(
    NEEDS_LOGIN,
    "Your bank needs you to confirm access",
    "The bank wants you to confirm what MoneyMan may read.",
    ("Tap Fix now.", "Sign in and confirm access in the window that opens."),
    ACTION_REPAIR,
    False,
)

_REVOKED = Guidance(
    REVOKED,
    "This bank connection was removed",
    "Access to this bank was withdrawn, from the bank's side or in Plaid, so it cannot be repaired. "
    "Your accounts and past transactions are safe.",
    (
        "Tap Connect again.",
        "Sign in to your bank. MoneyMan re-attaches your existing accounts to the new connection and skips transactions it already has.",
    ),
    ACTION_RELINK,
    False,
)

_CONFIG = Guidance(
    CONFIG,
    "The Plaid settings on this server need attention",
    "Plaid rejected this server's keys or the products it asked for, so no bank can sync until that is fixed.",
    (
        "Ask the person who runs this server to open Ledgers > Plaid keys and check the client ID, secret and environment.",
        "Then tap Try again.",
    ),
    ACTION_ADMIN,
    False,
)

_UNKNOWN = Guidance(
    DELAYED,
    "Sync ran into a problem",
    "Something unexpected stopped the last sync. MoneyMan will try again.",
    ("There is nothing to do yet.", "If it keeps happening for more than a day, tap Try again now, then open What happened for the exact message."),
    ACTION_RETRY,
    True,
)

# error_code -> guidance. Codes are Plaid's (https://plaid.com/docs/errors/); NETWORK/TIMEOUT/UNKNOWN are ours.
_BY_CODE = {
    # --- transient: wait and retry ---
    "INSTITUTION_DOWN": Guidance(DELAYED, "Your bank is down for the moment", _TRANSIENT_WHAT, _TRANSIENT_STEPS, ACTION_NONE, True),
    "INSTITUTION_NOT_RESPONDING": _TRANSIENT,
    "INSTITUTION_NOT_AVAILABLE": _TRANSIENT,
    "INSTITUTION_REGISTRATION_REQUIRED": _TRANSIENT,
    "PLANNED_MAINTENANCE": Guidance(DELAYED, "Your bank is under maintenance", _TRANSIENT_WHAT, _TRANSIENT_STEPS, ACTION_NONE, True),
    "INTERNAL_SERVER_ERROR": Guidance(DELAYED, "Plaid is having a problem", _TRANSIENT_WHAT, _TRANSIENT_STEPS, ACTION_NONE, True),
    "PRODUCT_NOT_READY": Guidance(
        DELAYED, "Your bank data is still being prepared",
        "Plaid is still collecting the first batch of data from your bank.", ("There is nothing to do.", "MoneyMan checks again shortly."),
        ACTION_NONE, True,
    ),
    "RATE_LIMIT_EXCEEDED": Guidance(DELAYED, "Too many requests, slowing down", _TRANSIENT_WHAT, _TRANSIENT_STEPS, ACTION_NONE, True),
    "TRANSACTIONS_SYNC_LIMIT": Guidance(DELAYED, "Too many requests, slowing down", _TRANSIENT_WHAT, _TRANSIENT_STEPS, ACTION_NONE, True),
    "TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION": _TRANSIENT,
    "NETWORK": Guidance(
        DELAYED, "Cannot reach Plaid",
        "This server could not reach Plaid. Your internet or a firewall on the server may be down for a moment.",
        _TRANSIENT_STEPS, ACTION_NONE, True,
    ),
    "TIMEOUT": Guidance(DELAYED, "Plaid took too long to answer", _TRANSIENT_WHAT, _TRANSIENT_STEPS, ACTION_NONE, True),
    # --- the member has to sign in again ---
    "ITEM_LOGIN_REQUIRED": _LOGIN,
    "ITEM_LOCKED": Guidance(
        NEEDS_LOGIN, "Your bank locked this login",
        "The bank locked the online login, often after too many wrong attempts.",
        ("Sign in on your bank's own website or app and unlock it there.", "Then come back and tap Fix now."), ACTION_REPAIR, False,
    ),
    "INVALID_CREDENTIALS": _LOGIN,
    "INVALID_MFA": _LOGIN,
    "INVALID_UPDATED_USERNAME": _LOGIN,
    "NO_ACCOUNTS": Guidance(
        NEEDS_LOGIN, "No accounts were found at your bank",
        "The bank login worked but showed no accounts MoneyMan can read.",
        ("Tap Fix now.", "Choose the accounts to share when your bank asks."), ACTION_REPAIR, False,
    ),
    "USER_SETUP_REQUIRED": Guidance(
        NEEDS_LOGIN, "Your bank needs you to finish setting up your account",
        "The bank requires a step on its own site, for example accepting new terms.",
        ("Sign in on your bank's website or app and finish what it asks.", "Then come back and tap Fix now."), ACTION_REPAIR, False,
    ),
    "MFA_NOT_SUPPORTED": _LOGIN,
    "ACCESS_NOT_GRANTED": _CONSENT,
    "ADDITIONAL_CONSENT_REQUIRED": _CONSENT,
    "PENDING_EXPIRATION": Guidance(
        EXPIRING, "Your bank access is about to expire",
        "Your bank only lets MoneyMan read your accounts until a set date, and that date is close.",
        ("Tap Fix now before it expires.", "Sign in and confirm access in the window that opens."), ACTION_REPAIR, False,
    ),
    # --- the link is gone ---
    "USER_PERMISSION_REVOKED": _REVOKED,
    "ITEM_NOT_FOUND": _REVOKED,
    "INVALID_ACCESS_TOKEN": _REVOKED,
    "ITEM_NOT_SUPPORTED": _REVOKED,
    "INSTITUTION_NO_LONGER_SUPPORTED": Guidance(
        REVOKED, "Plaid no longer supports this bank",
        "Plaid stopped supporting this institution, so it cannot be repaired.",
        ("Your accounts and past transactions are safe.", "Tap Connect again to see whether the bank is available another way."),
        ACTION_RELINK, False,
    ),
    # --- this server's Plaid setup ---
    "INVALID_API_KEYS": _CONFIG,
    "INVALID_CLIENT_ID": _CONFIG,
    "INVALID_SECRET": _CONFIG,
    "UNAUTHORIZED_ENVIRONMENT": _CONFIG,
    "UNAUTHORIZED_PRODUCT": _CONFIG,
    "INVALID_PRODUCT": _CONFIG,
    "PRODUCTS_NOT_SUPPORTED": _CONFIG,
    "ADDITIONAL_PRODUCT_NOT_ENABLED": _CONFIG,
    # Ours: no Plaid keys can be found for this bank's ledger (the keys were removed, or the ledger points at none).
    "NOT_CONFIGURED": Guidance(
        CONFIG, "Plaid is not set up for this ledger",
        "This ledger has no Plaid keys right now, so no bank in it can sync until that is fixed.",
        ("Ask the person who runs this server to open Ledgers > Plaid keys and give this ledger a set of keys.", "Then tap Try again."),
        ACTION_ADMIN, False,
    ),
    "UNKNOWN": _UNKNOWN,
}


def guidance_for(code: Optional[str]) -> Guidance:
    return _BY_CODE.get((code or "UNKNOWN").upper(), _UNKNOWN)


def _body_of(exc: BaseException) -> dict:
    raw = getattr(exc, "body", None)
    if not raw:
        return {}
    try:
        data = json.loads(raw) if isinstance(raw, (str, bytes)) else dict(raw)
        return data if isinstance(data, dict) else {}
    except (ValueError, TypeError):
        return {}


def _find_api_exception(exc: BaseException) -> Optional[plaid.ApiException]:
    """The sync code wraps Plaid's exception (``raise RuntimeError(...) from e``); walk back to the original."""
    seen = 0
    while exc is not None and seen < 6:
        if isinstance(exc, plaid.ApiException):
            return exc
        exc = exc.__cause__ or exc.__context__
        seen += 1
    return None


def _is_network(exc: BaseException) -> bool:
    seen = 0
    while exc is not None and seen < 6:
        name = type(exc).__module__ + "." + type(exc).__name__
        if isinstance(exc, (socket.timeout, TimeoutError, ConnectionError, socket.gaierror)):
            return True
        if name.startswith(("urllib3.", "requests.", "http.client.")):
            return True
        exc = exc.__cause__ or exc.__context__
        seen += 1
    return False


def classify(exc: BaseException) -> Classified:
    """Turn whatever a sync raised into a code, guidance and Plaid's own message."""
    api = _find_api_exception(exc)
    if api is not None:
        body = _body_of(api)
        code = (body.get("error_code") or "").upper()
        message = str(body.get("error_message") or body.get("display_message") or api.reason or "")[:300]
        if not code:
            # No Plaid error body at all: judge by the HTTP status.
            status = getattr(api, "status", None) or 0
            if status in (401, 403):
                code = "INVALID_API_KEYS"
            elif status == 429:
                code = "RATE_LIMIT_EXCEEDED"
            elif status >= 500 or status == 0:
                code = "INTERNAL_SERVER_ERROR"
            else:
                code = "UNKNOWN"
        return Classified(code, guidance_for(code), message)
    # The sync could not even build a Plaid client because this ledger has no keys (core/plaid_client raises a 400 for that).
    detail = str(getattr(exc, "detail", "") or "")
    if getattr(exc, "status_code", None) == 400 and "isn't set up" in detail:
        return Classified("NOT_CONFIGURED", guidance_for("NOT_CONFIGURED"), detail[:300])
    if _is_network(exc):
        timeout = "timed out" in str(exc).lower() or isinstance(exc, (socket.timeout, TimeoutError))
        code = "TIMEOUT" if timeout else "NETWORK"
        return Classified(code, guidance_for(code), str(exc)[:300])
    return Classified("UNKNOWN", guidance_for("UNKNOWN"), str(exc)[:300])


# --- when to try again -------------------------------------------------------------------------------------------------------------
BACKOFF_FIRST = timedelta(minutes=5)
BACKOFF_CAP = timedelta(hours=6)
PROBE_EVERY = timedelta(hours=6)      # how often a bank waiting for the member is checked for having healed itself
ESCALATE_AFTER = timedelta(hours=24)  # a transient problem that lasts this long is shown as needing attention


def backoff(failure_count: int, rng: Optional[random.Random] = None) -> timedelta:
    """5 minutes, doubling per consecutive failure, capped at 6 hours, with up to 20% jitter so banks never retry in lockstep."""
    n = max(1, failure_count)
    delay = min(BACKOFF_CAP, BACKOFF_FIRST * (2 ** (n - 1)))
    jitter = (rng or random).uniform(-0.2, 0.2)
    return timedelta(seconds=max(60.0, delay.total_seconds() * (1 + jitter)))
