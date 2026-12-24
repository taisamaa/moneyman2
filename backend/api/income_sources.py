from typing import List

from fastapi import APIRouter, Depends, status
from sqlalchemy.orm import Session

from core.auth_deps import get_scope
from core.database import get_db
from core.scope import Scope
from schemas.income_source import IncomeSourceCreate, IncomeSourceUpdate
from services import income_source_service

router = APIRouter(prefix="/api/income-sources", tags=["income-sources"])


@router.get("")
def list_income_sources(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)) -> List[dict]:
    return income_source_service.list_sources(db, scope)


@router.post("", status_code=status.HTTP_201_CREATED)
def create_income_source(payload: IncomeSourceCreate, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return income_source_service.create_source(db, payload, scope)


@router.put("/{source_id}")
def update_income_source(source_id: int, payload: IncomeSourceUpdate, db: Session = Depends(get_db),
                         scope: Scope = Depends(get_scope)):
    return income_source_service.update_source(db, source_id, payload, scope)


@router.delete("/{source_id}")
def delete_income_source(source_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    income_source_service.delete_source(db, source_id, scope)
    return {"status": "success"}
