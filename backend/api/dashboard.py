from typing import List

from fastapi import APIRouter, Depends
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from core.auth_deps import get_scope
from core.database import get_db
from core.scope import Scope
from services import dashboard_service

router = APIRouter(prefix="/api/dashboard", tags=["dashboard"])


class WidgetPlacement(BaseModel):
    id: str
    size: str
    hidden: bool = False


class LayoutRequest(BaseModel):
    widgets: List[WidgetPlacement] = Field(..., max_length=40)


@router.get("/overview")
def get_overview(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Cash flow, runway, spending trend and what needs attention: the aggregates the Overview widgets need."""
    return dashboard_service.overview(db, scope)


@router.get("/layout")
def get_layout(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """The caller's own Overview layout, or the MoneyMan default if they have not customized it."""
    return dashboard_service.get_layout(db, scope)


@router.put("/layout")
def save_layout(payload: LayoutRequest, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return dashboard_service.save_layout(db, scope, [w.dict() for w in payload.widgets])


@router.delete("/layout")
def reset_layout(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Back to the MoneyMan default."""
    return dashboard_service.reset_layout(db, scope)
