from datetime import date
from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy.orm import Session

from api.expenses import _txn_dict
from core.auth_deps import get_scope
from core.database import get_db
from core.scope import Scope
from schemas.carefree import CarefreeAdditionCreate, CarefreeAdditionUpdate, CarefreeCreate, CarefreeUpdate
from services import carefree_service

router = APIRouter(prefix="/api/carefree", tags=["carefree"])


# ---- several funds per ledger (v0.13.3) -----------------------------------------------------------------------------------------

@router.get("/funds")
def list_funds(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Every Carefree fund of the ledger, oldest first (an empty list when there are none)."""
    return carefree_service.list_details(db, scope)


@router.post("/funds", status_code=status.HTTP_201_CREATED)
def create_fund(payload: CarefreeCreate, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return carefree_service.create(db, scope, payload.name, payload.monthly_amount, payload.start)


@router.get("/funds/{fund_id}")
def get_fund(fund_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    carefree_service._require(db, scope, fund_id)
    return carefree_service.get_detail(db, scope, fund_id)


@router.put("/funds/{fund_id}")
def update_fund(fund_id: int, payload: CarefreeUpdate, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return carefree_service.update(db, scope, payload.name, payload.monthly_amount, fund_id=fund_id)


@router.delete("/funds/{fund_id}", status_code=status.HTTP_204_NO_CONTENT)
def delete_fund(fund_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    carefree_service.delete(db, scope, fund_id)


@router.get("/funds/{fund_id}/transactions")
def fund_transactions(fund_id: int, limit: int = 100, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return [_txn_dict(t) for t in carefree_service.list_tagged(db, scope, max(1, min(limit, 500)), fund_id=fund_id)]


# ---- money set aside from an income stream (v0.16.0) -----------------------------------------------------------------------------

def _month(value):
    if not value:
        return None
    try:
        return date(int(value[:4]), int(value[5:7]), 1)
    except (ValueError, IndexError):
        raise HTTPException(status_code=400, detail="month must look like 2026-12.")


@router.get("/streams")
def list_streams(month: Optional[str] = None, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """The ledger's income streams and what each has left to set aside in a month (this month by default)."""
    return carefree_service.list_streams(db, scope, _month(month))


@router.get("/funds/{fund_id}/additions")
def list_additions(fund_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return carefree_service.list_additions(db, scope, fund_id)


@router.post("/funds/{fund_id}/additions", status_code=status.HTTP_201_CREATED)
def add_money(fund_id: int, payload: CarefreeAdditionCreate, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return carefree_service.add_money(db, scope, fund_id, payload.income_source_id, payload.income_category_id, payload.amount, payload.percent, payload.note, _month(payload.month))


@router.put("/funds/{fund_id}/additions/{addition_id}")
def update_addition(fund_id: int, addition_id: int, payload: CarefreeAdditionUpdate, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return carefree_service.update_addition(db, scope, fund_id, addition_id, payload.amount, payload.percent, payload.note)


@router.delete("/funds/{fund_id}/additions/{addition_id}", status_code=status.HTTP_204_NO_CONTENT)
def delete_addition(fund_id: int, addition_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    carefree_service.delete_addition(db, scope, fund_id, addition_id)


# ---- the single-fund routes of v0.13.1 and v0.13.2, kept so those apps keep working: they mean the ledger's oldest fund -----------

@router.get("")
def get_first_fund(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """The ledger's oldest Carefree fund, or null when there is none (older apps)."""
    return carefree_service.get_detail(db, scope)


@router.post("", status_code=status.HTTP_201_CREATED)
def create_first_fund(payload: CarefreeCreate, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return carefree_service.create(db, scope, payload.name, payload.monthly_amount, payload.start, legacy_single=True)


@router.put("")
def update_first_fund(payload: CarefreeUpdate, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return carefree_service.update(db, scope, payload.name, payload.monthly_amount)


@router.delete("", status_code=status.HTTP_204_NO_CONTENT)
def delete_first_fund(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    carefree_service.delete(db, scope)


@router.get("/transactions")
def first_fund_transactions(limit: int = 100, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return [_txn_dict(t) for t in carefree_service.list_tagged(db, scope, max(1, min(limit, 500)))]
