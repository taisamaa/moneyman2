"""Retirement tracking (v0.14.0): for each retirement account, how much the member put in and how much it has grown.

    growth = end - start - put in - converted in + converted out

Growth includes dividends and fees (it is "what the account did on its own"); the percentage is simple, on the money in (start + put in).
A Roth conversion is not a contribution: money converted out of an IRA is added back and money converted into a Roth is taken off, so a
backdoor Roth does not look like a loss in one account and a deposit in the other. No employer-versus-member split (the member does not
want one): Plaid sends no such text for Fidelity anyway.

Periods: a calendar year (`y2026`, `y2025`, ...) or `l` (since the account was first linked). What Plaid cannot know the member types once
(`retirement_anchors`): the balance on Dec 31 of the year before, and, for a year Plaid did not see in full, the total put in that year.
Where the data starts is always shown ("Plaid data from <date>") and a year with missing data is flagged `partial`, never guessed.
"""
from datetime import date, datetime
from typing import Dict, List, Optional

from fastapi import HTTPException
from sqlalchemy import func
from sqlalchemy.orm import Session

from core import clock
from core.scope import Scope
from models.account import AccountModel
from models.balance_history import BalanceHistoryModel
from models.invest import RetirementAnchorModel
from models.investment_transaction import InvestmentTransactionModel
from services import invest_service, ledger_service

_CONVERSION = ("CONV", "ROLLOVER", "ROLL OVER")
_INFLOW_SUBTYPES = ("deposit", "contribution", "rollover", None, "")
_OUTFLOW_SUBTYPES = ("withdrawal", "distribution", "transfer", "rollover", None, "")


def _is_conversion(name: Optional[str]) -> bool:
    n = (name or "").upper()
    return any(k in n for k in _CONVERSION)


def _anchors(db: Session, ledger_id: int) -> Dict[tuple, RetirementAnchorModel]:
    return {(a.account_id, a.year): a for a in db.query(RetirementAnchorModel).filter(RetirementAnchorModel.ledger_id == ledger_id).all()}


def flows(rows: List[InvestmentTransactionModel]) -> dict:
    """put_in / conv_in / conv_out from investment transaction rows. The contribution is read from cash rows (money arriving as a
    contribution) when there are any, else from the fund purchases a contribution paid for, so one paycheck is never counted twice."""
    cash_put, buy_put, conv_in, conv_out = 0.0, 0.0, 0.0, 0.0
    for r in rows:
        amount, typ, sub = r.amount or 0.0, r.type or "", r.subtype or ""
        if _is_conversion(r.name):
            if typ == "cash" and amount < 0 and sub in _INFLOW_SUBTYPES:
                conv_in += -amount
            elif typ in ("cash", "transfer") and amount > 0 and sub in _OUTFLOW_SUBTYPES:
                conv_out += amount
            continue
        if sub == "contribution":
            if typ == "cash" and amount < 0:
                cash_put += -amount
            elif typ == "buy" and amount > 0:
                buy_put += amount
    return {"put_in": round(cash_put if cash_put > 0 else buy_put, 2), "conv_in": round(conv_in, 2), "conv_out": round(conv_out, 2)}


def _first_txn_date(db: Session, account_id: int) -> Optional[date]:
    return db.query(func.min(InvestmentTransactionModel.date)).filter(InvestmentTransactionModel.account_id == account_id).scalar()


def _first_history(db: Session, account_id: int) -> Optional[BalanceHistoryModel]:
    return db.query(BalanceHistoryModel).filter(BalanceHistoryModel.account_id == account_id).order_by(BalanceHistoryModel.recorded_at.asc()).first()


def _window_rows(db: Session, account_id: int, start: date, end: date) -> List[InvestmentTransactionModel]:
    return db.query(InvestmentTransactionModel).filter(
        InvestmentTransactionModel.account_id == account_id, InvestmentTransactionModel.date >= start, InvestmentTransactionModel.date <= end).all()


def _account_row(db: Session, a: AccountModel, period: str, today: date, anchors: dict) -> dict:
    data_from = _first_txn_date(db, a.id)
    base = {"account_id": a.id, "name": a.name, "type": a.type, "balance": round(a.balance or 0.0, 2),
            "data_from": data_from.isoformat() if data_from else None}
    needs: List[str] = []
    if period == "l":
        h = _first_history(db, a.id)
        if h is None:
            return {**base, "started": None, "put_in": None, "converted": None, "growth": None, "growth_pct": None, "partial": False, "needs": ["history"], "typed": {}}
        start, start_day, end, end_day = h.balance, h.recorded_at.date(), a.balance or 0.0, today
        typed_put = None
    else:
        year = int(period[1:])
        start_day = date(year, 1, 1)
        end_day = date(year, 12, 31) if year < today.year else today
        a_start, a_end = anchors.get((a.id, year)), anchors.get((a.id, year + 1))
        start = a_start.start_balance if a_start else None
        if year < today.year:
            end = a_end.start_balance if a_end else None
            if end is None:
                needs.append("end_balance")
        else:
            end = a.balance or 0.0
        typed_put = a_start.contributions if a_start else None
        if start is None:
            needs.append("start_balance")
    rows = _window_rows(db, a.id, start_day, end_day)
    f = flows(rows)
    put_in = typed_put if typed_put is not None else f["put_in"]
    partial = (data_from is None or data_from > start_day) and typed_put is None
    if partial and period != "l" and data_from is None:
        needs.append("contributions")
    typed = {}
    if period != "l":
        yr = int(period[1:])
        for k, yy in (("start_balance", yr), ("end_balance", yr + 1)):
            row = anchors.get((a.id, yy))
            if row and row.start_balance is not None:
                typed[k] = row.start_balance
        if typed_put is not None:
            typed["contributions"] = typed_put
    conv_in, conv_out = f["conv_in"], f["conv_out"]
    growth = pct = None
    if start is not None and end is not None:
        growth = round(end - start - put_in - conv_in + conv_out, 2)
        basis = start + put_in
        pct = round(growth / basis * 100, 2) if basis > 0 else None
    return {**base, "started": None if start is None else round(start, 2), "end": None if end is None else round(end, 2),
            "put_in": round(put_in, 2), "converted": round(conv_in - conv_out, 2), "converted_in": conv_in, "converted_out": conv_out,
            "growth": growth, "growth_pct": pct, "partial": partial, "needs": needs, "typed": typed,
            "since": start_day.isoformat()}


def overview(db: Session, scope: Scope, period: Optional[str] = None, today: Optional[date] = None) -> dict:
    today = today or clock.today()
    period = period or f"y{today.year}"
    if period != "l" and not (period.startswith("y") and period[1:].isdigit() and 2000 <= int(period[1:]) <= today.year):
        raise HTTPException(status_code=400, detail="period must be l (since linked) or y<year> such as y2026.")
    accounts = invest_service.retirement_accounts(db, scope)
    anchors = _anchors(db, scope.ledger_id)
    rows = [_account_row(db, a, period, today, anchors) for a in sorted(accounts, key=lambda a: a.name.lower())]
    done = [r for r in rows if r["growth"] is not None]
    put = round(sum(r["put_in"] or 0.0 for r in done), 2)
    start = round(sum(r["started"] or 0.0 for r in done), 2)
    growth = round(sum(r["growth"] for r in done), 2)
    return {
        "period": period, "years": sorted({today.year, today.year - 1}, reverse=True),
        "total_balance": round(sum(r["balance"] for r in rows), 2),
        "totals": {"started": start, "put_in": put, "converted": round(sum(r["converted"] or 0.0 for r in done), 2), "growth": growth,
                   "growth_pct": round(growth / (start + put) * 100, 2) if (start + put) > 0 else None},
        "incomplete": len(rows) - len(done), "accounts": rows,
    }


def set_anchor(db: Session, scope: Scope, account_id: int, year: int, fields: dict) -> dict:
    """Save what the member typed for one account and year. `fields` holds only the keys sent: a number sets it, null clears it."""
    a = db.query(AccountModel).filter(AccountModel.id == account_id, AccountModel.id.in_(ledger_service.account_ids(db, scope))).first()
    if a is None or a.id not in {x.id for x in invest_service.retirement_accounts(db, scope)}:
        raise HTTPException(status_code=404, detail="Retirement account not found.")
    today = clock.today()
    if not (2000 <= year <= today.year + 1):
        raise HTTPException(status_code=400, detail="That year is out of range.")
    for k, v in fields.items():
        if v is not None and v < 0:
            raise HTTPException(status_code=400, detail="Amounts cannot be negative.")
    row = db.query(RetirementAnchorModel).filter(RetirementAnchorModel.account_id == a.id, RetirementAnchorModel.year == year).first()
    if row is None:
        row = RetirementAnchorModel(ledger_id=scope.ledger_id, account_id=a.id, year=year)
        db.add(row)
    for k in ("start_balance", "contributions"):
        if k in fields:
            setattr(row, k, None if fields[k] is None else round(float(fields[k]), 2))
    if row.start_balance is None and row.contributions is None:
        db.delete(row)
        db.commit()
        return {"account_id": a.id, "year": year, "start_balance": None, "contributions": None}
    db.commit()
    return {"account_id": a.id, "year": year, "start_balance": row.start_balance, "contributions": row.contributions}
