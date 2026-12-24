from datetime import date
from typing import List, Optional

from fastapi import APIRouter, Depends, Query, status
from sqlalchemy.orm import Session

from core.scope import Scope
from core.auth_deps import get_scope
from core.database import get_db
from schemas.trip import TripCreate, TripUpdate
from services import trip_service

router = APIRouter(prefix="/api/trips", tags=["trips"])


@router.get("")
def list_trips(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return trip_service.list_trips(db, scope)


@router.post("", status_code=status.HTTP_201_CREATED)
def create_trip(
    payload: TripCreate, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)
):
    trip = trip_service.create_trip(db, payload, scope)
    return trip_service.get_trip_detail(db, trip.id, scope)


@router.get("/{trip_id}")
def get_trip(
    trip_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)
):
    return trip_service.get_trip_detail(db, trip_id, scope)


@router.get("/{trip_id}/candidate-transactions")
def get_candidate_transactions(
    trip_id: int,
    start: Optional[date] = None,
    end: Optional[date] = None,
    search: Optional[str] = None,
    account_ids: Optional[List[int]] = Query(None),
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Transactions the "+ Add transaction" picker can offer: on one of the
    trip's own accounts, not already on a trip. Defaults to the trip's dates
    ±3 days; `start`/`end` widen it; `search` looks across all dates;
    `account_ids` narrows to some of the trip's cards."""
    return trip_service.list_candidate_transactions(
        db, trip_id, scope, start, end, search, account_ids
    )


@router.put("/{trip_id}")
def update_trip(
    trip_id: int,
    payload: TripUpdate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    trip_service.update_trip(db, trip_id, payload, scope)
    return trip_service.get_trip_detail(db, trip_id, scope)


@router.delete("/{trip_id}", status_code=status.HTTP_204_NO_CONTENT)
def delete_trip(
    trip_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)
):
    trip_service.delete_trip(db, trip_id, scope)
