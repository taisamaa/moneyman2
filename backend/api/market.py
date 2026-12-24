from datetime import date
from typing import Optional

from fastapi import APIRouter, Depends
from sqlalchemy.orm import Session

from core.auth_deps import get_scope
from core.database import get_db
from core.scope import Scope
from services import market_index_service

router = APIRouter(prefix="/api/market", tags=["market"])


@router.get("/indices")
def get_indices(
    start: Optional[date] = None,
    end: Optional[date] = None,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Daily closes of the S&P 500, Dow and Nasdaq Composite (FRED), for comparing a portfolio. ``series`` is null when none can be loaded."""
    return market_index_service.get_indices(db, start, end)
