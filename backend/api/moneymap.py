"""The Money Map: where a period's money went and each budget category against its budget (v0.12.0). See services/moneymap_service.py."""
from datetime import date
from typing import Optional

from fastapi import APIRouter, Depends, Query
from sqlalchemy.orm import Session

from core.auth_deps import get_scope
from core.database import get_db
from core.scope import Scope
from services import budget_service, moneymap_service

router = APIRouter(prefix="/api/moneymap", tags=["moneymap"])


@router.get("")
def get_moneymap(
    period: str = Query("month", pattern="^(month|ytd|year)$"),
    month: Optional[str] = Query(None, description="YYYY-MM, for period=month; default this month."),
    year: Optional[int] = Query(None, description="Calendar year the budget year starts in, for ytd/year; default the current budget year."),
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    target = budget_service.parse_month(month) if month else None
    return moneymap_service.moneymap(db, scope, period, target, year)
