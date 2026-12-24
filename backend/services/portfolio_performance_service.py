"""A portfolio's return with the member's own deposits taken out, so it can honestly be set beside an index (v0.11.1).

Why this exists: a portfolio's *value* goes up whenever money is added to it, so drawing "value since January" next to the S&P 500 would
flatter the portfolio every time its owner makes a deposit. What an index measures is the return on money already invested. This computes
the same thing for the portfolio.

Method (Modified Dietz, chained between dates that have a value): between two consecutive dates with a value, the period return is
``(V1 - V0 - F) / (V0 + sum(F_i * w_i))`` where V is the value, F the net money moved in during the period (a deposit or purchase is
positive, a withdrawal negative) and w the share of the period that money was in (a deposit on the first day counts fully, one on the last
day not at all). The period returns are linked: ``(1 + r1)(1 + r2)... - 1``. Dividends and interest paid *inside* an account are returns,
not deposits, and are left in. Only dates that have a value end a period: a deposit with no value on its own date belongs to the period
that contains it, so it is never compared against a value that does not yet include it.

Only accounts whose deposits are known are included, because for the others a rise in value cannot be told apart from a deposit:

* a lot-driven account (hand-entered lots with purchase dates): each lot with a date is a deposit of its cost on that date;
* a Plaid account: the cash-in and cash-out lines of its investment transactions.

Accounts without that data (a 401(k) kept as a total, lots with no purchase date) are named in the answer as excluded. If nothing is
included the series is the plain change in value and says so (``adjusted`` false), so the screen can warn.
"""
from __future__ import annotations

from bisect import bisect_right
from collections import defaultdict
from datetime import date, datetime
from typing import Dict, List, Optional

from sqlalchemy.orm import Session

from core.scope import Scope
from models.balance_history import BalanceHistoryModel
from models.holding import HoldingModel
from models.investment_lot import InvestmentLotModel
from models.investment_transaction import InvestmentTransactionModel
from services import investment_service

# Plaid investment transactions that move money across the account's boundary (as opposed to buys, sells, dividends and fees, which
# stay inside it). Plaid's amount is positive when cash leaves the account's cash balance and negative when it arrives.
_FLOW_TYPES = {"cash", "transfer"}
_FLOW_SUBTYPES = {"contribution", "deposit", "withdrawal", "distribution", "rollover", "transfer", "transfer in", "transfer out", "account fee"}
_NOT_FLOWS = {"dividend", "interest", "fee", "account fee", "management fee", "legal fee", "tax", "tax withheld", "qualified dividend",
              "non-qualified dividend", "long-term capital gain", "short-term capital gain", "interest receivable"}


def _is_flow(tx: InvestmentTransactionModel) -> bool:
    kind = (tx.type or "").lower()
    sub = (tx.subtype or "").lower()
    if sub in _NOT_FLOWS:
        return False
    return kind in _FLOW_TYPES and (sub in _FLOW_SUBTYPES or kind == "transfer")


def _covered(db: Session, account) -> bool:
    """Do we know when this account's deposits happened?"""
    if account.plaid_item_id is not None:
        return db.query(InvestmentTransactionModel.id).filter(InvestmentTransactionModel.account_id == account.id).first() is not None
    if account.lot_driven:
        lots = (db.query(InvestmentLotModel.acquired_on).join(HoldingModel, InvestmentLotModel.holding_id == HoldingModel.id)
                .filter(HoldingModel.account_id == account.id).all())
        return bool(lots) and all(l[0] is not None for l in lots)
    return False


def _flows(db: Session, account) -> List[tuple]:
    out = []
    if account.plaid_item_id is not None:
        for tx in db.query(InvestmentTransactionModel).filter(InvestmentTransactionModel.account_id == account.id).all():
            if _is_flow(tx):
                out.append((tx.date, -float(tx.amount or 0.0)))
    elif account.lot_driven:
        rows = (db.query(InvestmentLotModel).join(HoldingModel, InvestmentLotModel.holding_id == HoldingModel.id)
                .filter(HoldingModel.account_id == account.id, InvestmentLotModel.acquired_on.isnot(None)).all())
        out.extend((l.acquired_on, float(l.shares) * float(l.price_per_share)) for l in rows)
    return out


def _snapshots(db: Session, account_id: int, end: Optional[date]) -> List[tuple]:
    q = db.query(BalanceHistoryModel).filter(BalanceHistoryModel.account_id == account_id)
    if end is not None:
        q = q.filter(BalanceHistoryModel.recorded_at <= datetime(end.year, end.month, end.day, 23, 59, 59))
    rows = q.order_by(BalanceHistoryModel.recorded_at.asc(), BalanceHistoryModel.id.asc()).all()
    return [(r.recorded_at.date(), float(r.balance)) for r in rows]


def adjusted_returns(values: Dict[date, float], flows: Dict[date, float], dates: List[date]) -> List[float]:
    """Cumulative return (as a fraction) at each of ``dates`` (sorted; the first is the starting point), by chained Modified Dietz.
    ``values`` is the portfolio value on each date; ``flows`` maps a date to the net deposits made on it. A flow counts in the period
    ``(previous date, this date]`` that contains it, weighted by the share of that period it was invested."""
    cumulative = [0.0]
    growth = 1.0
    for prev, cur in zip(dates, dates[1:]):
        v0, v1 = values[prev], values[cur]
        length = (cur - prev).days
        net = 0.0
        weighted = 0.0
        for when, amount in flows.items():
            if prev < when <= cur:
                net += amount
                weighted += amount * (((cur - when).days / length) if length else 0.5)
        denom = v0 + weighted
        period = (v1 - v0 - net) / denom if denom > 0 else 0.0
        growth *= 1.0 + period
        cumulative.append(growth - 1.0)
    return cumulative


def performance(db: Session, scope: Scope, start: Optional[date] = None, end: Optional[date] = None) -> dict:
    accounts = investment_service.scoped_investment_accounts(db, scope)
    included = [a for a in accounts if _covered(db, a)]
    excluded = [a for a in accounts if a not in included]
    adjusted = bool(included)
    use = included if adjusted else accounts
    result = {"adjusted": adjusted, "included": [a.name for a in included], "excluded": [a.name for a in excluded], "points": [], "flows": 0}
    if not use:
        return result

    snaps = {a.id: _snapshots(db, a.id, end) for a in use}
    flows_by_date: Dict[date, float] = defaultdict(float)
    n_flows = 0
    if adjusted:
        for a in use:
            for when, amount in _flows(db, a):
                if (end is None or when <= end):
                    flows_by_date[when] += amount
                    n_flows += 1

    def value_on(d: date) -> float:
        total = 0.0
        for a in use:
            rows = snaps[a.id]
            i = bisect_right([r[0] for r in rows], d)
            if i:
                total += rows[i - 1][1]
        return total

    # Periods end only on dates that have a value; deposits are placed in the period that contains them.
    all_dates = sorted({r[0] for rows in snaps.values() for r in rows})
    if not all_dates:
        return result
    # The series starts on `start` (the value carried to that day) or on the first date there is data, whichever is later, and runs on
    # through every date that has a value or a deposit.
    begin = all_dates[0] if not start or start < all_dates[0] else start
    dates = [begin] + [d for d in all_dates if d > begin and (end is None or d <= end)]
    # Begin where the portfolio has value: a return from nothing is not defined.
    while len(dates) > 1 and value_on(dates[0]) <= 0:
        dates.pop(0)
    values = {d: value_on(d) for d in dates}
    cum = adjusted_returns(values, flows_by_date, dates) if adjusted else [
        (values[d] / values[dates[0]] - 1.0) if values[dates[0]] > 0 else 0.0 for d in dates]
    result["points"] = [{"date": d.isoformat(), "value": round(values[d], 2), "return_pct": round(c * 100.0, 2)} for d, c in zip(dates, cum)]
    result["flows"] = n_flows
    return result
