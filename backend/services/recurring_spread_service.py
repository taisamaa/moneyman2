"""The "Recurring & spread" screen (v0.14.0): one number for what the member can count on each month.

It adds up what repeats every month (detected recurring charges, weekly/biweekly/monthly) and the monthly share of every spread charge,
and lists the spread plans (active, upcoming, finished), the yearly/quarterly charges found but not yet spread (a suggestion the
member accepts or dismisses) and what renews soon. Yearly and quarterly charges are not counted in the monthly number until they are
spread, because a lump that lands once a year is not a monthly cost.
"""
from datetime import date
from typing import List, Optional

from sqlalchemy import func
from sqlalchemy.orm import Session

from core import clock
from core.scope import Scope
from models.transaction import TransactionModel
from services import ledger_service, recurring_service, spread_service
from services.budget_service import add_months, month_key, month_start

_MONTHLY_KINDS = {"weekly", "biweekly", "monthly"}
_SUGGEST_MONTHS = {"yearly": 12, "quarterly": 3}


def _months_between(a: date, b: date) -> int:
    return (b.year - a.year) * 12 + b.month - a.month


def overview(db: Session, scope: Scope, today: Optional[date] = None) -> dict:
    today = today or clock.today()
    cur = month_start(today)
    spreads = spread_service.spread_map(db, scope.ledger_id)
    txns = {}
    if spreads:
        txns = {t.id: t for t in db.query(TransactionModel).filter(
            TransactionModel.id.in_(list(spreads)), TransactionModel.kind == "expense").all()}
    views: List[dict] = []
    for txn_id, s in spreads.items():
        t = txns.get(txn_id)
        if t is None:
            continue
        v = spread_service.view(db, t, s, today)
        v["merchant_normalized"] = t.merchant_normalized
        v["category_id"] = t.category_id
        views.append(v)
    this_month = round(sum(sh["share"] for v in views for sh in v["schedule"] if sh["state"] == "current"), 2)
    active = sorted((v for v in views if v["status"] in ("active", "upcoming")), key=lambda v: v["ends"])
    finished = sorted((v for v in views if v["status"] in ("finished", "refunded")), key=lambda v: v["ends"], reverse=True)[:20]  # a fully refunded one counts nowhere, so it is history
    spread_merchants = {v["merchant_normalized"] for v in views if v["merchant_normalized"]}

    recurring = recurring_service.detect_recurring(db, scope, "expense")
    monthly, found = [], []
    accounts = ledger_service.account_ids(db, scope)
    for r in recurring:
        if r["merchant_normalized"] in spread_merchants:
            continue
        if r["frequency"] in _MONTHLY_KINDS:
            monthly.append({**r, "monthly": round(r["annual_total"] / 12, 2)})
        elif r["frequency"] in _SUGGEST_MONTHS:
            last = (db.query(TransactionModel).filter(
                TransactionModel.account_id.in_(accounts), TransactionModel.kind == "expense",
                TransactionModel.merchant_normalized == r["merchant_normalized"])
                .order_by(TransactionModel.date.desc(), TransactionModel.id.desc()).first())
            if last is not None:
                found.append({**r, "transaction_id": last.id, "suggested_months": _SUGGEST_MONTHS[r["frequency"]],
                              "suggested_start_month": month_key(month_start(last.date))})
    recurring_total = round(sum(r["monthly"] for r in monthly), 2)

    # A spread plan "renews" only when the same merchant has charged more than once (insurance, a membership). A laptop, a TV or a flight
    # bought once is not coming back, and a charge refunded in full is not a plan at all.
    charges = dict(db.query(TransactionModel.merchant_normalized, func.count(TransactionModel.id)).filter(
        TransactionModel.account_id.in_(accounts), TransactionModel.kind == "expense", TransactionModel.merchant_normalized.isnot(None))
        .group_by(TransactionModel.merchant_normalized).all())
    next_up, seen = [], set()
    for v in sorted(views, key=lambda v: v["ends"], reverse=True):
        key = v["merchant_normalized"] or v["description"]
        if key in seen:
            continue
        seen.add(key)
        if v["status"] == "refunded" or charges.get(v["merchant_normalized"], 0) < 2:
            continue
        renew = add_months(spread_service.parse_month(v["start_month"]), v["months"])
        away = _months_between(cur, renew)
        if 0 < away <= 12:
            next_up.append({"description": v["description"], "renews": month_key(renew), "months_away": away, "last_amount": v["amount"]})
    for f in found:
        key = f["merchant_normalized"]
        away = _months_between(cur, month_start(date.fromisoformat(f["next_expected"])))
        if key not in seen and 0 < away <= 12:
            next_up.append({"description": f["merchant"], "renews": month_key(month_start(date.fromisoformat(f["next_expected"]))),
                            "months_away": away, "last_amount": f["average_amount"]})
    next_up.sort(key=lambda n: n["months_away"])

    total = round(recurring_total + this_month, 2)
    return {
        "month": month_key(cur), "total": total, "yearly": round(total * 12, 2),
        "recurring_total": recurring_total, "spread_total": this_month,
        "recurring": monthly, "spread": active, "finished": finished, "found": found, "next_up": next_up,
    }
