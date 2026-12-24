"""Plaid API client factory — credentials belong to the LEDGER (v0.10.2).

The instance admin manages named Plaid credential sets
(models/plaid_credential.py) and points each ledger at one: two ledgers on the
same set share Plaid keys, separate sets are separate keys. The default ledger
with no set uses the instance-wide PLAID_CLIENT_ID/PLAID_SECRET/PLAID_ENV env
vars (docker compose). Any other ledger with no set has no Plaid.

Two lookups, because a Plaid Item only works with the client_id that created it:
  - NEW links (link token, token exchange) use the ledger's CURRENT keys;
  - an EXISTING Item (sync, disconnect, account list, update-mode link token)
    always uses the keys it was created with (PlaidItemModel.credential_id;
    NULL = the env keys) — so re-pointing a ledger at different keys never
    breaks a bank that's already linked.
A client is built fresh per call (not cached) so a rotated secret is picked up
immediately; call volume is low enough that this is cheap.
"""
import threading
import time
from typing import Optional, Tuple

import plaid
from fastapi import HTTPException, status
from plaid.api import plaid_api
from sqlalchemy.orm import Session

from core import config, crypto, secret_box
from models.ledger import LedgerModel
from models.plaid_credential import PlaidCredentialModel
from models.plaid_item import PlaidItemModel

# This plaid-python version only exposes Sandbox/Production (Plaid retired
# the standalone "development" environment). Any other value is refused rather
# than guessed: falling back to Sandbox would send production keys to the wrong
# place, and falling back to Production would be worse.
_ENV_HOSTS = {
    "sandbox": plaid.Environment.Sandbox,
    "production": plaid.Environment.Production,
}

Credentials = Tuple[str, str, str]  # (client_id, secret, env)

NOT_CONFIGURED = (
    "Plaid isn't set up for this ledger yet — ask your admin to add Plaid keys for it."
)


LOCKED = (
    "Plaid isn't set up yet: the saved Plaid key is locked. Ask your admin to unlock it "
    "(Settings, Administration, Plaid keys)."
)

# The unlocked instance secret lives only in this process's memory — never written anywhere — so a restart locks it again.
_unlocked_secret: Optional[str] = None
_unlock_lock = threading.Lock()
_failures = 0
_blocked_until = 0.0
_MAX_FAILURES = 5
_BLOCK_SECONDS = 60


def instance_state() -> str:
    """'ready' (the compose keys can be used), 'locked' (a passphrase-locked secret is waiting for the admin) or 'none'."""
    if config.PLAID_CLIENT_ID and config.PLAID_SECRET:
        return "ready"
    if config.PLAID_CLIENT_ID and config.PLAID_SECRET_ENC:
        return "ready" if _unlocked_secret else "locked"
    return "none"


def unlock_instance(passphrase: str) -> str:
    """Open PLAID_SECRET_ENC with the admin's passphrase and keep it in memory. Raises ValueError for a wrong passphrase, and refuses for
    a minute after five wrong ones in a row (RuntimeError)."""
    global _unlocked_secret, _failures, _blocked_until
    if not (config.PLAID_CLIENT_ID and config.PLAID_SECRET_ENC):
        raise LookupError("There is no locked Plaid key on this server.")
    with _unlock_lock:
        if time.monotonic() < _blocked_until:
            raise RuntimeError("Too many wrong passphrases. Wait a minute and try again.")
        try:
            _unlocked_secret = secret_box.unseal(config.PLAID_SECRET_ENC, passphrase or "")
        except ValueError:
            _failures += 1
            if _failures >= _MAX_FAILURES:
                _failures, _blocked_until = 0, time.monotonic() + _BLOCK_SECONDS
            raise
        _failures = 0
    return instance_state()


def _env_credentials() -> Optional[Credentials]:
    """The compose keys: the plain secret, or the passphrase-locked one once unlocked. A locked one is a 400 that says so, not 'no keys'."""
    if config.PLAID_CLIENT_ID and config.PLAID_SECRET:
        return config.PLAID_CLIENT_ID, config.PLAID_SECRET, config.PLAID_ENV
    if instance_state() == "ready":
        return config.PLAID_CLIENT_ID, _unlocked_secret, config.PLAID_ENV
    if instance_state() == "locked":
        raise HTTPException(status.HTTP_400_BAD_REQUEST, LOCKED)
    return None


def _from_row(row: PlaidCredentialModel) -> Credentials:
    return crypto.decrypt(row.client_id_encrypted), crypto.decrypt(row.secret_encrypted), row.env


def ledger_credentials(db: Session, ledger_id: int) -> Optional[Credentials]:
    """The keys NEW links in this ledger use, or None if it has none."""
    ledger = db.query(LedgerModel).filter(LedgerModel.id == ledger_id).first()
    if ledger is None:
        return None
    if ledger.plaid_credential_id:
        row = db.query(PlaidCredentialModel).filter(PlaidCredentialModel.id == ledger.plaid_credential_id).first()
        return _from_row(row) if row else None
    return _env_credentials() if ledger.is_default else None


def item_credentials(db: Session, item: PlaidItemModel) -> Optional[Credentials]:
    """The keys this Item was created with (NULL credential_id = env keys)."""
    if item.credential_id:
        row = db.query(PlaidCredentialModel).filter(PlaidCredentialModel.id == item.credential_id).first()
        return _from_row(row) if row else None
    return _env_credentials()


def ledger_has_plaid_configured(db: Session, ledger_id: int) -> bool:
    """True if this ledger can link a bank right now."""
    ledger = db.query(LedgerModel).filter(LedgerModel.id == ledger_id).first()
    if ledger is None:
        return False
    if ledger.plaid_credential_id:
        return db.query(PlaidCredentialModel.id).filter(PlaidCredentialModel.id == ledger.plaid_credential_id).first() is not None
    return ledger.is_default and instance_state() == "ready"


# (connect, read) seconds applied to EVERY Plaid call. The SDK's default is
# no timeout at all, so a Plaid/bank stall used to hang the sync thread (and
# with it the background scheduler's whole job) indefinitely. Read is
# generous because a first /transactions/sync or /investments/holdings/get
# for a large history legitimately takes a while.
_REQUEST_TIMEOUT = (10, 120)


def _build_client(creds: Optional[Credentials]) -> plaid_api.PlaidApi:
    if creds is None:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, NOT_CONFIGURED)
    client_id, secret, env = creds
    if env not in _ENV_HOSTS:
        raise HTTPException(
            status.HTTP_400_BAD_REQUEST,
            f"PLAID_ENV is '{env}', but it must be 'sandbox' or 'production'. Fix it in the server settings and restart.",
        )
    host = _ENV_HOSTS[env]

    configuration = plaid.Configuration(
        host=host,
        api_key={"clientId": client_id, "secret": secret},
    )
    api_client = plaid.ApiClient(configuration)

    original_call_api = api_client.call_api

    def call_api_with_timeout(*args, **kwargs):
        if kwargs.get("_request_timeout") is None:
            kwargs["_request_timeout"] = _REQUEST_TIMEOUT
        return original_call_api(*args, **kwargs)

    api_client.call_api = call_api_with_timeout
    return plaid_api.PlaidApi(api_client)


def get_plaid_client_for_ledger(db: Session, ledger_id: int) -> plaid_api.PlaidApi:
    """For NEW links in a ledger: its current keys."""
    return _build_client(ledger_credentials(db, ledger_id))


def get_plaid_client_for_item(db: Session, item: PlaidItemModel) -> plaid_api.PlaidApi:
    """For an EXISTING Item: the keys it was created with."""
    return _build_client(item_credentials(db, item))
