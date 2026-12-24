from typing import List, Optional

from fastapi import APIRouter, Depends, Query, status
from sqlalchemy.orm import Session

from core.scope import Scope
from core.auth_deps import get_scope
from core.database import get_db
from schemas.bucket import BucketCreate, BucketUpdate, BucketResponse, PaymentRecord
from services import bucket_service

router = APIRouter(prefix="/api/buckets", tags=["buckets"])


@router.get("", response_model=List[BucketResponse])
def get_buckets(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return bucket_service.list_buckets(db, scope)


@router.post("", response_model=BucketResponse, status_code=status.HTTP_201_CREATED)
def create_bucket(
    bucket_data: BucketCreate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return bucket_service.create_bucket(db, bucket_data, scope)


@router.put("/{bucket_id}", response_model=BucketResponse, status_code=status.HTTP_200_OK)
def update_bucket(
    bucket_id: int,
    bucket_data: BucketUpdate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return bucket_service.update_bucket(db, bucket_id, bucket_data, scope)


@router.delete("/{bucket_id}", status_code=status.HTTP_200_OK)
def delete_bucket(
    bucket_id: int,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    bucket_service.delete_bucket(db, bucket_id, scope)
    return {
        "status": "success",
        "message": "Bucket removed. Proportional distribution updated across remaining nodes.",
    }


@router.get("/{bucket_id}/history")
def get_bucket_history(
    bucket_id: int,
    limit: Optional[int] = Query(None, ge=1, le=500),
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Every change to the goal's balance, newest first."""
    return bucket_service.get_history(db, bucket_id, scope, limit)


@router.post("/{bucket_id}/payments", status_code=status.HTTP_200_OK)
def record_bucket_payment(
    bucket_id: int,
    payment_data: PaymentRecord,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return bucket_service.record_bucket_payment(db, bucket_id, payment_data, scope)
