from typing import List

from fastapi import APIRouter, Depends, status
from sqlalchemy.orm import Session

from core.scope import Scope
from core.auth_deps import get_scope
from core.database import get_db
from schemas.plaid_schema import (
    ExchangeResponse,
    ExpenseMode,
    LinkTokenResponse,
    PlaidAccountOption,
    PlaidAccountSelection,
    PlaidConnectionStatus,
    PlaidItemEvent,
    PlaidItemResponse,
    PublicTokenExchange,
    RecheckResult,
    SyncResult,
)
from schemas.account import AccountResponse
from services import plaid_health_service, plaid_service

router = APIRouter(prefix="/api/plaid", tags=["Plaid"])


@router.post("/create_link_token", response_model=LinkTokenResponse)
def create_link_token(
    item_id: int | None = None,
    purpose: str = "expenses",
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """item_id given → update-mode token to add investments to that
    existing bank; omitted → a normal new-bank Link token."""
    return {"link_token": plaid_service.create_link_token(db, scope, item_id, purpose)}


@router.post("/exchange_public_token", response_model=ExchangeResponse)
def exchange_public_token(
    payload: PublicTokenExchange,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    item = plaid_service.exchange_public_token(
        db, payload.public_token, payload.institution_id, payload.institution_name, scope,
        payload.purpose,
    )
    return {"item": plaid_health_service.item_view(item)}


@router.get("/items", response_model=List[PlaidItemResponse])
def list_items(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return [plaid_health_service.item_view(i) for i in plaid_service.list_items(db, scope)]


@router.get("/items/{item_id}/accounts", response_model=List[PlaidAccountOption])
def list_available_accounts(
    item_id: int,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return plaid_service.list_available_accounts(db, item_id, scope)


@router.post("/items/{item_id}/accounts", response_model=List[AccountResponse], status_code=status.HTTP_201_CREATED)
def commit_accounts(
    item_id: int,
    payload: PlaidAccountSelection,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return plaid_service.commit_accounts(db, item_id, payload.plaid_account_ids, scope, payload.adopt)


@router.post("/items/{item_id}/sync", response_model=SyncResult)
def sync_item(
    item_id: int,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return plaid_service.manual_sync(db, item_id, scope)


@router.post("/items/{item_id}/check", response_model=PlaidItemResponse)
def check_item(item_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """"Try again now": bring the bank up to date and return its state (never an error for bank trouble)."""
    return plaid_service.check_item(db, item_id, scope)


@router.post("/items/{item_id}/repair-link-token", response_model=LinkTokenResponse)
def repair_link_token(item_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """A Link update-mode token: the member signs in again and the SAME connection recovers (no new Plaid connection is used)."""
    return {"link_token": plaid_service.repair_link_token(db, item_id, scope)}


@router.post("/items/{item_id}/repaired", response_model=PlaidItemResponse)
def repaired(item_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """The app calls this after Link's update mode succeeds: verify, sync at once and return the new state."""
    return plaid_service.complete_repair(db, item_id, scope)


@router.get("/items/{item_id}/events", response_model=List[PlaidItemEvent])
def item_events(item_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """What happened to this bank, newest first (changes only)."""
    plaid_service.get_item_for_scope(db, item_id, scope)
    return [plaid_health_service.event_view(e) for e in plaid_health_service.list_events(db, item_id)]


@router.post("/items/{item_id}/recheck", response_model=RecheckResult)
def recheck_item(item_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Ask Plaid to go to the bank now, then sync. The server syncs again by itself shortly after to collect what Plaid fetched."""
    return plaid_service.recheck_item(db, item_id, scope)


@router.post("/items/{item_id}/rescan-categories", response_model=SyncResult)
def rescan_categories(
    item_id: int,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return plaid_service.rescan_categories(db, item_id, scope)


@router.delete("/items/{item_id}", response_model=PlaidItemResponse)
def disconnect_item(
    item_id: int,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return plaid_health_service.item_view(plaid_service.disconnect_item(db, item_id, scope))


@router.get("/expense-mode", response_model=ExpenseMode)
def get_expense_mode(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return {"mode": plaid_service.get_expense_mode(db, scope)}


@router.put("/expense-mode", response_model=ExpenseMode)
def set_expense_mode(
    payload: ExpenseMode,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return {"mode": plaid_service.set_expense_mode(db, payload.mode, scope)}


# NOTE: there is deliberately no investment-mode counterpart to the pair
# above any more — manual and Plaid-synced investment accounts always show
# together now (see account_scope_service.py), so there's nothing left for
# a household-wide investment manual/auto switch to gate.


@router.get("/connection-status", response_model=PlaidConnectionStatus)
def connection_status(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return plaid_service.get_connection_status(db, scope)
