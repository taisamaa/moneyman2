"""Shared expenses: match the credits (Venmo/Zelle received) that repay them (v0.12.0). See services/repayment_service.py."""
from fastapi import APIRouter, Depends, status
from sqlalchemy.orm import Session

from core.auth_deps import get_scope
from core.database import get_db
from core.scope import Scope
from schemas.expense import RepaymentCreate
from services import repayment_service

router = APIRouter(prefix="/api/repayments", tags=["repayments"])


@router.get("/expense/{expense_id}")
def expense_repayments(expense_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """What has been repaid on one expense, what is still owed and its status."""
    return repayment_service.get_expense_view(db, scope, expense_id)


@router.get("/credit/{credit_id}")
def credit_repayments(credit_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Which expenses one credit has been matched to and how much of it is still unmatched."""
    return repayment_service.get_credit_view(db, scope, credit_id)


@router.get("/credit/{credit_id}/suggestions")
def credit_suggestions(credit_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Open shared expenses this credit could repay (proposals only; nothing is matched until the member confirms)."""
    return repayment_service.suggestions(db, scope, credit_id)


@router.get("/credits/open")
def open_credits(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Recent credits with money still left to match, and how much is left on each."""
    return repayment_service.open_credits(db, scope)


@router.post("", status_code=status.HTTP_201_CREATED)
def create_repayment(payload: RepaymentCreate, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return repayment_service.create_or_update(db, scope, payload.expense_id, payload.credit_id, payload.amount)


@router.delete("/{repayment_id}")
def delete_repayment(repayment_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return repayment_service.delete(db, scope, repayment_id)
