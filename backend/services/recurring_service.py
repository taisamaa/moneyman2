"""Detect recurring charges (subscriptions, bills, paychecks) from the
user's own transaction history — no new data entry, purely a read over what's
already there.

Grouped by (merchant_normalized, kind) — the same key `core.categorize`
already computes at write time — then a group is "recurring" when it has at
least two occurrences whose amounts are close to each other and whose
spacing lands on a recognizable interval (weekly/biweekly/monthly/quarterly/
yearly) with reasonably consistent gaps. Anything looser than that (one-off
purchases, an irregular pattern) is left alone rather than guessed at — same
"never guess past what the data supports" posture as categorization.

A group whose last occurrence is long overdue for its own interval is
treated as lapsed and left out, rather than shown forever as if it were
still active.
"""
import statistics
from datetime import date, timedelta
from typing import List, Optional

from fastapi import HTTPException
from sqlalchemy.orm import Session

from core.scope import Scope

from models.category import CategoryModel
from models.recurring_dismissal import RecurringDismissalModel
from models.transaction import TransactionModel
from services import ledger_service
from core import clock

_LOOKBACK_DAYS = 400
_MIN_OCCURRENCES = 2
# (label, min_days, max_days, occurrences_per_year) — checked in order;
# the first bracket the average interval falls in wins.
_FREQUENCIES = [
    ("weekly", 5, 9, 52.18),
    ("biweekly", 10, 18, 26.09),
    ("monthly", 24, 36, 12.0),
    ("quarterly", 80, 100, 4.0),
    ("yearly", 340, 390, 1.0),
]
# How much a group's amounts may vary and still count as "the same charge".
_AMOUNT_TOLERANCE_FRACTION = 0.15
_AMOUNT_TOLERANCE_FLOOR = 2.0
# How much the gaps between occurrences may vary (relative to their own
# average) and still count as "a regular interval".
_INTERVAL_TOLERANCE_FRACTION = 0.35
# A charge whose last occurrence is this many intervals overdue is treated
# as lapsed (cancelled, card changed, etc.) rather than still active.
_LAPSED_AFTER_INTERVALS = 2.5


def _classify_frequency(avg_interval_days: float) -> Optional[tuple]:
    for label, lo, hi, per_year in _FREQUENCIES:
        if lo <= avg_interval_days <= hi:
            return label, per_year
    return None


def _dismissed_keys(db: Session, scope: Scope) -> set:
    return {
        (d.merchant_normalized, d.kind)
        for d in db.query(RecurringDismissalModel).filter(RecurringDismissalModel.ledger_id == scope.ledger_id)
    }


def detect_recurring(db: Session, scope: Scope, kind: str = "expense") -> List[dict]:
    if kind not in ("expense", "income"):
        raise HTTPException(status_code=400, detail="kind must be 'expense' or 'income'.")

    accessible = ledger_service.account_ids(db, scope)
    since = clock.today() - timedelta(days=_LOOKBACK_DAYS)
    rows = (
        db.query(TransactionModel)
        .filter(
            TransactionModel.account_id.in_(accessible),
            TransactionModel.kind == kind,
            TransactionModel.merchant_normalized.isnot(None),
            TransactionModel.date >= since,
        )
        .all()
    )

    dismissed = _dismissed_keys(db, scope)
    groups: dict = {}
    for t in rows:
        key = t.merchant_normalized
        if (key, kind) in dismissed:
            continue
        groups.setdefault(key, []).append(t)

    category_names = {c.id: c for c in db.query(CategoryModel).filter(CategoryModel.ledger_id == scope.ledger_id)}
    today = clock.today()
    out: List[dict] = []

    for merchant, txns in groups.items():
        if len(txns) < _MIN_OCCURRENCES:
            continue
        txns = sorted(txns, key=lambda t: t.date)
        amounts = [abs(t.amount) for t in txns]
        mean_amount = statistics.mean(amounts)
        if mean_amount <= 0:
            continue
        if max(amounts) - min(amounts) > max(_AMOUNT_TOLERANCE_FLOOR, mean_amount * _AMOUNT_TOLERANCE_FRACTION):
            continue

        intervals = [(txns[i].date - txns[i - 1].date).days for i in range(1, len(txns))]
        avg_interval = statistics.mean(intervals)
        if len(intervals) > 1:
            spread = statistics.pstdev(intervals)
            if spread > avg_interval * _INTERVAL_TOLERANCE_FRACTION:
                continue

        classified = _classify_frequency(avg_interval)
        if classified is None:
            continue
        frequency, per_year = classified

        last = txns[-1]
        days_since_last = (today - last.date).days
        if days_since_last > avg_interval * _LAPSED_AFTER_INTERVALS:
            continue  # hasn't shown up in a long while — treat as stopped

        # Most common category among this merchant's own transactions.
        cat_counts: dict = {}
        for t in txns:
            cat_counts[t.category_id] = cat_counts.get(t.category_id, 0) + 1
        best_category_id = max(cat_counts.items(), key=lambda kv: (kv[1], kv[0] is not None))[0]
        category = category_names.get(best_category_id)

        out.append({
            "merchant": last.description or merchant,
            "merchant_normalized": merchant,
            "kind": kind,
            "category_id": best_category_id,
            "category_name": category.name if category else None,
            "category_color": category.color if category else None,
            "frequency": frequency,
            "average_amount": round(mean_amount, 2),
            "occurrences": len(txns),
            "first_seen": txns[0].date.isoformat(),
            "last_seen": last.date.isoformat(),
            "next_expected": (last.date + timedelta(days=round(avg_interval))).isoformat(),
            "annual_total": round(mean_amount * per_year, 2),
        })

    out.sort(key=lambda r: r["next_expected"])
    return out


def dismiss_recurring(db: Session, scope: Scope, merchant_normalized: str, kind: str) -> None:
    if kind not in ("expense", "income"):
        raise HTTPException(status_code=400, detail="kind must be 'expense' or 'income'.")
    existing = db.query(RecurringDismissalModel).filter(
        RecurringDismissalModel.ledger_id == scope.ledger_id,
        RecurringDismissalModel.merchant_normalized == merchant_normalized,
        RecurringDismissalModel.kind == kind,
    ).first()
    if existing:
        return
    db.add(RecurringDismissalModel(user_id=scope.user_id, ledger_id=scope.ledger_id, merchant_normalized=merchant_normalized, kind=kind))
    db.commit()


def undismiss_recurring(db: Session, scope: Scope, merchant_normalized: str, kind: str) -> None:
    db.query(RecurringDismissalModel).filter(
        RecurringDismissalModel.ledger_id == scope.ledger_id,
        RecurringDismissalModel.merchant_normalized == merchant_normalized,
        RecurringDismissalModel.kind == kind,
    ).delete()
    db.commit()
