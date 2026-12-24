"""The contribution history of a bucket (v0.11.0): one row per change to its balance. Callers change `bucket.balance` and then call
`log_change` in the same transaction; nothing here commits."""
from typing import List, Optional

from sqlalchemy.orm import Session

from models.bucket import BucketModel
from models.bucket_history import BucketHistoryModel

# Not savings: the balance a bucket started with. Left out of the monthly-saving average and used as the pace baseline.
STARTING_KINDS = ("opening", "seed")


def log_change(db: Session, bucket: BucketModel, amount: float, kind: str, note: Optional[str] = None) -> None:
    """Record that `bucket.balance` just moved by `amount` (signed). Call AFTER the balance has been updated."""
    if amount == 0 and kind not in STARTING_KINDS:
        return
    db.add(BucketHistoryModel(
        bucket_id=bucket.id, kind=kind, amount=round(amount, 2), balance_after=round(bucket.balance or 0.0, 2), note=note))


def list_history(db: Session, bucket_id: int, limit: Optional[int] = None) -> List[BucketHistoryModel]:
    q = db.query(BucketHistoryModel).filter(BucketHistoryModel.bucket_id == bucket_id).order_by(
        BucketHistoryModel.created_at.desc(), BucketHistoryModel.id.desc())
    return q.limit(limit).all() if limit else q.all()
