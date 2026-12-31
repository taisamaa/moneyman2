"""The Dashboard Overview (v0.11.0): each member's own widget layout, and the few aggregates the widgets need that no existing
endpoint gives (cash flow by month, runway, what needs attention). Everything else on the Overview is read from endpoints that
already exist (net worth, budgets, recurring, trips, investments, transactions, buckets).

Layouts are private to their owner: a member with no saved layout sees the MoneyMan default below, and saving, resetting or
reading touches only that member's row.
"""
import json
import re
from datetime import date, datetime, time, timedelta
from typing import Dict, List, Optional

from fastapi import HTTPException
from sqlalchemy import or_
from sqlalchemy.orm import Session

from core.scope import Scope
from models.account import AccountModel
from models.balance_history import BalanceHistoryModel
from models.bucket import BucketModel
from models.category import CategoryModel
from models.dashboard_layout import DashboardLayoutModel
from models.plaid_item import PlaidItemModel
from models.transaction import TransactionModel
from services import expense_service, plaid_health_service, ledger_service, repayment_service, spread_service
from core import clock

# Every widget the Overview can show, and the sizes each supports. "half" tiles sit two to a row.
WIDGETS: Dict[str, List[str]] = {
    "nw": ["full"], "runway": ["half", "full"], "savings": ["half", "full"], "goals": ["full"], "cashflow": ["full"],
    "budget": ["full"], "upcoming": ["full"], "spending": ["full"], "recent": ["full"], "invest": ["full"],
    "trips": ["half", "full"], "attention": ["full"],
}

# What a member starts from: (id, size, hidden).
_DEFAULT = [
    ("nw", "full", False), ("runway", "half", False), ("savings", "half", False), ("goals", "full", False),
    ("cashflow", "full", False), ("budget", "full", False), ("upcoming", "full", False), ("spending", "full", False),
    ("recent", "full", False), ("attention", "full", False), ("invest", "full", True), ("trips", "full", True),
]


def default_layout() -> List[dict]:
    return [{"id": i, "size": s, "hidden": h} for i, s, h in _DEFAULT]


def _normalize(stored: List[dict]) -> List[dict]:
    """Drop widgets that no longer exist, fix an unsupported size, and append any widget the member has never seen (hidden, so it
    shows up in their "add a widget" list without rearranging their dashboard)."""
    out, seen = [], set()
    for w in stored:
        wid = w.get("id")
        if wid not in WIDGETS or wid in seen:
            continue
        seen.add(wid)
        size = w.get("size") if w.get("size") in WIDGETS[wid] else WIDGETS[wid][-1]
        out.append({"id": wid, "size": size, "hidden": bool(w.get("hidden"))})
    for w in default_layout():
        if w["id"] not in seen:
            out.append({**w, "hidden": True})
    return out


def get_layout(db: Session, scope: Scope) -> dict:
    row = db.query(DashboardLayoutModel).filter(
        DashboardLayoutModel.ledger_id == scope.ledger_id, DashboardLayoutModel.user_id == scope.user_id).first()
    if row is None:
        return {"widgets": default_layout(), "is_default": True}
    try:
        stored = json.loads(row.layout)
    except ValueError:
        stored = []
    widgets = _normalize(stored if isinstance(stored, list) else [])
    return {"widgets": widgets, "is_default": widgets == default_layout()}


def save_layout(db: Session, scope: Scope, widgets: List[dict]) -> dict:
    ids = [w.get("id") for w in widgets]
    if len(set(ids)) != len(ids):
        raise HTTPException(status_code=400, detail="A widget can only appear once.")
    for w in widgets:
        if w.get("id") not in WIDGETS:
            raise HTTPException(status_code=400, detail=f"Unknown widget '{w.get('id')}'.")
        if w.get("size") not in WIDGETS[w["id"]]:
            raise HTTPException(status_code=400, detail=f"'{w['id']}' cannot be shown at size '{w.get('size')}'.")
    clean = [{"id": w["id"], "size": w["size"], "hidden": bool(w.get("hidden"))} for w in widgets]
    row = db.query(DashboardLayoutModel).filter(
        DashboardLayoutModel.ledger_id == scope.ledger_id, DashboardLayoutModel.user_id == scope.user_id).first()
    if row is None:
        row = DashboardLayoutModel(ledger_id=scope.ledger_id, user_id=scope.user_id, layout=json.dumps(clean))
        db.add(row)
    else:
        row.layout = json.dumps(clean)
    db.commit()
    return get_layout(db, scope)


def reset_layout(db: Session, scope: Scope) -> dict:
    db.query(DashboardLayoutModel).filter(
        DashboardLayoutModel.ledger_id == scope.ledger_id, DashboardLayoutModel.user_id == scope.user_id).delete()
    db.commit()
    return get_layout(db, scope)


# ---------------------------------------------------------------------------
# Overview aggregates
# ---------------------------------------------------------------------------

def _month_key(d: date) -> str:
    return f"{d.year:04d}-{d.month:02d}"


def _months_back(today: date, n: int) -> List[date]:
    """First day of each of the last `n` months, oldest first, ending with the current month."""
    out, y, m = [], today.year, today.month
    for _ in range(n):
        out.append(date(y, m, 1))
        m -= 1
        if m == 0:
            y, m = y - 1, 12
    return list(reversed(out))


def cash_flow(db: Session, scope: Scope, today: date, months: int = 6) -> dict:
    """Income and spending per calendar month (the current one is month-to-date), plus the last 30 days. Transactions in a category
    excluded from totals, and kinds that are not income or spending (credits, hidden card payments, ...), are left out — the same
    rule the Expenses summary uses."""
    accessible = ledger_service.account_ids(db, scope)
    excluded = [c.id for c in db.query(CategoryModel.id).filter(
        CategoryModel.ledger_id == scope.ledger_id, CategoryModel.is_excluded_from_totals.is_(True)).all()]
    starts = _months_back(today, months)
    window_start = min(starts[0], today - timedelta(days=90))
    q = db.query(TransactionModel).filter(
        TransactionModel.account_id.in_(accessible), TransactionModel.kind.in_(("income", "expense")),
        TransactionModel.date >= window_start, TransactionModel.date <= today)
    if excluded:
        q = q.filter(or_(TransactionModel.category_id.is_(None), TransactionModel.category_id.notin_(excluded)))
    repaid = repayment_service.repaid_map(db, scope.ledger_id)  # the repaid part of a shared expense is not spending
    # A spread expense counts by the months it covers, not by the day it was paid (the Expenses summary's rule), so it is taken
    # out of the dated rows and measured share by share, including one paid before this window.
    spreads = spread_service.spread_map(db, scope.ledger_id)
    rows = [t for t in q.all() if not (t.kind == "expense" and t.id in spreads)]
    spread_rows = []
    if spreads:
        sq = db.query(TransactionModel).filter(
            TransactionModel.id.in_(list(spreads)), TransactionModel.kind == "expense",
            TransactionModel.account_id.in_(accessible))
        if excluded:
            sq = sq.filter(or_(TransactionModel.category_id.is_(None), TransactionModel.category_id.notin_(excluded)))
        spread_rows = sq.all()

    def spread_spend(start: date, end: date) -> float:
        return sum(spread_service.expense_total_in_range(t, spreads[t.id], repaid.get(t.id, 0.0), start, end) for t in spread_rows)

    by_month = {_month_key(d): {"month": _month_key(d), "income": 0.0, "expense": 0.0} for d in starts}
    last30 = {"income": 0.0, "expense": 0.0}
    spend_90 = 0.0
    for t in rows:
        bucket = by_month.get(_month_key(t.date))
        amount = abs(t.amount) - (repaid.get(t.id, 0.0) if t.kind == "expense" else 0.0)
        if bucket is not None:
            bucket[t.kind] += amount
        if t.date > today - timedelta(days=30):
            last30[t.kind] += amount
        if t.kind == "expense" and t.date > today - timedelta(days=90):
            spend_90 += amount
    for d in starts:
        nxt = date(d.year + d.month // 12, d.month % 12 + 1, 1)
        by_month[_month_key(d)]["expense"] += spread_spend(d, min(today, nxt - timedelta(days=1)))
    last30["expense"] += spread_spend(today - timedelta(days=29), today)
    spend_90 += spread_spend(today - timedelta(days=89), today)
    net = last30["income"] - last30["expense"]
    return {
        "months": [{**m, "income": round(m["income"], 2), "expense": round(m["expense"], 2)} for m in by_month.values()],
        "last_30": {"income": round(last30["income"], 2), "expense": round(last30["expense"], 2), "net": round(net, 2),
                    "savings_rate": None if last30["income"] <= 0 else round(net / last30["income"] * 100.0, 1)},
        "avg_monthly_spend": round(spend_90 / 3.0, 2),
    }


_EMERGENCY = re.compile(r"emergency|rainy", re.IGNORECASE)


def runway(db: Session, scope: Scope, avg_monthly_spend: float) -> Optional[dict]:
    """How many months of spending the emergency fund covers. The fund is the bucket whose name says so; None when there is
    none or no spending to measure against."""
    fund = next((b for b in db.query(BucketModel).filter(BucketModel.ledger_id == scope.ledger_id, BucketModel.status == "active")
                 .order_by(BucketModel.name).all() if _EMERGENCY.search(b.name or "")), None)
    if fund is None or avg_monthly_spend <= 0:
        return None
    return {"bucket_id": fund.id, "bucket_name": fund.name, "balance": round(fund.balance or 0.0, 2),
            "months": round((fund.balance or 0.0) / avg_monthly_spend, 1)}


STALE_DAYS = 30


def attention(db: Session, scope: Scope, today: date) -> dict:
    summary = expense_service.get_summary(db, scope)
    stale = []
    accounts = db.query(AccountModel).filter(AccountModel.ledger_id == scope.ledger_id).all()
    for a in accounts:
        # Only balances the user keeps by hand can go stale: not synced accounts, cards or loans.
        if a.is_actively_synced or a.is_liability or (a.is_plaid_linked and a.plaid_account_id is None):
            continue
        last = db.query(BalanceHistoryModel.recorded_at).filter(BalanceHistoryModel.account_id == a.id).order_by(
            BalanceHistoryModel.recorded_at.desc()).first()
        if last is None or last[0] is None:
            continue
        days = (today - last[0].date()).days
        if days >= STALE_DAYS:
            stale.append({"account_id": a.id, "name": a.name, "days": days})
    stale.sort(key=lambda x: -x["days"])
    items = db.query(PlaidItemModel).filter(PlaidItemModel.ledger_id == scope.ledger_id).all()
    plaid = []
    for i in items:
        if i.status == "disconnected":
            continue                                    # the member removed it on purpose
        d = plaid_health_service.describe(i)
        # Worth the member's eyes: a bank that needs them, is about to expire, or has been failing for a day. A passing hiccup is not shown,
        # and a status older code left behind (neither active nor error) still is.
        if d["attention"] or i.status not in ("active", "error"):
            plaid.append({"item_id": i.id, "name": i.institution_name or "A linked bank", "error": i.last_error, "health": d["health"],
                          "title": d["health_title"], "what": d["health_what"], "action": d["action"]})
    return {"uncategorized_count": summary["uncategorized_count"], "stale_accounts": stale, "plaid_problems": plaid}


def spending_trend(db: Session, scope: Scope, today: date, top: int = 5) -> List[dict]:
    """Top spending categories over the last 30 days, each compared with the 30 days before."""
    cur = expense_service.get_summary(db, scope, start=today - timedelta(days=29), end=today)["expense_by_category"]
    prev = expense_service.get_summary(db, scope, start=today - timedelta(days=59), end=today - timedelta(days=30))["expense_by_category"]
    prev_by = {r["category_id"]: r["amount"] for r in prev}
    out = []
    for r in cur[:top]:
        before = prev_by.get(r["category_id"])
        out.append({**r, "previous": before, "delta_pct": None if not before else round((r["amount"] - before) / before * 100.0, 0)})
    return out


def overview(db: Session, scope: Scope, today: Optional[date] = None) -> dict:
    today = today or clock.today()
    flow = cash_flow(db, scope, today)
    return {
        "cash_flow": flow, "runway": runway(db, scope, flow["avg_monthly_spend"]),
        "spending": spending_trend(db, scope, today), "attention": attention(db, scope, today),
    }
