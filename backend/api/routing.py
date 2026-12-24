from fastapi import APIRouter, Depends
from pydantic import BaseModel, Field
from sqlalchemy.orm import Session

from core.auth_deps import get_scope
from core.database import get_db
from core.scope import Scope
from services import routing_service

router = APIRouter(prefix="/api/routing", tags=["routing"])


class FixRequest(BaseModel):
    bucket_id: int
    option_index: int = Field(0, ge=0)


@router.get("")
def get_routing(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """How each income is split between goals, plus what to fix."""
    return routing_service.build_routing(db, scope)


@router.post("/fix")
def apply_routing_fix(payload: FixRequest, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Apply one fix for a short goal. The response carries `undo`: the goal's previous rules, which PUT /api/buckets/{id} accepts."""
    return routing_service.apply_fix(db, scope, payload.bucket_id, payload.option_index)
