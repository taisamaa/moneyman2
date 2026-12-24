"""Non-monthly expenses (v0.14.0): spread a charge over the months it covers, match its refund, and the Recurring & spread overview.
See services/spread_service.py and services/recurring_spread_service.py."""
from fastapi import APIRouter, Depends
from sqlalchemy.orm import Session

from core.auth_deps import get_scope
from core.database import get_db
from core.scope import Scope
from schemas.expense import SpreadRefund, SpreadSet
from services import recurring_spread_service, spread_service

router = APIRouter(prefix="/api/spreads", tags=["spreads"])


@router.get("/overview")
def overview(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """What the member can count on each month: recurring charges plus the monthly share of spread charges, with the plans."""
    return recurring_spread_service.overview(db, scope)


@router.get("/refund-suggestions/{credit_id}")
def refund_suggestions(credit_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Spread charges a credit could be a refund of (proposals only)."""
    return spread_service.refund_suggestions(db, scope, credit_id)


@router.get("/{transaction_id}")
def get_spread(transaction_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return spread_service.get_view(db, scope, transaction_id)


@router.put("/{transaction_id}")
def put_spread(transaction_id: int, payload: SpreadSet, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Spread an expense over `months` months from `start_month` ("YYYY-MM"), or change an existing spread."""
    return spread_service.set_spread(db, scope, transaction_id, payload.start_month, payload.months)


@router.delete("/{transaction_id}")
def delete_spread(transaction_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return spread_service.remove(db, scope, transaction_id)


@router.post("/{transaction_id}/refund")
def match_refund(transaction_id: int, payload: SpreadRefund, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Match a credit as a refund of this spread charge: the spread shrinks to what was not refunded, in every month."""
    return spread_service.match_refund(db, scope, transaction_id, payload.credit_id, payload.amount)
