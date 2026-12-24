from typing import List, Optional

from fastapi import APIRouter, Depends, status
from sqlalchemy.orm import Session

from core.scope import Scope
from core.auth_deps import get_scope
from core.database import get_db
from schemas.account import (
    AccountCreate,
    AccountUpdate,
    AccountResponse,
    BalanceHistoryEntryCreate,
    BalanceHistoryEntryUpdate,
    BalanceHistoryEntryResponse,
    DepositRequest,
    NetWorthBreakdownResponse,
    NetWorthHistoryResponse,
    SyncResumeRequest,
)
from services import ledger_service
from services import account_scope_service, account_service, account_sync_service, investment_service

router = APIRouter(prefix="/api/accounts", tags=["accounts"])

@router.get("", response_model=List[AccountResponse])
def get_accounts(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return account_service.list_accounts(db, scope)


@router.post("", response_model=AccountResponse, status_code=status.HTTP_201_CREATED)
def create_account(
    account_data: AccountCreate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return account_service.create_account(db, account_data, scope)


@router.get("/net-worth-breakdown", response_model=NetWorthBreakdownResponse, status_code=status.HTTP_200_OK)
def get_net_worth_breakdown(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Current net worth split into cash / investments / debt — same accounts,
    same total as the history endpoint's latest point, grouped by kind."""
    return account_service.get_net_worth_breakdown(db, scope)


@router.get("/net-worth-history", response_model=NetWorthHistoryResponse, status_code=status.HTTP_200_OK)
def net_worth_history(
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Aggregated net worth (sum of eligible account balances) at every date
    any account's balance changed — powers the dashboard trend chart."""
    return account_service.get_net_worth_history(db, scope)


@router.put("/{account_id}", response_model=AccountResponse, status_code=status.HTTP_200_OK)
def update_account(
    account_id: int,
    account_data: AccountUpdate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return account_service.update_account(db, account_id, account_data, scope)


@router.delete("/{account_id}", status_code=status.HTTP_200_OK)
def delete_account(
    account_id: int,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    account_service.delete_account(db, account_id, scope)
    return {"status": "success", "message": "Account removed."}

@router.post("/{account_id}/deposit", status_code=status.HTTP_200_OK)
def deposit_to_account(
    account_id: int,
    deposit: DepositRequest,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return account_service.deposit_to_account(account_id, deposit, db, scope)


@router.get("/{account_id}/history", status_code=status.HTTP_200_OK)
def account_history(
    account_id: int,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Raw balance-over-time points for the account's chart."""
    return account_service.get_balance_history(db, account_id, scope)


@router.post("/{account_id}/history", response_model=BalanceHistoryEntryResponse, status_code=status.HTTP_201_CREATED)
def add_balance_history_entry(
    account_id: int,
    entry_data: BalanceHistoryEntryCreate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Backfill a past balance for this account (e.g. an earlier month's
    HYSA/401k total) — adds a dated point to the trend chart only, the
    account's current live balance is untouched."""
    return account_service.add_balance_history_entry(db, account_id, scope, entry_data)


@router.put("/{account_id}/history/{entry_id}", response_model=BalanceHistoryEntryResponse, status_code=status.HTTP_200_OK)
def update_balance_history_entry(
    account_id: int,
    entry_id: int,
    entry_data: BalanceHistoryEntryUpdate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return account_service.update_balance_history_entry(db, account_id, entry_id, scope, entry_data)


@router.delete("/{account_id}/history/{entry_id}", status_code=status.HTTP_200_OK)
def delete_balance_history_entry(
    account_id: int,
    entry_id: int,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    account_service.delete_balance_history_entry(db, account_id, entry_id, scope)
    return {"status": "success", "message": "Balance history entry removed."}


@router.get("/{account_id}/activity", status_code=status.HTTP_200_OK)
def get_cash_activity(account_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Deposits/withdrawals for a HYSA carved out of a brokerage's cash sweep
    (empty for every other account)."""
    return investment_service.get_cash_activity(db, account_id, scope)


@router.get("/{account_id}/analysis", status_code=status.HTTP_200_OK)
def account_analysis(
    account_id: int,
    year: Optional[int] = None,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Month-to-month / YTD / total / specific-year % change + balances."""
    return account_service.get_account_analysis(db, account_id, scope, year)


# ── per-account syncing (v0.13.0) ────────────────────────────────────────────

@router.post("/{account_id}/sync/pause", response_model=AccountResponse)
def pause_account_sync(account_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Switch a bank-linked account to By hand. Instant and reversible; the bank link and history stay."""
    account = account_sync_service.pause(db, scope, account_id)
    return account_scope_service.annotate_ledger_visibility(db, scope, [account])[0]


@router.get("/{account_id}/sync/resume-preview")
def preview_account_sync_resume(account_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """What switching back to Synced would do: the bank's lines since the pause and which typed lines look like them. Writes nothing."""
    return account_sync_service.preview(db, scope, account_id)


@router.post("/{account_id}/sync/resume", response_model=AccountResponse)
def resume_account_sync(account_id: int, payload: SyncResumeRequest, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Switch back to Synced, catching up on what the bank recorded meanwhile (typed lines that match are merged or kept, as decided)."""
    account_sync_service.resume(db, scope, account_id, payload.decisions)
    account = ledger_service.require_account(db, account_id, scope)
    return account_scope_service.annotate_ledger_visibility(db, scope, [account])[0]
