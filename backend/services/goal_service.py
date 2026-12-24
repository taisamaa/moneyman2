"""Goal maths for a bucket (v0.11.0): progress, pace against the target date, the monthly amount still needed, and a projected
finish. Pure functions over a bucket's own fields and its history; nothing here writes.

Pace is a straight line from the balance the bucket started with (its "opening"/"seed" rows, else 0) on `started_on` to the
target amount on `target_date`. A bucket is "ahead" or "behind" when it is more than 5% of that distance off the line.
"""
from datetime import date, datetime, time, timedelta
from typing import Iterable, Optional

from models.bucket import BucketModel
from models.bucket_history import BucketHistoryModel
from services.bucket_history_service import STARTING_KINDS
from core import clock

TOLERANCE = 0.05
AVG_WINDOW_DAYS = 90
DAYS_PER_MONTH = 30.4

PACES = ("complete", "ahead", "on_track", "behind", "past_due", "no_date", "no_target")


def starting_balance(history: Iterable[BucketHistoryModel]) -> float:
    return round(sum(h.amount for h in history if h.kind in STARTING_KINDS), 2)


def average_monthly_saving(bucket: BucketModel, history: Iterable[BucketHistoryModel], today: date) -> float:
    """Net change from deposits, payments, manual edits and trip spend over the last 90 days, per month."""
    since = datetime.combine(today - timedelta(days=AVG_WINDOW_DAYS), time.min)
    net = sum(h.amount for h in history if h.kind not in STARTING_KINDS and h.created_at and h.created_at >= since)
    began = bucket.started_on or today
    # A bucket that has existed for the whole window is averaged over exactly 3 months; a younger one over the time it has had
    # (at least a month, so one early deposit is not read as a huge monthly rate).
    months = 3.0 if began <= today - timedelta(days=AVG_WINDOW_DAYS) else max(1.0, (today - began).days / DAYS_PER_MONTH)
    return round(net / months, 2)


def _months_between(a: date, b: date) -> float:
    return (b - a).days / DAYS_PER_MONTH


def pace_info(bucket: BucketModel, history: list, sources_monthly: Optional[float], sources_complete: bool,
              today: Optional[date] = None) -> dict:
    today = today or clock.today()
    balance = round(bucket.balance or 0.0, 2)
    target = bucket.target_amount
    out = {
        "pace": "no_target", "progress_pct": None, "remaining": None, "expected_amount": None, "needed_per_month": None,
        "months_left": None, "avg_monthly": average_monthly_saving(bucket, history, today), "projected_date": None,
        "sources_monthly": None if sources_monthly is None else round(sources_monthly, 2), "sources_complete": sources_complete,
    }
    if not target or target <= 0:
        return out

    remaining = max(0.0, target - balance)
    out["progress_pct"] = round(min(100.0, balance / target * 100.0), 1)
    out["remaining"] = round(remaining, 2)

    if bucket.status == "completed" or balance >= target:
        out["pace"] = "complete"
        return out
    avg = out["avg_monthly"]
    if avg > 0:
        out["projected_date"] = (today + timedelta(days=remaining / avg * DAYS_PER_MONTH)).isoformat()

    if not bucket.target_date:
        out["pace"] = "no_date"
        return out

    began = bucket.started_on or today
    start_bal = starting_balance(history)
    total_days = (bucket.target_date - began).days
    elapsed = min(max((today - began).days, 0), max(total_days, 0))
    span = max(target - start_bal, 0.0)
    expected = target if total_days <= 0 else start_bal + span * elapsed / total_days
    months_left = max(0.0, _months_between(today, bucket.target_date))
    out["expected_amount"] = round(expected, 2)
    out["months_left"] = round(months_left, 1)
    out["needed_per_month"] = round(remaining / months_left if months_left > 0 else remaining, 2)

    tol = TOLERANCE * span
    if today > bucket.target_date:
        out["pace"] = "past_due"
    elif balance >= expected + tol:
        out["pace"] = "ahead"
    elif balance >= expected - tol:
        out["pace"] = "on_track"
    else:
        out["pace"] = "behind"
    return out
