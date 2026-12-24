"""Shared expenses and the repayments that match them (v0.12.0).

An expense can be flagged shared (others will pay part of it back). A credit (a Venmo/Zelle payment received) can then repay part of
one or more shared expenses, and one expense can be repaid by several credits. A repayment moves its amount out of "credit, in the
month it arrived" and into "reduces this expense's own month and category", so spend per category is right whenever the money arrived,
and Net saved over a range holding both sides does not change (services/budget_snapshot_service._actuals applies it).

Nothing here matches automatically: `suggestions` only proposes, the member confirms every match.
"""
from itertools import combinations
from typing import List, Optional

from fastapi import HTTPException
from sqlalchemy import func
from sqlalchemy.orm import Session

from core.scope import Scope
from models.expense_repayment import ExpenseRepaymentModel
from models.transaction import TransactionModel
from services import ledger_service

_EPS = 0.005
_MAX_COMBO_POOL = 12
_MAX_COMBO_SIZE = 4


def _txn(db: Session, txn_id: int, scope: Scope, kind: str) -> TransactionModel:
    accounts = ledger_service.account_ids(db, scope)
    t = db.query(TransactionModel).filter(TransactionModel.id == txn_id, TransactionModel.account_id.in_(accounts)).first()
    if not t or t.kind != kind:
        raise HTTPException(status_code=404, detail="Expense not found." if kind == "expense" else "Credit not found.")
    return t


def repaid_for_expense(db: Session, expense_id: int, exclude_credit_id: Optional[int] = None) -> float:
    q = db.query(func.coalesce(func.sum(ExpenseRepaymentModel.amount), 0.0)).filter(ExpenseRepaymentModel.expense_id == expense_id)
    if exclude_credit_id is not None:
        q = q.filter(ExpenseRepaymentModel.credit_id != exclude_credit_id)
    return float(q.scalar() or 0.0)


def allocated_for_credit(db: Session, credit_id: int, exclude_expense_id: Optional[int] = None) -> float:
    q = db.query(func.coalesce(func.sum(ExpenseRepaymentModel.amount), 0.0)).filter(ExpenseRepaymentModel.credit_id == credit_id)
    if exclude_expense_id is not None:
        q = q.filter(ExpenseRepaymentModel.expense_id != exclude_expense_id)
    return float(q.scalar() or 0.0)


def repaid_map(db: Session, ledger_id: int) -> dict:
    """expense_id -> what has been repaid on it. Every place that totals spending subtracts this, so the numbers agree everywhere."""
    rows = db.query(ExpenseRepaymentModel.expense_id, func.sum(ExpenseRepaymentModel.amount)).filter(
        ExpenseRepaymentModel.ledger_id == ledger_id).group_by(ExpenseRepaymentModel.expense_id).all()
    return {eid: float(total or 0.0) for eid, total in rows}


def allocated_map(db: Session, ledger_id: int) -> dict:
    """credit_id -> how much of it has been matched to expenses (and so is no longer a plain credit)."""
    rows = db.query(ExpenseRepaymentModel.credit_id, func.sum(ExpenseRepaymentModel.amount)).filter(
        ExpenseRepaymentModel.ledger_id == ledger_id).group_by(ExpenseRepaymentModel.credit_id).all()
    return {cid: float(total or 0.0) for cid, total in rows}


def open_credits(db: Session, scope: Scope, limit: int = 50) -> List[dict]:
    """Recent credits that still have money left to match, newest first, with how much is left."""
    accounts = ledger_service.account_ids(db, scope)
    credits = (
        db.query(TransactionModel)
        .filter(TransactionModel.account_id.in_(accounts), TransactionModel.kind == "credit")
        .order_by(TransactionModel.date.desc(), TransactionModel.id.desc()).limit(200).all()
    )
    used = allocated_map(db, scope.ledger_id)
    out = []
    for c in credits:
        free = round(c.amount - used.get(c.id, 0.0), 2)
        if free > _EPS:
            out.append({"id": c.id, "date": c.date.isoformat(), "description": c.description, "amount": round(c.amount, 2), "unallocated": free})
        if len(out) >= limit:
            break
    return out


def share_status(expense: TransactionModel, repaid: float) -> str:
    """open | partly | settled | written_off | not_shared."""
    if not expense.is_shared:
        return "not_shared"
    if expense.share_written_off:
        return "written_off"
    if expense.others_share is not None and repaid >= expense.others_share - _EPS:
        return "settled"
    return "partly" if repaid > _EPS else "open"


def outstanding(expense: TransactionModel, repaid: float) -> float:
    """What others still owe on a shared expense: only when the member said how much they owe, and never once written off."""
    if not expense.is_shared or expense.share_written_off or expense.others_share is None:
        return 0.0
    return max(expense.others_share - repaid, 0.0)


def expense_view(db: Session, expense: TransactionModel) -> dict:
    rows = (
        db.query(ExpenseRepaymentModel, TransactionModel)
        .join(TransactionModel, TransactionModel.id == ExpenseRepaymentModel.credit_id)
        .filter(ExpenseRepaymentModel.expense_id == expense.id).order_by(TransactionModel.date.asc()).all()
    )
    repaid = sum(r.amount for r, _ in rows)
    total = abs(expense.amount)
    return {
        "expense_id": expense.id, "is_shared": bool(expense.is_shared), "others_share": expense.others_share,
        "share_written_off": bool(expense.share_written_off), "amount": total, "repaid": round(repaid, 2),
        "net_spend": round(total - repaid, 2), "outstanding": round(outstanding(expense, repaid), 2),
        "status": share_status(expense, repaid),
        "repayments": [{"id": r.id, "credit_id": c.id, "amount": round(r.amount, 2), "credit_date": c.date.isoformat(),
                        "credit_description": c.description, "credit_amount": round(c.amount, 2)} for r, c in rows],
    }


def credit_view(db: Session, credit: TransactionModel) -> dict:
    rows = (
        db.query(ExpenseRepaymentModel, TransactionModel)
        .join(TransactionModel, TransactionModel.id == ExpenseRepaymentModel.expense_id)
        .filter(ExpenseRepaymentModel.credit_id == credit.id).order_by(TransactionModel.date.asc()).all()
    )
    used = sum(r.amount for r, _ in rows)
    return {
        "credit_id": credit.id, "amount": round(credit.amount, 2), "allocated": round(used, 2),
        "unallocated": round(credit.amount - used, 2),
        "repayments": [{"id": r.id, "expense_id": e.id, "amount": round(r.amount, 2), "expense_date": e.date.isoformat(),
                        "expense_description": e.description, "expense_amount": round(abs(e.amount), 2)} for r, e in rows],
    }


def get_expense_view(db: Session, scope: Scope, expense_id: int) -> dict:
    return expense_view(db, _txn(db, expense_id, scope, "expense"))


def get_credit_view(db: Session, scope: Scope, credit_id: int) -> dict:
    return credit_view(db, _txn(db, credit_id, scope, "credit"))


def create_or_update(db: Session, scope: Scope, expense_id: int, credit_id: int, amount: Optional[float]) -> dict:
    """Match `amount` of a credit to a shared expense (flagging the expense shared if it is not yet). Re-matching the same pair sets
    the amount. Refuses to allocate more than the credit holds or to repay more than the expense cost. With no `amount`, as much as
    fits: the smaller of what the credit has left and what the expense still expects back (its `others_share`, else its cost)."""
    expense = _txn(db, expense_id, scope, "expense")
    credit = _txn(db, credit_id, scope, "credit")
    free_credit = credit.amount - allocated_for_credit(db, credit.id, exclude_expense_id=expense.id)
    if amount is None:
        want = expense.others_share if expense.others_share is not None else abs(expense.amount)
        amount = round(min(free_credit, want - repaid_for_expense(db, expense.id, exclude_credit_id=credit.id)), 2)
        if amount <= _EPS:
            raise HTTPException(status_code=400, detail="Nothing is left to match: the payment or the expense is already fully matched.")
    if amount <= 0:
        raise HTTPException(status_code=400, detail="The repaid amount must be more than zero.")
    if amount > free_credit + _EPS:
        raise HTTPException(status_code=400, detail=f"That credit only has ${max(free_credit, 0):,.2f} left to match.")
    free_expense = abs(expense.amount) - repaid_for_expense(db, expense.id, exclude_credit_id=credit.id)
    if amount > free_expense + _EPS:
        raise HTTPException(status_code=400, detail=f"That expense only has ${max(free_expense, 0):,.2f} left to be repaid.")
    row = db.query(ExpenseRepaymentModel).filter(
        ExpenseRepaymentModel.expense_id == expense.id, ExpenseRepaymentModel.credit_id == credit.id).first()
    if row:
        row.amount = round(amount, 2)
    else:
        db.add(ExpenseRepaymentModel(ledger_id=scope.ledger_id, expense_id=expense.id, credit_id=credit.id, amount=round(amount, 2)))
    expense.is_shared = True
    db.commit()
    return expense_view(db, expense)


def delete(db: Session, scope: Scope, repayment_id: int) -> dict:
    row = db.query(ExpenseRepaymentModel).filter(
        ExpenseRepaymentModel.id == repayment_id, ExpenseRepaymentModel.ledger_id == scope.ledger_id).first()
    if not row:
        raise HTTPException(status_code=404, detail="Repayment not found.")
    expense = db.query(TransactionModel).filter(TransactionModel.id == row.expense_id).first()
    db.delete(row)
    db.commit()
    return expense_view(db, expense)


def remove_for_transaction(db: Session, txn_id: int) -> None:
    """A credit that stops being a credit, or an expense that stops being an expense, no longer repays or gets repaid anything."""
    db.query(ExpenseRepaymentModel).filter(
        (ExpenseRepaymentModel.expense_id == txn_id) | (ExpenseRepaymentModel.credit_id == txn_id)).delete(synchronize_session=False)


def suggestions(db: Session, scope: Scope, credit_id: int) -> dict:
    """Open shared expenses this credit could repay. `exact`: one expense whose remaining amount equals what the credit has left.
    `combos`: sets of up to four whose remaining amounts add up to it (three months of phone bill). Proposals only."""
    credit = _txn(db, credit_id, scope, "credit")
    free = credit.amount - allocated_for_credit(db, credit.id)
    accounts = ledger_service.account_ids(db, scope)
    shared = (
        db.query(TransactionModel)
        .filter(TransactionModel.account_id.in_(accounts), TransactionModel.kind == "expense",
                TransactionModel.is_shared.is_(True), TransactionModel.share_written_off.is_(False))
        .order_by(TransactionModel.date.asc()).all()
    )
    open_rows = []
    for e in shared:
        repaid = repaid_for_expense(db, e.id)
        want = e.others_share if e.others_share is not None else abs(e.amount)
        remaining = round(want - repaid, 2)
        if remaining > _EPS:
            open_rows.append({"expense_id": e.id, "date": e.date.isoformat(), "description": e.description,
                              "amount": round(abs(e.amount), 2), "remaining": remaining})
    exact = [r for r in open_rows if abs(r["remaining"] - free) <= _EPS]
    combos: List[List[int]] = []
    pool = open_rows[-_MAX_COMBO_POOL:]
    if free > _EPS:
        for size in range(2, _MAX_COMBO_SIZE + 1):
            for combo in combinations(pool, size):
                if abs(sum(r["remaining"] for r in combo) - free) <= _EPS:
                    combos.append([r["expense_id"] for r in combo])
    return {"credit_id": credit.id, "unallocated": round(free, 2), "open_expenses": open_rows,
            "exact": [r["expense_id"] for r in exact], "combos": combos[:5]}
