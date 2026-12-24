"""Syncing is chosen per account (v0.13.0).

A bank-linked account is either **Synced** (the bank feeds it) or **By hand** (`sync_enabled` False): nothing syncs into it and the
app lets the member edit it like any hand-kept account. It can be switched either way, any time.

* **Pausing** is instant and reversible. The bank connection and all history stay; only new syncing stops (the sync job skips the account).
* **Resuming** first asks the bank for what happened while it was by hand (a date-range fetch, because the bank's change cursor belongs to
  the whole login and has moved on without this account). If the member typed in things that look like bank transactions (same amount,
  within a few days), the app offers each as a pair: *merge* (the default: the typed line becomes the bank's, keeping the member's
  name, category and notes) or *keep both*. Nothing is written until the member confirms, and the account only flips back to Synced once
  the bank has answered, so a bank that is down never leaves an account half-resumed.

Investment accounts have no transactions to backfill: resuming just turns syncing back on, and the next sync refreshes balances and holdings.
"""
from datetime import date, timedelta
from typing import Dict, List, Optional

import plaid
from fastapi import HTTPException
from plaid.model.transactions_get_request import TransactionsGetRequest
from plaid.model.transactions_get_request_options import TransactionsGetRequestOptions
from sqlalchemy.orm import Session

from core import plaid_crypto, plaid_errors
from core.plaid_client import get_plaid_client_for_item
from core.readable_name import plaid_display, tidy
from core.scope import Scope
from models.account import AccountModel
from models.plaid_item import PlaidExcludedTransactionModel, PlaidItemModel
from models.transaction import TransactionModel
from services import ledger_service
from services.plaid_sync_service import _plaid_category, ingest_added, posted_date, purchase_date
from core import clock

MATCH_DAYS = 3            # a typed line and a bank line this far apart, with the same amount, are probably the same purchase
BACKFILL_MARGIN_DAYS = 7  # ask the bank for a little before the pause, in case a pending charge settled afterwards
_PAGE = 500
_MERGE, _KEEP = "merge", "keep"


def _linked_account(db: Session, scope: Scope, account_id: int) -> AccountModel:
    account = ledger_service.require_account(db, account_id, scope)
    if account.plaid_account_id is None:
        raise HTTPException(status_code=400, detail="This account is not linked to a bank, so there is nothing to sync. Link the bank first.")
    return account


def pause(db: Session, scope: Scope, account_id: int) -> AccountModel:
    """Switch a linked account to By hand. Instant; the bank connection and history stay. Idempotent."""
    account = _linked_account(db, scope, account_id)
    if account.sync_enabled is not False:
        account.sync_enabled = False
        account.sync_paused_at = clock.today()
        db.commit()
        db.refresh(account)
    return account


def _item(db: Session, account: AccountModel) -> PlaidItemModel:
    item = db.get(PlaidItemModel, account.plaid_item_id) if account.plaid_item_id else None
    if item is None or not item.access_token_encrypted:
        raise HTTPException(
            status_code=400,
            detail="This account's bank connection was removed, so it cannot sync. Link the bank again to sync it.",
        )
    return item


def _since(account: AccountModel) -> date:
    return (account.sync_paused_at or clock.today()) - timedelta(days=BACKFILL_MARGIN_DAYS)


def _fetch(db: Session, account: AccountModel, item: PlaidItemModel) -> List[dict]:
    """Everything the bank has for this one account from shortly before the pause until today."""
    client = get_plaid_client_for_item(db, item)
    token = plaid_crypto.decrypt_token(item.access_token_encrypted)
    start, end = _since(account), clock.today()
    out: List[dict] = []
    offset = 0
    try:
        while True:
            options = TransactionsGetRequestOptions(account_ids=[account.plaid_account_id], count=_PAGE, offset=offset)
            response = client.transactions_get(TransactionsGetRequest(access_token=token, start_date=start, end_date=end, options=options))
            page = list(response["transactions"])
            out.extend(page)
            offset += len(page)
            if not page or offset >= response["total_transactions"]:
                break
    except Exception as exc:  # never show Plaid's raw text (invariant 16): say what to do instead
        guidance = plaid_errors.classify(exc).guidance
        raise HTTPException(
            status_code=502,
            detail=f"Could not reach your bank to catch up on what happened while this account was by hand. {guidance.what} The account was not changed; try again in a moment.",
        ) from exc
    return out


def _excluded(db: Session, account: AccountModel) -> set:
    return {(r.account_id, r.plaid_transaction_id) for r in db.query(PlaidExcludedTransactionModel).filter(PlaidExcludedTransactionModel.account_id == account.id)}


def _new_lines(db: Session, account: AccountModel, fetched: List[dict]) -> List[dict]:
    """The bank's lines this account does not have yet (not already stored, not ones the member deleted before)."""
    ids = [t["transaction_id"] for t in fetched]
    have = set()
    if ids:
        have = {r[0] for r in db.query(TransactionModel.external_id).filter(TransactionModel.account_id == account.id, TransactionModel.external_id.in_(ids))}
    excluded = _excluded(db, account)
    return [t for t in fetched if t["transaction_id"] not in have and (account.id, t["transaction_id"]) not in excluded]


def _matches(db: Session, account: AccountModel, new_lines: List[dict]) -> Dict[int, dict]:
    """Typed (not bank-fed) lines on this account since the pause, paired one-to-one with a bank line of the same amount within a few days.
    Returns {typed transaction id: bank line}. Closest date wins; each bank line is used once."""
    typed = (
        db.query(TransactionModel)
        .filter(
            TransactionModel.account_id == account.id,
            TransactionModel.source != "plaid",
            TransactionModel.date >= _since(account),
            TransactionModel.kind.in_(("expense", "income")),
        )
        .order_by(TransactionModel.date.asc(), TransactionModel.id.asc())
        .all()
    )
    used: set = set()
    out: Dict[int, dict] = {}
    for row in typed:
        best, best_gap = None, None
        for t in new_lines:
            if t["transaction_id"] in used or abs(-t["amount"] - row.amount) >= 0.005:
                continue
            gap = abs((purchase_date(t) - row.date).days)
            if gap <= MATCH_DAYS and (best is None or gap < best_gap):
                best, best_gap = t, gap
        if best is not None:
            used.add(best["transaction_id"])
            out[row.id] = best
    return out


def _shown(t: dict) -> str:
    return plaid_display(t) or tidy(t["name"] or t.get("merchant_name") or "") or "Bank transaction"


def preview(db: Session, scope: Scope, account_id: int) -> dict:
    """What resuming would do, written nowhere: the bank's lines since the pause and which of the member's typed lines look like them."""
    account = _linked_account(db, scope, account_id)
    if account.sync_enabled is not False:
        raise HTTPException(status_code=400, detail="This account is already syncing.")
    item = _item(db, account)
    if item.purpose == "investments":
        return {"since": _since(account).isoformat(), "incoming": [], "new_count": 0, "matches": []}
    new_lines = _new_lines(db, account, _fetch(db, account, item))
    pairs = _matches(db, account, new_lines)
    rows = {r.id: r for r in db.query(TransactionModel).filter(TransactionModel.id.in_(list(pairs)))} if pairs else {}
    return {
        "since": _since(account).isoformat(),
        "incoming": [
            {"id": t["transaction_id"], "date": purchase_date(t).isoformat(), "description": _shown(t), "amount": round(-t["amount"], 2), "pending": bool(t.get("pending"))}
            for t in new_lines
        ],
        "new_count": len(new_lines) - len(pairs),
        "matches": [
            {
                "typed": {"id": rid, "description": rows[rid].description, "amount": rows[rid].amount, "date": rows[rid].date.isoformat()},
                "bank": {"id": t["transaction_id"], "description": _shown(t), "amount": round(-t["amount"], 2), "date": purchase_date(t).isoformat()},
            }
            for rid, t in pairs.items()
        ],
    }


def resume(db: Session, scope: Scope, account_id: int, decisions: Optional[Dict[int, str]] = None) -> dict:
    """Switch a linked account back to Synced. `decisions` maps a typed line's id to "merge" or "keep" (default: merge). Fetches first;
    only when the bank has answered is anything written."""
    decisions = decisions or {}
    for action in decisions.values():
        if action not in (_MERGE, _KEEP):
            raise HTTPException(status_code=400, detail="Each decision must be 'merge' or 'keep'.")
    account = _linked_account(db, scope, account_id)
    if account.sync_enabled is not False:
        return {"added": 0, "merged": 0, "kept_both": 0}
    item = _item(db, account)
    added = merged = kept = 0
    if item.purpose != "investments":
        new_lines = _new_lines(db, account, _fetch(db, account, item))
        pairs = _matches(db, account, new_lines)
        rows = {r.id: r for r in db.query(TransactionModel).filter(TransactionModel.id.in_(list(pairs)))} if pairs else {}
        staged: set = set()
        for rid, t in pairs.items():
            if decisions.get(rid, _MERGE) != _MERGE:
                kept += 1
                continue
            _adopt(rows[rid], t)
            staged.add(t["transaction_id"])
            merged += 1
        excluded = _excluded(db, account)
        adopted: set = set()
        for t in new_lines:
            if t["transaction_id"] in staged:
                continue
            if ingest_added(db, scope, item, account, t, excluded, staged, adopted) == "added":
                added += 1
    account.sync_enabled = True
    account.sync_paused_at = None
    db.commit()
    db.refresh(account)
    return {"added": added, "merged": merged, "kept_both": kept}


def _adopt(row: TransactionModel, t: dict) -> None:
    """Make a typed line the bank's: it takes the bank's id, date and amount, and keeps the member's name, category and notes.
    The bank's wording is kept so rename rules still match it."""
    row.external_id = t["transaction_id"]
    row.source = "plaid"
    row.date = purchase_date(t)
    row.posted_date = posted_date(t)
    row.amount = -t["amount"]
    raw = t["name"] or t.get("merchant_name") or ""
    if raw and row.description != raw:
        row.original_description = raw
    pfc = _plaid_category(t)
    if pfc:
        row.plaid_category_primary, row.plaid_category_detailed = pfc
    location = t.get("location") or {}
    row.location_city = location.get("city") or row.location_city
    row.location_region = location.get("region") or row.location_region
