from typing import List

from fastapi import APIRouter, Depends, status
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from core.auth_deps import get_scope
from core.database import get_db
from core.scope import Scope
from services import home_service, mortgage_rate_service

router = APIRouter(prefix="/api/home", tags=["home"])


class ScenarioCreate(BaseModel):
    name: str = Field(..., min_length=1, max_length=60)
    data: dict


@router.get("/rates")
def get_rates(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """The weekly national average mortgage rates for 30, 20 and 15 years (null when they cannot be loaded)."""
    return mortgage_rate_service.get_rates(db)


@router.get("/prefill")
def get_prefill(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Figures from the ledger the planner can start from."""
    return home_service.prefill(db, scope)


@router.get("/scenarios")
def list_scenarios(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)) -> List[dict]:
    return home_service.list_scenarios(db, scope)


@router.post("/scenarios", status_code=status.HTTP_201_CREATED)
def create_scenario(payload: ScenarioCreate, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return home_service.create_scenario(db, scope, payload.name, payload.data)


@router.delete("/scenarios/{scenario_id}")
def delete_scenario(scenario_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    home_service.delete_scenario(db, scope, scenario_id)
    return {"status": "success"}
