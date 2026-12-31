"""Plaid Item lifecycle: link token creation, exchange, account selection,
and disconnect. Transaction sync lives in services/plaid_sync_service.py —
kept separate since this module is pure account/item management with no
Plaid-transactions-API calls.
"""
import logging
import threading
import time
import uuid
from typing import List

import plaid
from fastapi import HTTPException, status
from plaid.model.accounts_get_request import AccountsGetRequest
from plaid.model.country_code import CountryCode
from plaid.model.item_public_token_exchange_request import ItemPublicTokenExchangeRequest
from plaid.model.item_remove_request import ItemRemoveRequest
from plaid.model.link_token_create_request import LinkTokenCreateRequest
from plaid.model.link_token_create_request_user import LinkTokenCreateRequestUser
from plaid.model.link_token_transactions import LinkTokenTransactions
from plaid.model.products import Products
from plaid.model.transactions_refresh_request import TransactionsRefreshRequest
from sqlalchemy.orm import Session

from core.plaid_client import get_plaid_client_for_item, get_plaid_client_for_ledger, ledger_has_plaid_configured
from core.scope import Scope
from core import plaid_crypto
from models.account import AccountModel
from models.plaid_item import PlaidItemModel
from models.ledger import LedgerModel
from schemas.plaid_schema import PlaidAccountOption
from core import plaid_errors
from services import ledger_service, plaid_health_service, plaid_investment_sync_service, plaid_sync_service
from services.settings_service import get_setting, set_setting

logger = logging.getLogger(__name__)

CLIENT_USER_ID_KEY = "plaid_client_user_id"
# The master mode switch: "manual" (hand-entered/imported statements,
# the historical-and-default behavior) or "plaid" (automated, bank-synced
# — Import statement/Add transaction/manually adding a non-investment
# account are all disabled while this is "plaid"; see account_service.py,
# expense_service.py, trip_service.py). Does NOT pause background sync
# (that's PLAID_SYNC_ENABLED, a server env var, a separate concern) —
# sync keeps running regardless of mode so switching back to "plaid" later
# doesn't need to catch up from scratch.
#
# Supersedes the old "plaid_display_enabled" boolean (a pure display
# preference with no enforcement anywhere else) — that key is left alone
# in app_settings for existing rows (harmless dead data in a KV store) and
# migrated forward once, see alembic/versions for the backfill.
EXPENSE_MODE_KEY = "expense_mode"
_VALID_MODES = ("manual", "plaid")


def get_expense_mode(db: Session, scope: Scope) -> str:
    """Deprecated since v0.13.0: syncing is chosen per account (Settings -> Accounts & syncing), so there is no ledger-wide mode.
    Kept only so an older app that still asks gets an answer: "plaid" when any bank-linked expense account is syncing, else "manual"."""
    syncing = (
        db.query(AccountModel.id)
        .filter(
            AccountModel.ledger_id == scope.ledger_id,
            AccountModel.plaid_account_id.isnot(None),
            AccountModel.sync_enabled.is_(True),
            AccountModel.is_investment.isnot(True),
        )
        .first()
    )
    return "plaid" if syncing else "manual"


def set_expense_mode(db: Session, mode: str, scope: Scope) -> str:
    """Retired in v0.13.0. A ledger-wide switch no longer exists: each linked account is switched between Synced and By hand."""
    raise HTTPException(
        status.HTTP_400_BAD_REQUEST,
        "Syncing is chosen per account now. Open Settings → Accounts & syncing and switch each account between Synced and By hand.",
    )


# NOTE: investments used to have their OWN manual/auto switch here,
# independent of expense_mode — removed (see account_scope_service.py):
# manual and Plaid-synced investment accounts now always show together,
# so there's nothing left for a household-wide switch to gate. Any
# `investment_mode` row already in app_settings from before this change is
# harmless dead data (same as the old "plaid_display_enabled" key above).
_PURPOSES = ("expenses", "investments")


def get_connection_status(db: Session, scope: Scope) -> dict:
    """Whether this user can actually reach Plaid right now, checked live —
    the same create_link_token call a real Link attempt makes, so "connected"
    here means Link will actually work, not just "credentials are present."
    Used to gate the Settings mode toggle / Connect-a-bank button before the
    user ever taps anything, instead of only surfacing an error after."""
    try:
        create_link_token(db, scope)
        return {"connected": True, "error": None}
    except HTTPException as e:
        return {"connected": False, "error": str(e.detail)}


def _get_or_create_client_user_id(db: Session, user_id: int) -> str:
    """Plaid's Link requires a client_user_id. Stored per-user in the generic
    app_settings KV store rather than hardcoding a literal."""
    existing = get_setting(db, CLIENT_USER_ID_KEY, user_id)
    if existing:
        return existing
    new_id = str(uuid.uuid4())
    set_setting(db, CLIENT_USER_ID_KEY, new_id, user_id)
    return new_id


def _get_active_item_or_404(db: Session, item_id: int, scope: Scope) -> PlaidItemModel:
    item = (
        db.query(PlaidItemModel)
        .filter(PlaidItemModel.id == item_id, PlaidItemModel.ledger_id == scope.ledger_id)
        .first()
    )
    if not item:
        raise HTTPException(status_code=404, detail="Plaid item not found.")
    return item


def get_item_for_scope(db: Session, item_id: int, scope: Scope) -> PlaidItemModel:
    """The bank link with this id in the caller's ledger, or 404."""
    return _get_active_item_or_404(db, item_id, scope)


# Plaid's hard cap on how far back an Item's transaction history can go —
# the most any bank can give us, regardless of what the app asks for.
MAX_HISTORY_DAYS = 730


def _link_token_request(user_client_id: str, **extra) -> LinkTokenCreateRequest:
    return LinkTokenCreateRequest(
        user=LinkTokenCreateRequestUser(client_user_id=user_client_id),
        client_name="MoneyMan",
        country_codes=[CountryCode("US")],
        language="en",
        **extra,
    )


def create_link_token(
    db: Session, scope: Scope, item_id: int | None = None, purpose: str = "expenses"
) -> str:
    """A Link token for one of the two things a user connects:

    * purpose="expenses"    — checking/cards: the Transactions product, with
      the maximum 730 days of history (fixed at link time; can't be raised
      later, which is why it's requested here).
    * purpose="investments" — brokerage/401k/IRA: the Investments product
      (holdings + investment transactions), no Transactions product.

    item_id given → an UPDATE-mode token that grants an already-linked bank
    investments access without creating a second Item (which would burn
    another of the user's limited Plaid connections).
    """
    if purpose not in _PURPOSES:
        raise HTTPException(status_code=400, detail="purpose must be 'expenses' or 'investments'.")
    client_user_id = _get_or_create_client_user_id(db, scope.user_id)

    try:
        if item_id is not None:
            item = _get_active_item_or_404(db, item_id, scope)
            client = get_plaid_client_for_item(db, item)  # an existing bank keeps the keys that linked it
            if item.status == "disconnected" or not item.access_token_encrypted:
                raise HTTPException(status_code=400, detail="This Plaid item is disconnected.")
            request = _link_token_request(
                client_user_id,
                access_token=plaid_crypto.decrypt_token(item.access_token_encrypted),
                additional_consented_products=[Products("investments")],
            )
        elif purpose == "investments":
            client = get_plaid_client_for_ledger(db, scope.ledger_id)
            request = _link_token_request(client_user_id, products=[Products("investments")])
        else:
            client = get_plaid_client_for_ledger(db, scope.ledger_id)
            request = _link_token_request(
                client_user_id,
                products=[Products("transactions")],
                transactions=LinkTokenTransactions(days_requested=MAX_HISTORY_DAYS),
            )
        return client.link_token_create(request)["link_token"]
    except plaid.ApiException as e:
        raise HTTPException(status_code=400, detail=f"Plaid API error: {e.body}")


def exchange_public_token(
    db: Session,
    public_token: str,
    institution_id: str | None,
    institution_name: str | None,
    scope: Scope,
    purpose: str = "expenses",
) -> PlaidItemModel:
    client = get_plaid_client_for_ledger(db, scope.ledger_id)
    ledger = db.query(LedgerModel).filter(LedgerModel.id == scope.ledger_id).one()
    try:
        response = client.item_public_token_exchange(
            ItemPublicTokenExchangeRequest(public_token=public_token)
        )
    except plaid.ApiException as e:
        raise HTTPException(status_code=400, detail=f"Plaid exchange error: {e.body}")

    access_token = response["access_token"]
    item_id = response["item_id"]

    item = PlaidItemModel(
        user_id=scope.user_id,
        ledger_id=scope.ledger_id,
        # Remember which keys created this Item (NULL = the env keys): it only works with those.
        credential_id=ledger.plaid_credential_id,
        item_id=item_id,
        access_token_encrypted=plaid_crypto.encrypt_token(access_token),
        institution_id=institution_id,
        institution_name=institution_name,
        purpose=purpose if purpose in _PURPOSES else "expenses",
        status="active",
    )
    db.add(item)
    db.commit()
    db.refresh(item)
    logger.info(
        "Plaid item %s created for user %s in ledger %s (institution=%s) — no accounts "
        "committed yet, that's a separate step (commit_accounts).",
        item.id, scope.user_id, scope.ledger_id, institution_name,
    )
    return item


def list_items(db: Session, scope: Scope) -> List[PlaidItemModel]:
    return (
        db.query(PlaidItemModel)
        .filter(PlaidItemModel.ledger_id == scope.ledger_id)
        .order_by(PlaidItemModel.created_at.desc())
        .all()
    )


def _unique_account_name(db: Session, ledger_id: int, name: str) -> str:
    """Account names are unique per ledger. Connecting a bank again without taking its old accounts over would otherwise collide with the
    old (disconnected) account of the same name and fail; the new one is named "... (new)", "... (new 2)" instead."""
    taken = {n for (n,) in db.query(AccountModel.name).filter(AccountModel.ledger_id == ledger_id)}
    if name not in taken:
        return name
    candidate, n = f"{name} (new)", 2
    while candidate in taken:
        candidate = f"{name} (new {n})"
        n += 1
    return candidate


def _adoptable_accounts(db: Session, scope: Scope, item: PlaidItemModel) -> List[AccountModel]:
    """Accounts in this ledger that belonged to a bank connection which is gone (removed by the member, or revoked by the bank), for the
    same kind of data (expenses vs investments) and, where both are known, the same institution. A new connection can take these over."""
    old_items = (
        db.query(PlaidItemModel)
        .filter(
            PlaidItemModel.ledger_id == scope.ledger_id,
            PlaidItemModel.id != item.id,
            PlaidItemModel.purpose == item.purpose,
            (PlaidItemModel.status == "disconnected") | (PlaidItemModel.health == plaid_errors.REVOKED),
        )
        .all()
    )
    ids = [
        o.id for o in old_items
        if not (o.institution_id and item.institution_id and o.institution_id != item.institution_id)
    ]
    if not ids:
        return []
    return (
        db.query(AccountModel)
        .filter(AccountModel.ledger_id == scope.ledger_id, AccountModel.plaid_item_id.in_(ids))
        .order_by(AccountModel.id)
        .all()
    )


def _looks_like(account: AccountModel, option: PlaidAccountOption) -> bool:
    """Same account? The last digits are the best sign; without them, the same name."""
    name = (account.name or "").lower()
    if option.mask:
        return f"••{option.mask}".lower() in name or name.endswith(str(option.mask).lower())
    return name == (option.name or "").lower()


def _mark_duplicates(db: Session, scope: Scope, item: PlaidItemModel, options: List[PlaidAccountOption]) -> None:
    """Flag options that another working connection to this bank already added. The last digits and kind are asked from that connection,
    so a renamed account is still recognised; a connection that cannot answer is matched on the account's name."""
    if not item.institution_id:
        return
    others = (
        db.query(PlaidItemModel)
        .filter(
            PlaidItemModel.ledger_id == scope.ledger_id,
            PlaidItemModel.id != item.id,
            PlaidItemModel.purpose == item.purpose,
            PlaidItemModel.institution_id == item.institution_id,
            PlaidItemModel.status != "disconnected",
            PlaidItemModel.health != plaid_errors.REVOKED,
        )
        .all()
    )
    for other in others:
        accounts = (
            db.query(AccountModel)
            .filter(AccountModel.ledger_id == scope.ledger_id, AccountModel.plaid_item_id == other.id)
            .order_by(AccountModel.id)
            .all()
        )
        if not accounts:
            continue
        live = {}
        if other.health == plaid_errors.HEALTHY:  # a bank that is failing is left to its own backoff
            try:
                client = get_plaid_client_for_item(db, other)
                token = plaid_crypto.decrypt_token(other.access_token_encrypted)
                for a in client.accounts_get(AccountsGetRequest(access_token=token))["accounts"]:
                    subtype = str(a["subtype"]) if a.get("subtype") is not None else None
                    live[a["account_id"]] = (a.get("mask"), subtype)
            except (plaid.ApiException, ValueError, HTTPException) as e:
                logger.info("Could not read accounts of item %s to look for duplicates: %s", other.id, e)
        for account in accounts:
            seen = live.get(account.plaid_account_id)
            for opt in options:
                if opt.duplicate_of is not None:
                    continue
                same = seen == (opt.mask, opt.subtype) if seen and opt.mask else _looks_like(account, opt)
                if same:
                    opt.duplicate_of = {"account_id": account.id, "name": account.name}
                    break


def list_available_accounts(db: Session, item_id: int, scope: Scope) -> List[PlaidAccountOption]:
    """Accounts Plaid reports under this Item, not yet persisted locally —
    powers the in-app account picker. Excludes any Plaid account already
    committed to a local AccountModel (can't double-import the same one)."""
    item = _get_active_item_or_404(db, item_id, scope)
    if item.status != "active" or not item.access_token_encrypted:
        raise HTTPException(status_code=400, detail="This Plaid item is disconnected.")

    client = get_plaid_client_for_item(db, item)
    access_token = plaid_crypto.decrypt_token(item.access_token_encrypted)
    try:
        response = client.accounts_get(AccountsGetRequest(access_token=access_token))
    except plaid.ApiException as e:
        logger.warning(
            "Plaid accounts_get failed for item %s (user %s): %s", item_id, scope.user_id, e.body,
        )
        raise HTTPException(status_code=400, detail=f"Plaid accounts error: {e.body}")

    already_linked = {
        row.plaid_account_id
        for row in db.query(AccountModel.plaid_account_id).filter(
            AccountModel.plaid_item_id == item_id,
            AccountModel.plaid_account_id.isnot(None),
            AccountModel.ledger_id == scope.ledger_id,
        )
    }

    adoptable = _adoptable_accounts(db, scope, item)
    options = []
    for acct in response["accounts"]:
        if acct["account_id"] in already_linked:
            continue
        # An expenses connection offers only checking/cards/etc.; an
        # investments connection offers only brokerage/401k/IRA accounts —
        # each feeds a different tab with its own manual/auto switch.
        is_investment_type = plaid_investment_sync_service.is_investment_plaid_type(
            str(acct["type"]) if acct.get("type") is not None else None
        )
        if is_investment_type != (item.purpose == "investments"):
            continue
        options.append(
            PlaidAccountOption(
                plaid_account_id=acct["account_id"],
                name=acct["name"],
                mask=acct.get("mask"),
                type=str(acct["type"]) if acct.get("type") is not None else None,
                subtype=str(acct["subtype"]) if acct.get("subtype") is not None else None,
                current_balance=acct["balances"]["current"] if acct.get("balances") else None,
            )
        )
    # Suggest, for each new account, the old one it replaces (each old account is offered once).
    taken: set = set()
    for opt in options:
        for old in adoptable:
            if old.id in taken or not _looks_like(old, opt):
                continue
            taken.add(old.id)
            opt.adopt_candidate = {"account_id": old.id, "name": old.name, "balance": old.balance}
            break
    _mark_duplicates(db, scope, item, options)
    logger.info(
        "Plaid accounts_get for item %s (user %s): %s account(s) from Plaid, "
        "%s already committed, %s offered to the picker.",
        item_id, scope.user_id, len(response["accounts"]), len(already_linked), len(options),
    )
    return options


def commit_accounts(
    db: Session, item_id: int, plaid_account_ids: List[str], scope: Scope, adopt: dict | None = None
) -> List[AccountModel]:
    item = _get_active_item_or_404(db, item_id, scope)
    if not plaid_account_ids:
        raise HTTPException(status_code=400, detail="No accounts selected.")

    available = {
        opt.plaid_account_id: opt
        for opt in list_available_accounts(db, item_id, scope)
    }
    adoptable_by_id = {a.id: a for a in _adoptable_accounts(db, scope, item)} if adopt else {}
    old_item_ids: set = set()
    created = []
    for plaid_account_id in plaid_account_ids:
        option = available.get(plaid_account_id)
        if option is None:
            raise HTTPException(
                status_code=400,
                detail=f"Account {plaid_account_id} is not available under this item "
                        "(already linked, or not returned by Plaid).",
            )
        display_name = _unique_account_name(db, scope.ledger_id, f"{option.name} ••{option.mask}" if option.mask else option.name)
        old_id = (adopt or {}).get(plaid_account_id)
        if old_id is not None:
            # A re-link: this Plaid account takes over an existing local account instead of creating a second one.
            account = adoptable_by_id.get(old_id)
            if account is None:
                raise HTTPException(status_code=400, detail="That account cannot be re-attached: it belongs to a connection that still works.")
            old_item_ids.add(account.plaid_item_id)
            account.plaid_item_id = item.id
            account.plaid_account_id = plaid_account_id
            account.plaid_adopt_dedup = True
            created.append(account)
            continue
        if plaid_investment_sync_service.is_investment_plaid_type(option.type):
            # Brokerage / 401k / IRA: a real investment account (shows in
            # the Invest tab and net worth, holdings synced from Plaid) —
            # NOT is_plaid_linked, which means "expense-only, hidden from
            # net worth".
            account = AccountModel(
                user_id=scope.user_id,
                ledger_id=scope.ledger_id,
                name=display_name,
                type=plaid_investment_sync_service.account_type_label(option.subtype),
                balance=option.current_balance or 0.0,
                is_investment=True,
                lot_driven=False,
                is_plaid_linked=False,
                plaid_item_id=item.id,
                plaid_account_id=plaid_account_id,
            )
        else:
            account = AccountModel(
                user_id=scope.user_id,
                ledger_id=scope.ledger_id,
                name=display_name,
                type=option.subtype or option.type or "Checking",
                balance=option.current_balance or 0.0,
                is_plaid_linked=True,
                plaid_item_id=item.id,
                plaid_account_id=plaid_account_id,
            )
        db.add(account)
        created.append(account)

    db.flush()
    if old_item_ids:
        _retire_replaced_items(db, old_item_ids, item)
    db.commit()
    for account in created:
        db.refresh(account)
    logger.info(
        "Committed %s Plaid account(s) for item %s (user %s): %s",
        len(created), item_id, scope.user_id, [(a.id, a.name) for a in created],
    )
    return created


def _friendly(item: PlaidItemModel) -> str:
    g = plaid_errors.guidance_for(item.error_code)
    return f"{g.title}. {g.what}"


def _bring_up_to_date(db: Session, item: PlaidItemModel) -> dict:
    """Shared by the "Sync now" and "Try again" buttons: the member asked, so any retry delay is ignored. A bank waiting on the member is
    probed first (syncing it would only fail again); one that is gone for good is not touched."""
    if item.health == plaid_errors.REVOKED:
        raise HTTPException(status_code=400, detail=f"Sync failed: {_friendly(item)}")
    if item.health in (plaid_errors.NEEDS_LOGIN, plaid_errors.CONFIG):
        found = plaid_health_service.probe(db, item)
        db.commit()
        if found != "clear":
            raise HTTPException(status_code=400, detail=f"Sync failed: {_friendly(item)}")
    return plaid_health_service.sync_item_tracked(db, item)


def _retire_replaced_items(db: Session, old_item_ids: set, new_item: PlaidItemModel) -> None:
    """After a re-link moved accounts onto a new connection: a replaced connection with no accounts left has nothing to show, so it goes.
    (The accounts and their history are on the new connection.)"""
    plaid_health_service.add_event(db, new_item, "relinked", None, "Connected again; existing accounts were re-attached.")
    for old_id in old_item_ids:
        remaining = db.query(AccountModel.id).filter(AccountModel.plaid_item_id == old_id).first()
        if remaining is None:
            old = db.get(PlaidItemModel, old_id)
            if old is not None:
                if old.status != "disconnected":
                    revoke_item_best_effort(db, old)  # a revoked link may still hold one of the member's limited connections
                db.delete(old)


def manual_sync(db: Session, item_id: int, scope: Scope) -> dict:
    """User-triggered sync (a "Sync now" button). Calls the exact same sync_item() the background scheduler uses, through the same
    health bookkeeping — no parallel implementation. A failure is recorded on the item (health, error code, next retry) and returned as a
    clean 400 whose text says what happened in plain language."""
    item = _get_active_item_or_404(db, item_id, scope)
    if item.status not in plaid_sync_service.SYNCABLE_STATUSES:
        raise HTTPException(status_code=400, detail=f"This Plaid item is {item.status}, not active.")

    try:
        result = _bring_up_to_date(db, item)
        logger.info(
            "Manual Plaid sync OK for item %s (user %s, %s): %s",
            item_id, scope.user_id, item.institution_name, result,
        )
        return result
    except HTTPException:
        raise
    except Exception as e:
        logger.warning(
            "Manual Plaid sync FAILED for item %s (user %s, %s): %s",
            item_id, scope.user_id, item.institution_name, e,
        )
        db.refresh(item)
        raise HTTPException(status_code=400, detail=f"Sync failed: {_friendly(item)}")


# ---------------------------------------------------------------------------------------------------------------------------------
# "Ask the bank to re-check" (v0.13.6)
# ---------------------------------------------------------------------------------------------------------------------------------
# A normal sync only collects what Plaid already holds. Plaid fetches from the bank on its own schedule, so a charge that is posted in
# the bank's app can still be a day behind here. /transactions/refresh asks Plaid to go to the bank NOW. It is asynchronous: Plaid
# answers at once and has the new transactions a minute or so later (it would send a webhook; this app has none), so after asking, the
# server syncs once straight away and again at each delay in RECHECK_FOLLOW_UPS.
RECHECK_COOLDOWN_SECONDS = 120          # one ask per bank per this long: a paid Plaid plan bills each ask, and the bank rate-limits too
RECHECK_FOLLOW_UPS = (60, 180)          # seconds after the ask at which the server syncs the bank again (tests set this to ())
_last_asked: dict = {}                  # bank link id -> time.monotonic() of the last successful ask
_asked_lock = threading.Lock()


def _run_later(seconds: int, fn, *args) -> None:
    timer = threading.Timer(seconds, fn, args=args)
    timer.daemon = True
    timer.start()


def _follow_up_sync(item_id: int) -> None:
    """The delayed sync after an ask. Waits its turn behind the scheduled sync (never two syncs of the same bank at once), and never raises."""
    from core.database import SessionLocal

    if not plaid_health_service._run_lock.acquire(timeout=60):
        return
    try:
        db = SessionLocal()
        try:
            item = db.get(PlaidItemModel, item_id)
            if item is None or item.status not in plaid_sync_service.SYNCABLE_STATUSES:
                return
            result = plaid_health_service.sync_item_tracked(db, item)
            logger.info("Follow-up Plaid sync after a re-check for item %s (%s): %s", item_id, item.institution_name, result)
        except Exception as e:  # noqa: BLE001 — recorded on the bank by the tracked sync; a timer thread has nobody to tell
            logger.warning("Follow-up Plaid sync after a re-check failed for item %s: %s", item_id, e)
        finally:
            db.close()
    finally:
        plaid_health_service._run_lock.release()


def recheck_item(db: Session, item_id: int, scope: Scope) -> dict:
    """Ask Plaid to re-check the bank now, then sync. If Plaid can't be asked (a rate limit, a bank that doesn't support it) the sync
    still runs and the answer says so; a bank that needs the member to act gets the same plain message as "Sync now"."""
    item = _get_active_item_or_404(db, item_id, scope)
    if item.status not in plaid_sync_service.SYNCABLE_STATUSES:
        raise HTTPException(status_code=400, detail=f"This Plaid item is {item.status}, not active.")
    if item.purpose == "investments":
        raise HTTPException(status_code=400, detail="Re-checking only applies to expense accounts.")

    with _asked_lock:
        waited = time.monotonic() - _last_asked.get(item.id, float("-inf"))
    if waited < RECHECK_COOLDOWN_SECONDS:
        retry_after = int(RECHECK_COOLDOWN_SECONDS - waited) + 1
        raise HTTPException(
            status_code=429,
            detail="You asked the bank to re-check a moment ago. Plaid needs a minute or two, so try again shortly.",
            headers={"Retry-After": str(retry_after)},
        )

    asked, note = False, None
    if item.health not in (plaid_errors.REVOKED, plaid_errors.NEEDS_LOGIN, plaid_errors.CONFIG):
        try:
            client = get_plaid_client_for_item(db, item)
            client.transactions_refresh(TransactionsRefreshRequest(access_token=plaid_crypto.decrypt_token(item.access_token_encrypted)))
            asked = True
        except Exception as e:  # noqa: BLE001 — the sync below still has value; this only records why Plaid was not asked
            found = plaid_errors.classify(e)
            note = found.guidance.title
            logger.warning("Plaid refresh not accepted for item %s (%s): %s %s", item.id, item.institution_name, found.code, found.message)
    if asked:
        with _asked_lock:
            _last_asked[item.id] = time.monotonic()
        plaid_health_service.add_event(db, item, "retry_now", None, "Asked Plaid to re-check the bank.")
        db.commit()

    result = manual_sync(db, item_id, scope)
    follow_ups = RECHECK_FOLLOW_UPS if asked else ()
    for seconds in follow_ups:
        _run_later(seconds, _follow_up_sync, item.id)
    return {**result, "asked": asked, "note": note, "follow_up_seconds": follow_ups[0] if follow_ups else 0}


def check_item(db: Session, item_id: int, scope: Scope) -> dict:
    """"Try again now": bring the bank up to date and return its state. Never raises over bank trouble; the answer is the state."""
    item = _get_active_item_or_404(db, item_id, scope)
    if item.status == "disconnected":
        return plaid_health_service.item_view(item)
    plaid_health_service.add_event(db, item, "retry_now", None, "Tried again on request.")
    try:
        _bring_up_to_date(db, item)
    except HTTPException:
        pass
    except Exception:  # noqa: BLE001 — already recorded by the tracked sync
        db.refresh(item)
    db.commit()
    db.refresh(item)
    return plaid_health_service.item_view(item)


def repair_link_token(db: Session, item_id: int, scope: Scope) -> str:
    """A Link token in UPDATE mode for this bank: the member signs in again and the SAME connection comes back to life. No new Item is
    created, so no extra one of the member's limited Plaid connections is used, and nothing is re-imported."""
    item = _get_active_item_or_404(db, item_id, scope)
    if item.status == "disconnected" or not item.access_token_encrypted or item.health == plaid_errors.REVOKED:
        raise HTTPException(status_code=400, detail="This connection cannot be repaired. Connect the bank again instead.")
    client_user_id = _get_or_create_client_user_id(db, scope.user_id)
    try:
        client = get_plaid_client_for_item(db, item)
        request = _link_token_request(client_user_id, access_token=plaid_crypto.decrypt_token(item.access_token_encrypted))
        return client.link_token_create(request)["link_token"]
    except plaid.ApiException as e:
        code = plaid_errors.classify(e)
        raise HTTPException(status_code=400, detail=f"{code.guidance.title}. {code.guidance.what}")


def complete_repair(db: Session, item_id: int, scope: Scope) -> dict:
    """Called by the app after Plaid Link's update mode succeeds. Checks with Plaid that the bank is healthy, then syncs at once.
    If it is still not fine, says so (the state) instead of failing."""
    item = _get_active_item_or_404(db, item_id, scope)
    if item.status == "disconnected":
        raise HTTPException(status_code=400, detail="This Plaid item is disconnected.")
    found = plaid_health_service.probe(db, item, quiet=True)
    if found == "error":
        db.commit()
        db.refresh(item)
        return plaid_health_service.item_view(item)
    plaid_health_service.add_event(db, item, "repaired", item.error_code, "Signed in again through Plaid Link.")
    # The member just fixed it: forget the old failure run so this sync starts clean.
    item.failure_count = 0
    item.first_failed_at = None
    item.next_retry_at = None
    if item.health in (plaid_errors.NEEDS_LOGIN, plaid_errors.EXPIRING, plaid_errors.CONFIG):
        item.health = plaid_errors.DELAYED
    db.commit()
    try:
        plaid_health_service.sync_item_tracked(db, item)
    except Exception:  # noqa: BLE001 — recorded; the returned state tells the story
        db.refresh(item)
    db.refresh(item)
    # An expiring login that was just re-confirmed has a new consent date; read it.
    plaid_health_service.probe(db, item, quiet=True)
    db.commit()
    db.refresh(item)
    return plaid_health_service.item_view(item)


def rescan_categories(db: Session, item_id: int, scope: Scope) -> dict:
    """Re-fetch an Item's whole history from Plaid once so transactions that
    were synced before Plaid categories were used get categorized. Safe:
    Plaid re-sends everything as "added", the normal dedup skips what's
    already stored, rows the user deleted stay excluded, and only
    transactions with NO category are filled in — a category the user (or a
    rule) already set is never overwritten."""
    item = _get_active_item_or_404(db, item_id, scope)
    if item.purpose == "investments":
        raise HTTPException(status_code=400, detail="Categories only apply to expense accounts.")
    item.cursor = None
    db.commit()
    return manual_sync(db, item_id, scope)


def revoke_item_best_effort(db: Session, item: PlaidItemModel) -> None:
    """Tell Plaid to drop an Item (frees one of the account's limited connections) without raising —
    used when a whole ledger is deleted, where the local rows are about to vanish anyway."""
    if not item.access_token_encrypted:
        return
    try:
        client = get_plaid_client_for_item(db, item)
        client.item_remove(ItemRemoveRequest(access_token=plaid_crypto.decrypt_token(item.access_token_encrypted)))
    except Exception:  # noqa: BLE001 — an already-revoked token or removed keys must not block the delete
        logger.warning("Could not revoke Plaid item %s while deleting its ledger", item.id)


def disconnect_item(db: Session, item_id: int, scope: Scope) -> PlaidItemModel:
    """Revoke access at Plaid and mark the item disconnected — local accounts
    and their synced transaction history are kept, read-only, per explicit
    product decision (not a cascade delete)."""
    item = _get_active_item_or_404(db, item_id, scope)

    if item.access_token_encrypted:
        try:
            client = get_plaid_client_for_item(db, item)
            access_token = plaid_crypto.decrypt_token(item.access_token_encrypted)
            client.item_remove(ItemRemoveRequest(access_token=access_token))
        except (plaid.ApiException, ValueError, HTTPException):
            # Best-effort: an already-revoked/invalid token, or credentials
            # the user has since removed, shouldn't block the local
            # disconnect they asked for.
            pass

    item.status = "disconnected"
    item.access_token_encrypted = None
    db.commit()
    db.refresh(item)
    return item
