"""Pull expense transactions from a linked Plaid Item into TransactionModel.

Uses the modern cursor-based /transactions/sync (NOT the deprecated
/transactions/get) — Plaid reports added/modified/removed transactions
since the last cursor, so this is an incremental delta, not a full refetch.

SIGN CONVENTION — verify against real Plaid Sandbox output before trusting
in production: Plaid's documented convention is amount > 0 means money LEFT
the account (a purchase), amount < 0 means money came IN — the opposite of
this app's own convention (negative = money out, see
expense_import_service.py's docstring). So APP_AMOUNT = -PLAID_AMOUNT below.
This app has a real history of sign-flip bugs (see project memory) — this
is flagged deliberately, not assumed safe just because it matches Plaid's
documentation.

Reuses expense_import_service's dedup (is_duplicate_external_id) and kind
classification (_infer_kind) rather than a parallel implementation —
external_id here is Plaid's own transaction_id directly (already globally
unique, no hashing needed unlike the statement-import path).
"""
import json
import logging
from datetime import datetime, timezone

import plaid
from plaid.model.accounts_get_request import AccountsGetRequest
from plaid.model.transactions_sync_request import TransactionsSyncRequest
from sqlalchemy.orm import Session

from core.categorize import categorize, normalize_merchant
from core.database import SessionLocal
from core import plaid_crypto
from core.plaid_client import get_plaid_client_for_item
from core.readable_name import plaid_display
from core.scope import Scope
from models.account import AccountModel
from models.balance_history import BalanceHistoryModel
from models.plaid_item import PlaidExcludedTransactionModel, PlaidItemModel
from models.transaction import TransactionModel
from services import account_scope_service, plaid_investment_sync_service
from services import description_rule_service
from services.expense_import_service import _infer_kind, is_duplicate_external_id, is_p2p
from services.trip_service import find_active_trip_for

logger = logging.getLogger(__name__)

# Plaid's personal_finance_category.primary values indicating a transfer or
# bill payment rather than real spend/income — checked before falling back
# to the description-regex BILLPAY_PATTERNS in _infer_kind, since Plaid has
# already parsed the merchant with far more data than this app has access
# to. NEEDS LIVE VERIFICATION against real Sandbox/production transactions
# before relying on this taxonomy being exhaustive.
_PLAID_TRANSFER_PRIMARY_CATEGORIES = {"TRANSFER_IN", "TRANSFER_OUT", "LOAN_PAYMENTS"}


def purchase_date(t):
    """The day the member made the purchase: Plaid's `authorized_date` when the bank sends one, else `date`. For a settled charge `date`
    is the day it POSTED, often a day or more later (a charge made on the 30th can post on the 1st, and would land in next month's budget)."""
    return t.get("authorized_date") or t["date"]


def posted_date(t):
    """The day the charge settled, or None while it is still pending (then `date` is only the day it happened)."""
    return None if t.get("pending") else t["date"]


def _find_existing_twin(db: Session, account_id: int, when, amount: float, description: str, used: set):
    """A transaction this account already had (from the bank link that was replaced) that is the same one Plaid is now sending: same
    amount, same date (or within two days: a charge that was pending then posted moves), same bank wording. Each stored row can be matched
    once, so two identical coffees on a day match two stored rows, not one twice."""
    from datetime import timedelta
    wanted = normalize_merchant(description)
    rows = (
        db.query(TransactionModel)
        .filter(
            TransactionModel.account_id == account_id,
            TransactionModel.amount == amount,
            TransactionModel.date >= when - timedelta(days=2),
            TransactionModel.date <= when + timedelta(days=2),
        )
        .order_by(TransactionModel.date)
        .all()
    )
    exact = [r for r in rows if r.id not in used and r.date == when]
    near = [r for r in rows if r.id not in used and r.date != when]
    for row in exact + near:
        if normalize_merchant(row.original_description or row.description) == wanted:
            return row
    return None


def _plaid_category(plaid_txn):
    """Plaid's (primary, detailed) personal_finance_category, or None."""
    pfc = plaid_txn.get("personal_finance_category")
    if not pfc:
        return None
    return (pfc.get("primary"), pfc.get("detailed"))


def _classify_kind(plaid_txn, app_amount: float, is_credit_card: bool) -> str:
    pfc = plaid_txn.get("personal_finance_category")
    primary = pfc.get("primary") if pfc else None
    description = plaid_txn.get("name") or plaid_txn.get("merchant_name") or ""
    inferred = _infer_kind(description, app_amount, is_credit_card=is_credit_card)
    if primary in _PLAID_TRANSFER_PRIMARY_CATEGORIES:
        if is_credit_card:
            return "billpay"  # a card payment: reduces what's owed, shown nowhere
        detailed = (pfc.get("detailed") or "") if pfc else ""
        if detailed == "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT":
            return "billpay"
        # Our own wording rules (Fidelity HYSA, Zelle/Venmo, autopay) are more specific than Plaid's generic
        # "transfer" and win over it.
        if inferred != ("income" if app_amount > 0 else "expense"):
            return inferred
        # Otherwise a bank-account transfer. Money coming IN (an ACH from an employer, an ATM/cash deposit) is real
        # income — hiding it as a bill payment made it vanish from every tab.
        if primary == "TRANSFER_IN" and app_amount > 0:
            return "income"
        if app_amount < 0 and is_p2p(description):
            return "expense"  # paying someone by Zelle/Venmo is spending
        # Anything else Plaid calls a transfer or loan payment, that we can't place: show it in the Uncategorized tab
        # and let the user decide, rather than hiding it (a hidden line can never be found or fixed).
        return "uncategorized"
    return inferred


# Statuses a sync is attempted for. "error" is included on purpose: it means
# "the LAST attempt failed", which is usually transient (Plaid outage, bank
# maintenance). Skipping errored Items — as this used to — meant one blip
# silently stopped that bank syncing forever until someone noticed.
SYNCABLE_STATUSES = ("active", "error")

_MAX_PAGINATION_RESTARTS = 3


def _plaid_error_code(exc: plaid.ApiException):
    try:
        return json.loads(exc.body).get("error_code")
    except Exception:
        return None


def ingest_added(db: Session, scope: Scope, item: PlaidItemModel, account: AccountModel, t, excluded: set, staged_ext_ids: set, adopted_row_ids: set) -> str:
    """Store one Plaid transaction on `account` (from a sync's `added`, or from a resumed account's backfill).
    Returns "added", "matched" (it was matched to history that was already stored, after a re-link) or "skipped" (deleted before, or
    already here). The same rules apply wherever the transaction came from: exclusions, duplicates, classification, categorizing,
    readable names, trips."""
    plaid_txn_id = t["transaction_id"]
    if (account.id, plaid_txn_id) in excluded:
        return "skipped"  # user explicitly deleted this before — never re-add
    # A pending charge that settles comes back as a NEW transaction_id
    # pointing at the pending one. If the user deleted the pending
    # row, its posted twin must stay gone too — and be remembered
    # itself, so a later cursor reset can't resurrect it either.
    pending_id = t.get("pending_transaction_id")
    if pending_id and (account.id, pending_id) in excluded:
        db.add(PlaidExcludedTransactionModel(
            user_id=item.user_id, account_id=account.id, plaid_transaction_id=plaid_txn_id,
        ))
        excluded.add((account.id, plaid_txn_id))
        return "skipped"
    if is_duplicate_external_id(db, account.id, plaid_txn_id, staged_ext_ids):
        # Already synced. If it never got a category (synced before
        # Plaid categories were used) fill it in now — never touching
        # one that's already set, so a user's own choice is safe.
        _fill_missing_category(db, account, plaid_txn_id, description_of(t), t, scope)
        return "skipped"

    if pending_id:
        # The posted charge replaces its pending one: the same line under a new id, so keep the row and what was done to it.
        pending_row = db.query(TransactionModel).filter(
            TransactionModel.account_id == account.id, TransactionModel.external_id == pending_id,
        ).first()
        if pending_row is not None:
            pending_row.external_id = plaid_txn_id
            _apply_bank_update(db, scope, account, pending_row, t)
            staged_ext_ids.add(plaid_txn_id)
            db.flush()  # the session does not autoflush: the removal of the pending id must not find this row
            return "updated"

    app_amount = -t["amount"]
    description = t["name"] or t.get("merchant_name") or "Plaid transaction"
    if account.plaid_adopt_dedup:
        # A new link took over this account: the history is already here under the old link's ids. Recognise it and keep the old
        # row (with the member's edits), pointing it at the new id, instead of adding a second copy.
        # The old link's rows hold whichever date that version stored (posted, before 0.13.6), so try both.
        twin = _find_existing_twin(db, account.id, t["date"], app_amount, description, adopted_row_ids)
        if twin is None and purchase_date(t) != t["date"]:
            twin = _find_existing_twin(db, account.id, purchase_date(t), app_amount, description, adopted_row_ids)
        if twin is not None:
            twin.external_id = plaid_txn_id
            twin.posted_date = posted_date(t)
            adopted_row_ids.add(twin.id)
            staged_ext_ids.add(plaid_txn_id)
            return "matched"
    is_credit_card = "credit" in (account.type or "").lower()
    kind = _classify_kind(t, app_amount, is_credit_card)
    category_id = (
        categorize(db, description, kind=kind, scope=scope, mcc=None,
                   plaid_category=_plaid_category(t))
        if kind in ("expense", "income") else None
    )
    location = t.get("location") or {}
    location_city = location.get("city")
    location_region = location.get("region")
    # A rename rule changes what's SHOWN; classification, categorizing and trip detection above/below keep
    # using the bank's own wording, which is stored as original_description.
    # Since v0.13.0 what is shown is Plaid's own readable name when it has one, else a local tidy-up.
    naming = description_rule_service.name_for_new(
        db, scope, description, kind,
        readable=plaid_display(t), city=location_city, region=location_region,
    )
    db.add(TransactionModel(
        user_id=item.user_id,
        account_id=account.id,
        date=purchase_date(t),
        posted_date=posted_date(t),
        description=naming.shown,
        original_description=naming.original,
        amount=app_amount,
        kind=kind,
        category_id=naming.category_id or category_id,
        merchant_normalized=normalize_merchant(naming.key),
        source="plaid",
        external_id=plaid_txn_id,
        raw_mcc=None,
        plaid_category_primary=(_plaid_category(t) or (None, None))[0],
        plaid_category_detailed=(_plaid_category(t) or (None, None))[1],
        location_city=location_city,
        location_region=location_region,
        trip_id=find_active_trip_for(
            db, scope, account.id, purchase_date(t),
            description=description,
            location_city=location_city,
            location_region=location_region,
        ),
    ))
    return "added"


def _apply_bank_update(db: Session, scope: Scope, account: AccountModel, row: TransactionModel, t) -> None:
    """Refresh a stored line with what the bank now says about it, keeping what the member decided: the kind, the category,
    a name they typed, sharing, trip and fund tags, and links to other lines."""
    app_amount = -t["amount"]
    description = t["name"] or t.get("merchant_name") or row.description
    location = t.get("location") or {}
    edited = _name_was_edited_by_hand(db, scope, row)
    sign_changed = (row.amount > 0) != (app_amount > 0)
    row.date = purchase_date(t)
    row.posted_date = posted_date(t)
    row.amount = app_amount
    if row.others_share is not None:
        row.others_share = min(row.others_share, abs(app_amount))
    # The kind is only worked out again when the money turns out to move the other way; otherwise whatever the line is
    # now stands, whether the app or the member set it.
    if sign_changed:
        row.kind = _classify_kind(t, app_amount, "credit" in (account.type or "").lower())
        row.category_id = None
    naming = description_rule_service.name_for_new(
        db, scope, description, row.kind,
        readable=plaid_display(t), city=location.get("city"), region=location.get("region"),
    )
    if edited:
        # Only the bank's own wording is refreshed, so a rename rule still matches it.
        row.original_description = description
    else:
        row.description = naming.shown
        row.original_description = naming.original
        row.merchant_normalized = normalize_merchant(naming.key)
    if row.category_id is None and naming.category_id:
        row.category_id = naming.category_id
    pfc = _plaid_category(t)
    if pfc:
        row.plaid_category_primary, row.plaid_category_detailed = pfc
    if row.category_id is None and row.kind in ("expense", "income"):
        row.category_id = categorize(
            db, description, kind=row.kind, scope=scope, mcc=None,
            plaid_category=pfc,
        )
    row.location_city = location.get("city")
    row.location_region = location.get("region")


def sync_item(db: Session, item: PlaidItemModel) -> dict:
    """Sync one Item. Raises on failure (caller — the scheduler or the
    manual-sync endpoint — decides how to record/isolate that)."""
    if item.status not in SYNCABLE_STATUSES or not item.access_token_encrypted:
        raise ValueError(f"Plaid item {item.id} is {item.status} — cannot sync.")

    # A background job has no logged-in user: it acts as the item's creator, inside the item's ledger.
    scope = Scope(user_id=item.user_id, ledger_id=item.ledger_id)
    # An existing Item always syncs with the keys it was created with.
    client = get_plaid_client_for_item(db, item)

    access_token = plaid_crypto.decrypt_token(item.access_token_encrypted)
    # v0.13.0: an account switched to "by hand" takes no part: nothing is added to it, no balance or holdings are refreshed.
    local_accounts = {
        a.plaid_account_id: a
        for a in db.query(AccountModel).filter(AccountModel.plaid_item_id == item.id, AccountModel.sync_enabled.isnot(False))
    }
    if not local_accounts:
        # Not an error — an Item can be "active" (login succeeded) with zero
        # committed AccountModel rows if the account-picker step (commit_
        # accounts) was never completed. Logged because this is otherwise a
        # completely silent no-op: no exception, no item.last_error, "0
        # added" looks identical to "synced fine, nothing new."
        logger.info(
            "Plaid sync for item %s (user %s, %s): no account on this item is syncing (none committed, or all switched to by hand) "
            "— nothing to sync. If accounts were meant to be tracked, the account picker step after linking wasn't completed.",
            item.id, item.user_id, item.institution_name,
        )
        return {"added": 0, "modified": 0, "removed": 0}

    if item.purpose == "investments":
        return _sync_investments_item(db, client, item, access_token, local_accounts)

    excluded = {
        (row.account_id, row.plaid_transaction_id)
        for row in db.query(PlaidExcludedTransactionModel).filter(
            PlaidExcludedTransactionModel.account_id.in_([a.id for a in local_accounts.values()])
        )
    }
    staged_ext_ids: set = set()
    adopted_row_ids: set = set()   # stored rows already matched to a Plaid transaction in this run (see _find_existing_twin)
    matched = 0

    added = modified = removed = 0
    gone = []
    cursor = item.cursor
    start_cursor = cursor
    restarts = 0
    has_more = True
    next_cursor = cursor

    while has_more:
        try:
            # Plaid's SDK rejects cursor=None outright (requires a str) — the
            # kwarg must be omitted entirely for the very first sync of an Item.
            request_kwargs = {"access_token": access_token}
            if cursor is not None:
                request_kwargs["cursor"] = cursor
            response = client.transactions_sync(TransactionsSyncRequest(**request_kwargs))
        except plaid.ApiException as e:
            # Plaid changed the data under us mid-pagination; its documented
            # remedy is to start the whole pagination over from the cursor
            # we began with. Already-staged rows are skipped via
            # staged_ext_ids, so nothing is double-inserted.
            if (
                _plaid_error_code(e) == "TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION"
                and restarts < _MAX_PAGINATION_RESTARTS
            ):
                restarts += 1
                cursor = start_cursor
                has_more = True
                continue
            raise RuntimeError(f"Plaid transactions_sync failed: {e.body}") from e

        for t in response["added"]:
            account = local_accounts.get(t["account_id"])
            if account is None:
                continue  # not one of the accounts the user chose to track
            outcome = ingest_added(db, scope, item, account, t, excluded, staged_ext_ids, adopted_row_ids)
            if outcome == "added":
                added += 1
            elif outcome == "matched":
                matched += 1
            elif outcome == "updated":
                modified += 1

        for t in response["modified"]:
            account = local_accounts.get(t["account_id"])
            if account is None:
                continue
            row = db.query(TransactionModel).filter(
                TransactionModel.account_id == account.id,
                TransactionModel.external_id == t["transaction_id"],
            ).first()
            if row is None:
                # Never synced (e.g. the user deleted+excluded it) — a
                # "modified" event must not resurrect it.
                continue
            _apply_bank_update(db, scope, account, row, t)
            modified += 1

        gone.extend(response["removed"])

        has_more = response["has_more"]
        next_cursor = response["next_cursor"]
        cursor = next_cursor

    for t in gone:
        account = local_accounts.get(t["account_id"])
        if account is None:
            continue
        removed += db.query(TransactionModel).filter(
            TransactionModel.account_id == account.id,
            TransactionModel.external_id == t["transaction_id"],
        ).delete()

    db.commit()
    # Cursor only advances after the full run succeeds — if a crash happens
    # mid-pagination above, db.commit() never runs and item.cursor stays at
    # its last known-good value, so the next attempt re-fetches from there
    # instead of silently skipping whatever wasn't processed.
    item.cursor = next_cursor
    item.last_sync_at = datetime.now(timezone.utc)
    item.status = "active"
    item.last_error = None
    for account in local_accounts.values():
        account.plaid_adopt_dedup = False   # the first full sync after a re-link has matched what was already stored
    db.commit()
    if matched:
        logger.info("Plaid item %s: %s transaction(s) matched to history that was already stored (re-link)", item.id, matched)

    # Everything below is best-effort and already-committed-safe: the
    # transactions above are saved, and neither a balance-refresh nor a
    # holdings failure may turn that successful sync into an error.
    _refresh_account_balances(db, client, access_token, local_accounts)

    return {"added": added, "modified": modified, "removed": removed}


def _name_was_edited_by_hand(db: Session, scope: Scope, row: TransactionModel) -> bool:
    """True when the stored name is neither the bank's wording nor what a rename rule or the tidy-up would make of it, so the
    member must have typed it. When in doubt (a name Plaid supplied that the tidy-up would not reproduce) the stored name is kept:
    leaving a name alone is the safe side of this guess."""
    if row.original_description is None:
        return False
    previous = description_rule_service.name_for_new(
        db, scope, row.original_description, row.kind, city=row.location_city, region=row.location_region,
    ).shown
    return row.description != previous


def description_of(t) -> str:
    return t["name"] or t.get("merchant_name") or "Plaid transaction"


def _correct_date(row: TransactionModel, t) -> None:
    """A line stored before 0.13.6 carries the POSTED date. Move it to the purchase date, but only while it still holds exactly the date
    the bank sent: if the member changed the date by hand it is theirs and stays. `posted_date` records that the line has been looked at."""
    if row.posted_date is not None or t.get("pending"):
        return
    wanted = purchase_date(t)
    if row.date == t["date"] and wanted != row.date:
        row.date = wanted
    if row.date in (t["date"], wanted):
        row.posted_date = t["date"]


def _fill_missing_category(db: Session, account, plaid_txn_id: str, description: str, t, scope: Scope) -> None:
    """For a transaction that's already stored: record Plaid's category on it
    (rows synced before it was kept), and — only if it still has no category —
    categorize it. A category that's already set is never touched."""
    row = db.query(TransactionModel).filter(
        TransactionModel.account_id == account.id,
        TransactionModel.external_id == plaid_txn_id,
    ).first()
    if row is None:
        return
    _correct_date(row, t)
    pfc = _plaid_category(t)
    if pfc:
        row.plaid_category_primary, row.plaid_category_detailed = pfc
    if row.category_id is not None or row.kind not in ("expense", "income"):
        return
    category_id = categorize(
        db, row.description or description, kind=row.kind, scope=scope, mcc=None,
        plaid_category=pfc,
    )
    if category_id is not None:
        row.category_id = category_id


def _sync_investments_item(db: Session, client, item: PlaidItemModel, access_token: str, local_accounts: dict) -> dict:
    """An investments-purpose Item (brokerage/401k/IRA) has no expense
    transactions to pull — its data is balances, holdings and investment
    transactions. A failure to even reach Plaid's accounts endpoint is a real
    failure here (strict), unlike an expense Item where the balance refresh
    is a best-effort extra."""
    plaid_accounts = _refresh_account_balances(db, client, access_token, local_accounts, strict=True)
    result = plaid_investment_sync_service.sync_item_investments(
        db, client, item, access_token, local_accounts, plaid_accounts,
    ) or {}
    item.last_sync_at = datetime.now(timezone.utc)
    item.status = "active"
    item.last_error = None
    db.commit()
    return {
        "added": 0, "modified": 0, "removed": 0,
        "holdings": int(result.get("holdings", 0)),
        "investment_transactions": int(result.get("investment_transactions", 0)),
    }


def _refresh_account_balances(
    db: Session, client, access_token: str, local_accounts: dict, strict: bool = False
) -> list:
    """Keeps 'Plaid reads the account' continuously true rather than a
    one-time snapshot from when the account was first linked — the account
    is locked from manual balance edits (see account_service.update_account),
    so this is the only thing that ever updates it after commit_accounts.
    Best-effort: a failure here must not fail the transaction sync that
    already succeeded and committed above. Returns Plaid's account list
    (empty on failure) so the investments sync can reuse it."""
    try:
        response = client.accounts_get(AccountsGetRequest(access_token=access_token))
    except plaid.ApiException as e:
        if strict:
            raise RuntimeError(f"Plaid accounts fetch failed: {e.body}") from e
        logger.warning("Plaid balance refresh failed: %s", e.body)
        return []

    for plaid_account in response["accounts"]:
        account = local_accounts.get(plaid_account["account_id"])
        if account is None:
            continue
        balances = plaid_account.get("balances")
        current = balances["current"] if balances else None
        if current is not None:
            # A brokerage whose cash sweep was carved out into a HYSA keeps
            # only the remainder here (see plaid_investment_sync_service) —
            # otherwise a holdings hiccup would reset it to the full total
            # and double-count the cash.
            carved = local_accounts.get(f"{plaid_account['account_id']}{plaid_investment_sync_service.CASH_SUFFIX}")
            value = round(current - carved.balance, 2) if carved is not None else current
            changed = account.balance != value
            account.balance = value
            # Accounts that count toward net worth — investments and synced
            # checking/savings — feed balance trends built from
            # balance_history: write a point when the balance moves (or on
            # the first sync) so synced accounts accumulate a history like
            # manually-tracked ones. Credit cards aren't part of net worth.
            counts_toward_net_worth = (
                (account.is_investment and not account.is_plaid_linked)
                or (account.is_plaid_linked and account_scope_service.is_cash_like_type(account.type))
            )
            if counts_toward_net_worth:
                has_history = db.query(BalanceHistoryModel.id).filter(
                    BalanceHistoryModel.account_id == account.id
                ).first()
                if changed or not has_history:
                    db.add(BalanceHistoryModel(
                        user_id=account.user_id, account_id=account.id,
                        balance=value, source="plaid",
                    ))
    db.commit()
    return list(response["accounts"])


def run_plaid_sync_all() -> None:
    """Background-scheduler entry point (see main.py). The work, and the rules for when a bank is retried, probed or left alone, live in
    plaid_health_service.run_due_items: one bank's trouble never stops the others and two runs never overlap."""
    from services import plaid_health_service  # imported here: that module imports this one
    plaid_health_service.run_due_items()
