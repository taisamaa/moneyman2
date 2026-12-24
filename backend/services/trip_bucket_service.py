"""Tie a bucket (e.g. "Travel") to trip spend: every expense tagged to a trip
is deducted from the linked bucket's balance, so the bucket shows what's
left to spend on travel.

Correctness comes from `reconcile`, not from hooking every write path. The
set of deductions that SHOULD exist is a pure function of the data — every
expense with a trip_id on the ledger's accounts (Ignored-style categories
excluded, same as the snapshot's Trips row), all time. `reconcile` diffs that
against what's recorded in trip_bucket_deductions and moves the bucket by the
difference, so a transaction edited, deleted, un-tagged, re-tagged, imported,
synced, or swept into a trip by a bulk backfill is always corrected the next
time anything reads or changes bucket balances (bucket list/payment/deposit/
update, the snapshot, link/unlink). It is idempotent: running it twice
changes nothing the second time.

Only the BUCKET's balance moves. The account balance is untouched (a bucket
is an earmark; the transaction itself already affected the account). Don't
also record a bucket payment for a trip expense — that would deduct twice.
"""
from typing import Optional

from fastapi import HTTPException
from sqlalchemy import or_

from core.scope import Scope
from sqlalchemy.orm import Session

from models.bucket import BucketModel
from models.ledger import LedgerModel, TripBucketDeductionModel
from models.transaction import TransactionModel
from models.user import UserModel
from services import bucket_history_service, budget_service, ledger_service, retirement_service


def _desired(db: Session, ledger: LedgerModel) -> dict:
    """transaction_id -> positive amount that should be deducted."""
    accounts = ledger_service.ledger_account_ids(db, ledger.id)
    if not accounts:
        return {}
    excluded = budget_service.excluded_category_ids(db, ledger.id)
    q = db.query(TransactionModel.id, TransactionModel.amount).filter(
        TransactionModel.account_id.in_(accounts),
        TransactionModel.kind == "expense",
        TransactionModel.trip_id.isnot(None),
    )
    if excluded:
        q = q.filter(or_(TransactionModel.category_id.is_(None), TransactionModel.category_id.notin_(excluded)))
    return {tid: round(-amount, 2) for tid, amount in q.all()}


def reconcile_ledger(db: Session, ledger: LedgerModel) -> bool:
    """Bring the ledger's linked bucket in line with its trip spend. Does not
    commit. Returns True if anything changed."""
    target_id = ledger.trip_bucket_id
    bucket = db.query(BucketModel).filter(BucketModel.id == target_id).first() if target_id else None
    if target_id and bucket is None:  # linked bucket was deleted out from under the link
        ledger.trip_bucket_id = None
        target_id = None
    desired = _desired(db, ledger) if bucket is not None else {}
    rows = db.query(TripBucketDeductionModel).filter(TripBucketDeductionModel.ledger_id == ledger.id).all()

    changed = False
    kept: set = set()
    started: dict = {}  # bucket id -> (bucket, balance before this reconcile), so the history gets one net "trip" row

    def touch(b: BucketModel) -> None:
        started.setdefault(b.id, (b, b.balance or 0.0))

    for row in rows:
        want = desired.get(row.transaction_id) if row.bucket_id == target_id else None
        if want is None:
            old_bucket = bucket if row.bucket_id == target_id else (
                db.query(BucketModel).filter(BucketModel.id == row.bucket_id).first())
            if old_bucket is not None:  # a since-deleted bucket has nothing to refund into
                touch(old_bucket)
                old_bucket.balance = round((old_bucket.balance or 0.0) + row.amount, 2)
            db.delete(row)
            changed = True
        else:
            kept.add(row.transaction_id)
            if abs(want - row.amount) > 0.004:
                touch(bucket)
                bucket.balance = round((bucket.balance or 0.0) - (want - row.amount), 2)
                row.amount = want
                changed = True
    if changed:
        db.flush()  # deletions land before the inserts below (same transaction_id can move buckets)
    if bucket is not None:
        for tid, amount in desired.items():
            if tid in kept:
                continue
            touch(bucket)
            bucket.balance = round((bucket.balance or 0.0) - amount, 2)
            db.add(TripBucketDeductionModel(
                ledger_id=ledger.id, transaction_id=tid, bucket_id=bucket.id, amount=amount))
            changed = True
    for b, start in started.values():
        bucket_history_service.log_change(db, b, round((b.balance or 0.0) - start, 2), "trip", "Trip spend")
    if changed:
        db.flush()
    return changed


def reconcile_all(db: Session) -> None:
    """Reconcile every ledger that has (or had) a linked bucket, and commit
    if anything moved. Cheap when nothing is linked: two small queries."""
    ledger_ids = {r[0] for r in db.query(LedgerModel.id).filter(LedgerModel.trip_bucket_id.isnot(None)).all()}
    ledger_ids |= {r[0] for r in db.query(TripBucketDeductionModel.ledger_id).distinct().all()}
    retirement_service.sync_all(db)  # every reader of bucket balances comes through here first
    if not ledger_ids:
        return
    changed = False
    for ledger in db.query(LedgerModel).filter(LedgerModel.id.in_(ledger_ids)).all():
        changed = reconcile_ledger(db, ledger) or changed
    if changed:
        db.commit()


def _member_buckets(db: Session, ledger_id: int) -> list:
    return (
        db.query(BucketModel, UserModel.username)
        .join(UserModel, UserModel.id == BucketModel.user_id)
        .filter(BucketModel.ledger_id == ledger_id)
        .order_by(BucketModel.name.asc())
        .all()
    )


def _bucket_dict(bucket: BucketModel, owner: Optional[str] = None) -> dict:
    return {"id": bucket.id, "name": bucket.name, "balance": round(bucket.balance or 0.0, 2), "created_by": owner}


def deducted_total(db: Session, ledger_id: int) -> float:
    return round(sum(r.amount for r in db.query(TripBucketDeductionModel).filter(
        TripBucketDeductionModel.ledger_id == ledger_id)), 2)


def link_view(db: Session, scope: Scope) -> dict:
    """The current link (with the bucket's live, post-deduction balance) and
    every bucket any ledger member could link."""
    ledger = ledger_service.get_ledger(db, scope.ledger_id)
    reconcile_all(db)
    db.refresh(ledger)
    linked = None
    if ledger.trip_bucket_id:
        b = db.query(BucketModel).filter(BucketModel.id == ledger.trip_bucket_id).first()
        if b:
            linked = {**_bucket_dict(b), "deducted_total": deducted_total(db, ledger.id)}
    return {
        "linked": linked,
        "linkable_buckets": [_bucket_dict(b, owner) for b, owner in _member_buckets(db, ledger.id)],
    }


def preview(db: Session, scope: Scope, bucket_id: Optional[int]) -> dict:
    """What linking `bucket_id` (or unlinking, when None) would do to balances
    — computed, nothing changed."""
    ledger = ledger_service.get_ledger(db, scope.ledger_id)
    reconcile_all(db)
    db.refresh(ledger)
    if bucket_id is None:
        refund = deducted_total(db, ledger.id)
        b = db.query(BucketModel).filter(BucketModel.id == ledger.trip_bucket_id).first() if ledger.trip_bucket_id else None
        return {"action": "unlink", "amount": refund,
                "balance_before": round(b.balance, 2) if b else None,
                "balance_after": round(b.balance + refund, 2) if b else None}
    bucket = _require_linkable(db, ledger, bucket_id)
    desired = _desired(db, ledger)
    total = round(sum(desired.values()), 2)
    already = deducted_total(db, ledger.id) if ledger.trip_bucket_id == bucket.id else 0.0
    delta = round(total - already, 2)
    return {"action": "link", "amount": delta, "trip_spend_total": total, "transactions": len(desired),
            "balance_before": round(bucket.balance or 0.0, 2), "balance_after": round((bucket.balance or 0.0) - delta, 2)}


def _require_linkable(db: Session, ledger: LedgerModel, bucket_id: int) -> BucketModel:
    bucket = db.query(BucketModel).filter(
        BucketModel.id == bucket_id,
        BucketModel.ledger_id == ledger.id,
    ).first()
    if bucket is None:
        raise HTTPException(status_code=404, detail="Bucket not found.")
    return bucket


def set_link(db: Session, scope: Scope, bucket_id: Optional[int]) -> dict:
    """Link `bucket_id` (deducting ALL existing trip spend from it right now)
    or unlink with None (refunding everything that was deducted). Switching
    buckets refunds the old one and deducts from the new."""
    ledger = ledger_service.get_ledger(db, scope.ledger_id)
    if bucket_id is not None:
        _require_linkable(db, ledger, bucket_id)
    ledger.trip_bucket_id = bucket_id
    reconcile_ledger(db, ledger)
    db.commit()
    return link_view(db, scope)


def snapshot_info(db: Session, ledger: LedgerModel) -> Optional[dict]:
    """The linked bucket for the snapshot's Trips row (None if no link).
    Callers reconcile first. `balance` is what's LEFT after trip spend."""
    if not ledger.trip_bucket_id:
        return None
    b = db.query(BucketModel).filter(BucketModel.id == ledger.trip_bucket_id).first()
    if b is None:
        return None
    return {"id": b.id, "name": b.name, "balance": round(b.balance or 0.0, 2),
            "deducted_total": deducted_total(db, ledger.id)}
