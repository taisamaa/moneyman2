"""Non-monthly expenses (v0.14.0): an annual or six-month bill shown as an equal share in each month it covers.

A charge of `A` covering `N` months counts `A / N` in each of those months (the last month takes the odd cents). The transaction and the
account balance are never touched; budgets, the Money Map and the Expenses totals read the shares instead of the whole charge in the month
it was paid. A refund is matched to the charge with the same link shared-expense repayments use, and the spread shrinks to what was not
refunded, in every month including past ones (nothing is stored per month, so there is nothing to go stale).

Everything is derived on read from `expense_spreads` + the transaction + its repayments, like the Carefree fund.
"""
from datetime import date
from typing import Dict, List, Optional, Tuple

from fastapi import HTTPException
from sqlalchemy.orm import Session

from core import clock
from core.scope import Scope
from models.expense_spread import ExpenseSpreadModel
from models.transaction import TransactionModel
from services import ledger_service, repayment_service
from services.budget_service import add_months, month_key, month_start, parse_month

MIN_MONTHS = 2
MAX_MONTHS = 60
_EPS = 0.005


def split(net: float, months: int) -> List[float]:
    """`net` divided into `months` shares in whole cents; the last one takes the odd cents so they add up exactly."""
    base = round(net / months, 2)
    shares = [base] * (months - 1)
    shares.append(round(net - base * (months - 1), 2))
    return shares


def _expense(db: Session, scope: Scope, txn_id: int) -> TransactionModel:
    accounts = ledger_service.account_ids(db, scope)
    t = db.query(TransactionModel).filter(TransactionModel.id == txn_id, TransactionModel.account_id.in_(accounts)).first()
    if not t or t.kind != "expense":
        raise HTTPException(status_code=404, detail="Expense not found.")
    return t


def _row(db: Session, scope: Scope, txn_id: int) -> Optional[ExpenseSpreadModel]:
    return db.query(ExpenseSpreadModel).filter(
        ExpenseSpreadModel.transaction_id == txn_id, ExpenseSpreadModel.ledger_id == scope.ledger_id).first()


def net_cost(db: Session, expense: TransactionModel) -> float:
    """What the charge cost after refunds: the part the spread actually spreads."""
    return max(abs(expense.amount) - repayment_service.repaid_for_expense(db, expense.id), 0.0)


def spread_map(db: Session, ledger_id: int) -> Dict[int, ExpenseSpreadModel]:
    return {s.transaction_id: s for s in db.query(ExpenseSpreadModel).filter(ExpenseSpreadModel.ledger_id == ledger_id).all()}


def shares_in_window(db: Session, ledger_id: int, start: Optional[date], end: Optional[date], excluded: Optional[list] = None,
                     spreads: Optional[Dict[int, ExpenseSpreadModel]] = None) -> List[Tuple[TransactionModel, date, float]]:
    """(expense, month, share) for every spread month whose first day lies in [start, end) (None = unbounded). `excluded` are category
    ids that stay out of totals. Only expenses count; a spread whose transaction stopped being an expense is ignored."""
    spreads = spread_map(db, ledger_id) if spreads is None else spreads
    if not spreads:
        return []
    txns = db.query(TransactionModel).filter(TransactionModel.id.in_(list(spreads)), TransactionModel.kind == "expense").all()
    repaid = repayment_service.repaid_map(db, ledger_id)
    out = []
    for t in txns:
        if excluded and t.category_id is not None and t.category_id in excluded:
            continue
        s = spreads[t.id]
        net = max(abs(t.amount) - repaid.get(t.id, 0.0), 0.0)
        for i, share in enumerate(split(net, s.months)):
            m = add_months(s.start_month, i)
            if (start is None or m >= start) and (end is None or m < end):
                out.append((t, m, share))
    return out


def expense_total_in_range(t: TransactionModel, spread: Optional[ExpenseSpreadModel], repaid: float, start: Optional[date], end: Optional[date]) -> float:
    """What one expense counts in a date range [start, end] (inclusive, as the Expenses list filters): its whole net cost when it is
    not spread, else the shares of the months whose first day falls in the range (a calendar month range is exact)."""
    net = max(abs(t.amount) - repaid, 0.0)
    if spread is None:
        return net
    total = 0.0
    for i, share in enumerate(split(net, spread.months)):
        m = add_months(spread.start_month, i)
        if (start is None or m >= start) and (end is None or m <= end):
            total += share
    return total


def view(db: Session, expense: TransactionModel, spread: ExpenseSpreadModel, today: Optional[date] = None) -> dict:
    today = today or clock.today()
    net = net_cost(db, expense)
    shares = split(net, spread.months)
    cur = month_start(today)
    schedule, counted, idx = [], 0.0, None
    for i, share in enumerate(shares):
        m = add_months(spread.start_month, i)
        state = "past" if m < cur else ("current" if m == cur else "future")
        if state == "current":
            idx = i + 1
        if state != "future":
            counted += share
        schedule.append({"month": month_key(m), "share": share, "state": state})
    ended = add_months(spread.start_month, spread.months) <= cur
    started = spread.start_month <= cur
    return {
        "transaction_id": expense.id, "description": expense.description, "date": expense.date.isoformat(),
        "amount": round(abs(expense.amount), 2), "refunded": round(abs(expense.amount) - net, 2), "net": round(net, 2),
        "start_month": month_key(spread.start_month), "months": spread.months,
        "monthly": shares[0], "last_month": shares[-1],
        "ends": month_key(add_months(spread.start_month, spread.months - 1)),
        "month_number": idx if idx is not None else (spread.months if ended else 0),
        "months_left": 0 if ended else spread.months - (idx or 0),
        "counted_so_far": round(counted, 2), "still_to_come": round(net - counted, 2),
        "status": "refunded" if net <= 0 else ("finished" if ended else ("active" if started else "upcoming")),
        "schedule": schedule,
    }


def get_view(db: Session, scope: Scope, txn_id: int) -> dict:
    expense = _expense(db, scope, txn_id)
    spread = _row(db, scope, txn_id)
    if spread is None:
        raise HTTPException(status_code=404, detail="This charge is not spread.")
    return view(db, expense, spread)


def set_spread(db: Session, scope: Scope, txn_id: int, start_month: str, months: int) -> dict:
    """Spread an expense over `months` months from `start_month` ("YYYY-MM"), or change an existing spread. Refuses a charge
    that is not an expense and a length outside 2..60 months."""
    expense = _expense(db, scope, txn_id)
    if not (MIN_MONTHS <= months <= MAX_MONTHS):
        raise HTTPException(status_code=400, detail=f"A spread covers {MIN_MONTHS} to {MAX_MONTHS} months.")
    try:
        first = parse_month(start_month)
    except Exception:
        raise HTTPException(status_code=400, detail="The starting month must look like 2026-10.")
    row = _row(db, scope, txn_id)
    if row:
        row.start_month, row.months = first, months
    else:
        row = ExpenseSpreadModel(ledger_id=scope.ledger_id, transaction_id=txn_id, start_month=first, months=months)
        db.add(row)
    db.commit()
    return view(db, expense, row)


def remove(db: Session, scope: Scope, txn_id: int) -> dict:
    _expense(db, scope, txn_id)
    row = _row(db, scope, txn_id)
    if row is None:
        raise HTTPException(status_code=404, detail="This charge is not spread.")
    db.delete(row)
    db.commit()
    return {"transaction_id": txn_id, "spread": False}


def remove_for_transaction(db: Session, txn_id: int) -> None:
    """An expense that stops being an expense (re-kinded) is no longer spread."""
    db.query(ExpenseSpreadModel).filter(ExpenseSpreadModel.transaction_id == txn_id).delete(synchronize_session=False)


# ── refunds ──────────────────────────────────────────────────────────────────

def refund_suggestions(db: Session, scope: Scope, credit_id: int) -> dict:
    """Spread charges this credit could be a refund of: the credit must not be more than the charge still has left, and the charge
    comes first when its amount is equal or its wording matches. Proposals only; nothing is matched until the member confirms."""
    credit = repayment_service._txn(db, credit_id, scope, "credit")
    free = credit.amount - repayment_service.allocated_for_credit(db, credit.id)
    out = []
    for txn_id, s in spread_map(db, scope.ledger_id).items():
        e = db.query(TransactionModel).filter(TransactionModel.id == txn_id, TransactionModel.kind == "expense").first()
        if e is None:
            continue
        left = net_cost(db, e)
        if left <= _EPS or free <= _EPS or free > left + _EPS:
            continue
        same_merchant = bool(credit.merchant_normalized and credit.merchant_normalized == e.merchant_normalized)
        out.append({"expense_id": e.id, "description": e.description, "date": e.date.isoformat(), "amount": round(abs(e.amount), 2),
                    "left": round(left, 2), "months": s.months, "start_month": month_key(s.start_month),
                    "exact": abs(free - abs(e.amount)) <= _EPS, "same_merchant": same_merchant})
    out.sort(key=lambda r: (not r["exact"], not r["same_merchant"], r["date"]))
    return {"credit_id": credit.id, "unallocated": round(free, 2), "suggestions": out}


def match_refund(db: Session, scope: Scope, txn_id: int, credit_id: int, amount: Optional[float]) -> dict:
    """Match a credit as a refund of a spread charge. Uses the shared-expense repayment link (so every total already follows), but does
    not flag the charge as shared. With no amount, as much as the credit has left (up to what the charge still costs)."""
    expense = _expense(db, scope, txn_id)
    if _row(db, scope, txn_id) is None:
        raise HTTPException(status_code=404, detail="This charge is not spread.")
    was_shared = bool(expense.is_shared)
    credit = repayment_service._txn(db, credit_id, scope, "credit")
    if amount is None:
        amount = round(min(credit.amount - repayment_service.allocated_for_credit(db, credit.id, exclude_expense_id=expense.id),
                           net_cost(db, expense)), 2)
    repayment_service.create_or_update(db, scope, txn_id, credit_id, amount)
    expense = _expense(db, scope, txn_id)
    expense.is_shared = was_shared
    db.commit()
    return get_view(db, scope, txn_id)
