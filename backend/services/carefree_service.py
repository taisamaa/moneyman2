"""Carefree funds (v0.13.1; several per ledger from v0.13.3).

A ledger can have several funds (for example one each, or "Fun" and "Eating out"). A set amount is added on the 1st of every month from the month it starts, and every expense tagged to it
(`transactions.carefree_fund_id`) is taken out. The balance is never stored: it is the top-ups so far minus the tagged expenses, worked
out on every read, so editing, deleting, importing or re-tagging a transaction can never leave it wrong. It runs from creation until
the fund is deleted and may go below zero (the app then shows it in orange); nothing stops a member spending.

Changing the monthly amount takes effect from the 1st of next month (or the start month, if the fund has not started yet): a change
on June 14 leaves June at the old amount. Only the fund moves, never an account balance.

v0.16.0 adds two things. Money can be set aside for a fund from an income stream (`CarefreeAdditionModel`); it adds to the balance like a
top-up. And from each fund's `budget_from` month the budget treats the fund as an expense of its own: what is set aside each month
(top-up plus additions) is a "Carefree" line, and the spending tagged to the fund no longer counts in its category, because that money
was already counted when it was set aside. `month_charges` works that out; nothing is stored.
"""
import os
from datetime import date
from typing import List, Optional

from fastapi import HTTPException
from sqlalchemy import func
from sqlalchemy.orm import Session

from core.scope import Scope
from models.carefree import CarefreeAdditionModel, CarefreeFundModel, CarefreeRateModel
from models.category import CategoryModel
from models.income_source import IncomeSourceModel
from models.transaction import TransactionModel
from services import ledger_service
from core import clock

MAX_MONTHLY = 1_000_000.0
EARLIEST_INCOME_MONTH = date(2000, 1, 1)  # a sanity bound on how far back money can be taken from


def _first(d: date) -> date:
    return d.replace(day=1)


def _next_month(d: date) -> date:
    return date(d.year + (d.month == 12), d.month % 12 + 1, 1)


def _clean_amount(value: float) -> float:
    if value is None or value != value or value < 0 or value > MAX_MONTHLY:
        raise HTTPException(status_code=400, detail="The monthly amount must be between $0 and $1,000,000.")
    return round(float(value), 2)


def max_funds_per_user() -> int:
    """How many funds one member may make in a ledger: the CAREFREE_MAX_FUNDS_PER_USER setting (0 or unset means no limit)."""
    try:
        return max(int(os.environ.get("CAREFREE_MAX_FUNDS_PER_USER") or 0), 0)
    except ValueError:
        return 0


def list_funds(db: Session, scope: Scope) -> List[CarefreeFundModel]:
    """The ledger's funds, oldest first."""
    return db.query(CarefreeFundModel).filter(CarefreeFundModel.ledger_id == scope.ledger_id).order_by(CarefreeFundModel.id).all()


def get_fund(db: Session, scope: Scope, fund_id: Optional[int] = None) -> Optional[CarefreeFundModel]:
    """One of the ledger's funds by id (None when it is not in this ledger), or the oldest when no id is given (what older apps meant)."""
    q = db.query(CarefreeFundModel).filter(CarefreeFundModel.ledger_id == scope.ledger_id)
    if fund_id is not None:
        q = q.filter(CarefreeFundModel.id == fund_id)
    return q.order_by(CarefreeFundModel.id).first()


def _require(db: Session, scope: Scope, fund_id: Optional[int] = None) -> CarefreeFundModel:
    fund = get_fund(db, scope, fund_id)
    if fund is None:  # also for a fund of another ledger: a probe cannot tell the two apart
        raise HTTPException(status_code=404, detail="Carefree fund not found." if fund_id is not None else "There is no Carefree fund yet.")
    return fund


def _rate_in(rates: List[CarefreeRateModel], month: date) -> float:
    amount = 0.0
    for r in rates:  # ordered by effective_from
        if r.effective_from <= month:
            amount = r.amount
    return amount


def topped_up(fund: CarefreeFundModel, today: date) -> float:
    total, month, this = 0.0, fund.started_on, _first(today)
    while month <= this:
        total += _rate_in(fund.rates, month)
        month = _next_month(month)
    return round(total, 2)


def extra_added(fund: CarefreeFundModel) -> float:
    return round(sum(a.amount for a in fund.additions), 2)


def _tagged(db: Session, fund: CarefreeFundModel):
    return db.query(TransactionModel).filter(TransactionModel.carefree_fund_id == fund.id)


def spent(db: Session, fund: CarefreeFundModel) -> float:
    return round(sum(-t.amount for t in _tagged(db, fund).filter(TransactionModel.kind == "expense")), 2)


def detail(db: Session, fund: CarefreeFundModel, today: Optional[date] = None) -> dict:
    today = today or clock.today()
    this = _first(today)
    up, out, extra = topped_up(fund, today), spent(db, fund), extra_added(fund)
    balance = round(up + extra - out, 2)
    current = _rate_in(fund.rates, max(this, fund.started_on))
    nxt = max(_next_month(this), fund.started_on)
    next_amount = _rate_in(fund.rates, nxt)
    schedule = []
    for i, r in enumerate(fund.rates):
        end = fund.rates[i + 1].effective_from if i + 1 < len(fund.rates) else None
        schedule.append({
            "from": r.effective_from.isoformat(),
            "amount": r.amount,
            "pending": r.effective_from > this,
            "until": None if end is None else date.fromordinal(end.toordinal() - 1).isoformat(),
        })
    return {
        "id": fund.id,
        "name": fund.name,
        "started_on": fund.started_on.isoformat(),
        "monthly_amount": current,
        "next_amount": next_amount if next_amount != current else None,
        "next_topup_on": nxt.isoformat(),
        "topped_up": up,
        "extra_added": extra,
        "additions_count": len(fund.additions),
        "budget_from": (fund.budget_from or fund.started_on).isoformat(),
        "spent": out,
        "balance": balance,
        "negative": balance < -0.005,
        "tagged_count": _tagged(db, fund).count(),
        "schedule": schedule,
    }


def get_detail(db: Session, scope: Scope, fund_id: Optional[int] = None) -> Optional[dict]:
    fund = get_fund(db, scope, fund_id)
    return detail(db, fund) if fund else None


def list_details(db: Session, scope: Scope) -> List[dict]:
    return [detail(db, f) for f in list_funds(db, scope)]


def _name_taken(db: Session, scope: Scope, name: str, except_id: Optional[int] = None) -> bool:
    low = name.lower()
    return any(f.name.lower() == low and f.id != except_id for f in list_funds(db, scope))


def create(db: Session, scope: Scope, name: str, monthly_amount: float, start: str, today: Optional[date] = None, legacy_single: bool = False) -> dict:
    today = today or clock.today()
    if legacy_single and list_funds(db, scope):
        # older apps (0.13.1 and 0.13.2) only offer "create" when there is none; keep their old answer if one races
        raise HTTPException(status_code=409, detail="This ledger already has a Carefree fund.")
    limit = max_funds_per_user()
    if limit and sum(1 for f in list_funds(db, scope) if f.user_id == scope.user_id) >= limit:
        raise HTTPException(
            status_code=409,
            detail=f"You can have {limit} Carefree fund{'' if limit == 1 else 's'} here. Delete one to make another.",
        )
    if start not in ("this_month", "next_month"):
        raise HTTPException(status_code=400, detail="start must be 'this_month' or 'next_month'.")
    name = (name or "").strip() or "Carefree spending"
    if len(name) > 60:
        raise HTTPException(status_code=400, detail="The name is too long (60 characters at most).")
    if _name_taken(db, scope, name):
        raise HTTPException(status_code=409, detail=f"You already have a Carefree fund called \"{name}\". Give this one another name.")
    amount = _clean_amount(monthly_amount)
    started = _first(today) if start == "this_month" else _next_month(_first(today))
    fund = CarefreeFundModel(ledger_id=scope.ledger_id, user_id=scope.user_id, name=name, started_on=started, budget_from=started)
    fund.rates.append(CarefreeRateModel(effective_from=started, amount=amount))
    db.add(fund)
    db.commit()
    db.refresh(fund)
    return detail(db, fund, today)


def update(db: Session, scope: Scope, name: Optional[str], monthly_amount: Optional[float], today: Optional[date] = None, fund_id: Optional[int] = None) -> dict:
    today = today or clock.today()
    fund = _require(db, scope, fund_id)
    if name is not None:
        name = name.strip()
        if not name or len(name) > 60:
            raise HTTPException(status_code=400, detail="Give the fund a name of 1 to 60 characters.")
        if _name_taken(db, scope, name, except_id=fund.id):
            raise HTTPException(status_code=409, detail=f"You already have a Carefree fund called \"{name}\". Give this one another name.")
        fund.name = name
    if monthly_amount is not None:
        amount = _clean_amount(monthly_amount)
        effective = max(_next_month(_first(today)), fund.started_on)
        existing = next((r for r in fund.rates if r.effective_from == effective), None)
        if existing is not None:
            existing.amount = amount  # replaces a change already waiting for that month
        else:
            fund.rates.append(CarefreeRateModel(effective_from=effective, amount=amount))
        db.flush()
        db.refresh(fund)
        # a waiting change that equals what it follows says nothing: drop it
        rates = sorted(fund.rates, key=lambda r: r.effective_from)
        for prev, r in zip(rates, rates[1:]):
            if r.effective_from == effective and abs(r.amount - prev.amount) < 0.005:
                db.delete(r)
    db.commit()
    db.refresh(fund)
    return detail(db, fund, today)


def delete(db: Session, scope: Scope, fund_id: Optional[int] = None) -> None:
    fund = _require(db, scope, fund_id)
    db.query(TransactionModel).filter(TransactionModel.carefree_fund_id == fund.id).update({"carefree_fund_id": None})
    db.delete(fund)
    db.commit()


def list_tagged(db: Session, scope: Scope, limit: int = 100, fund_id: Optional[int] = None) -> List[TransactionModel]:
    fund = _require(db, scope, fund_id)
    return _tagged(db, fund).order_by(TransactionModel.date.desc(), TransactionModel.id.desc()).limit(limit).all()


def tag(db: Session, scope: Scope, txn: TransactionModel, on: bool, fund_id: Optional[int] = None) -> None:
    """Tag or untag one expense (the caller has already checked the transaction is in this ledger). Does not commit.
    `fund_id` picks the fund; without one the ledger's oldest is used (what an older app, which knew of one fund, means by "true")."""
    if not on:
        txn.carefree_fund_id = None
        return
    if not list_funds(db, scope):
        raise HTTPException(status_code=400, detail="Create a Carefree fund first (Goals tab).")
    fund = get_fund(db, scope, fund_id)
    if fund is None:
        raise HTTPException(status_code=404, detail="Carefree fund not found.")
    if txn.kind != "expense":
        raise HTTPException(status_code=400, detail="Only an expense can be taken out of a Carefree fund.")
    txn.carefree_fund_id = fund.id


# ---- money set aside from an income stream (v0.16.0) ------------------------------------------------------------------------------

def _month_end(month: date) -> date:
    return _next_month(month)


class Stream:
    """An income stream money can be set aside from: an income source (the income deposits in its account, narrowed to its income category
    when it has one) or an income category (all of its income deposits in the ledger, which also works for accounts that sync from a bank)."""

    def __init__(self, kind: str, id_: int, name: str, account_id: Optional[int], category_id: Optional[int], ledger_id: int):
        self.kind, self.id, self.name = kind, id_, name
        self.account_id, self.category_id, self.ledger_id = account_id, category_id, ledger_id

    def deposits(self, db: Session, month: date) -> float:
        accounts = [self.account_id] if self.account_id is not None else ledger_service.ledger_account_ids(db, self.ledger_id)
        if not accounts:
            return 0.0
        q = db.query(TransactionModel).filter(
            TransactionModel.account_id.in_(accounts), TransactionModel.kind == "income",
            TransactionModel.date >= month, TransactionModel.date < _month_end(month))
        if self.category_id is not None:
            q = q.filter(TransactionModel.category_id == self.category_id)
        return round(sum(t.amount for t in q.all()), 2)

    def _used_query(self, db: Session, month: date):
        # the month whose income an addition was taken from: `income_month`, or `month` for the rows made before that existed
        col = CarefreeAdditionModel.income_source_id if self.kind == "source" else CarefreeAdditionModel.income_category_id
        return db.query(CarefreeAdditionModel).filter(col == self.id, func.coalesce(CarefreeAdditionModel.income_month, CarefreeAdditionModel.month) == month)

    def used(self, db: Session, month: date, except_id: Optional[int] = None) -> float:
        return round(sum(a.amount for a in self._used_query(db, month).all() if a.id != except_id), 2)


def _source_stream(src: IncomeSourceModel) -> Stream:
    return Stream("source", src.id, src.name, src.account_id, src.income_category_id, src.ledger_id)


def _find_stream(db: Session, scope: Scope, source_id: Optional[int], category_id: Optional[int]) -> Stream:
    if (source_id is None) == (category_id is None):
        raise HTTPException(status_code=400, detail="Pick one income stream.")
    if source_id is not None:
        src = db.query(IncomeSourceModel).filter(IncomeSourceModel.id == source_id, IncomeSourceModel.ledger_id == scope.ledger_id).first()
        if src is None:  # also an income stream of another ledger
            raise HTTPException(status_code=404, detail="Income stream not found.")
        return _source_stream(src)
    cat = db.query(CategoryModel).filter(CategoryModel.id == category_id, CategoryModel.ledger_id == scope.ledger_id, CategoryModel.kind == "income").first()
    if cat is None:
        raise HTTPException(status_code=404, detail="Income stream not found.")
    return Stream("category", cat.id, cat.name, None, cat.id, scope.ledger_id)


def list_streams(db: Session, scope: Scope, month: Optional[date] = None) -> List[dict]:
    """Every income stream money can be set aside from, with what each has left in `month` (this month by default, any earlier month
    allowed): the ledger's income sources, then its income categories that are not already an income source's category. A stream with no
    deposits in that month is listed too (with nothing left), so the member sees all of them."""
    month = _first(month or clock.today())
    sources = db.query(IncomeSourceModel).filter(IncomeSourceModel.ledger_id == scope.ledger_id).order_by(IncomeSourceModel.name).all()
    streams = [_source_stream(src) for src in sources]
    claimed = {src.income_category_id for src in sources if src.income_category_id is not None}
    for cat in db.query(CategoryModel).filter(CategoryModel.ledger_id == scope.ledger_id, CategoryModel.kind == "income",
                                              CategoryModel.is_excluded_from_totals.is_(False)).order_by(CategoryModel.name).all():
        if cat.id not in claimed:
            streams.append(Stream("category", cat.id, cat.name, None, cat.id, scope.ledger_id))
    out = []
    for st in streams:
        got = st.deposits(db, month)
        used = st.used(db, month)
        out.append({"kind": st.kind, "id": st.id, "name": st.name, "month": month.isoformat(), "deposits": got, "set_aside": used,
                    "available": round(max(got - used, 0.0), 2)})
    return out


def _addition_dict(a: CarefreeAdditionModel) -> dict:
    return {"id": a.id, "fund_id": a.fund_id, "income_source_id": a.income_source_id, "income_category_id": a.income_category_id, "source_name": a.source_name,
            "month": a.month.isoformat(), "income_month": (a.income_month or a.month).isoformat(), "amount": a.amount, "percent": a.percent, "note": a.note,
            "created_at": a.created_at.isoformat() if a.created_at else None}


def list_additions(db: Session, scope: Scope, fund_id: int) -> List[dict]:
    fund = _require(db, scope, fund_id)
    return [_addition_dict(a) for a in sorted(fund.additions, key=lambda a: (a.month, a.id), reverse=True)]


def _amount_from(deposits: float, amount: Optional[float], percent: Optional[float]) -> tuple:
    if (amount is None) == (percent is None):
        raise HTTPException(status_code=400, detail="Give either a dollar amount or a percentage.")
    if percent is not None:
        if percent != percent or percent <= 0 or percent > 100:
            raise HTTPException(status_code=400, detail="The percentage must be more than 0 and at most 100.")
        return round(deposits * percent / 100.0, 2), float(percent)
    if amount != amount or amount <= 0 or amount > MAX_MONTHLY:
        raise HTTPException(status_code=400, detail="The amount must be more than $0 and at most $1,000,000.")
    return round(float(amount), 2), None


def _check_addition(db: Session, scope: Scope, fund: CarefreeFundModel, stream: Stream, month: date, amount, percent, except_id=None):
    """`month` is the month whose income the money is taken from: this month or any earlier one. (Which month's budget it is an expense in is
    a separate matter: the month it is added, see `add_money`.)"""
    month = _first(month)
    if month > _first(clock.today()):
        raise HTTPException(status_code=400, detail="You can only set aside money from this month's income or an earlier month's.")
    if month < EARLIEST_INCOME_MONTH:
        raise HTTPException(status_code=400, detail="That month is too far back.")
    deposits = stream.deposits(db, month)
    value, pct = _amount_from(deposits, amount, percent)
    left = round(deposits - stream.used(db, month, except_id), 2)
    if value > left + 0.005:
        raise HTTPException(
            status_code=400,
            detail=(f"{stream.name} has ${max(left, 0):,.2f} left in {month.strftime('%B')}." if deposits > 0
                    else f"{stream.name} has no deposits in {month.strftime('%B')} yet, so there is nothing to set aside."),
        )
    return month, value, pct


def add_money(db: Session, scope: Scope, fund_id: int, source_id: Optional[int], category_id: Optional[int], amount: Optional[float],
              percent: Optional[float], note: Optional[str] = None, month: Optional[date] = None) -> dict:
    fund = _require(db, scope, fund_id)
    stream = _find_stream(db, scope, source_id, category_id)
    income_month, value, pct = _check_addition(db, scope, fund, stream, month or clock.today(), amount, percent)
    note = (note or "").strip()[:80] or None
    # It is an expense in the budget of the month it is added (not of the income's month: earlier months' budgets are not changed), or of
    # the fund's first month when that has not started yet.
    budget_month = max(_first(clock.today()), fund.budget_from or fund.started_on)
    row = CarefreeAdditionModel(ledger_id=scope.ledger_id, fund_id=fund.id, user_id=scope.user_id, income_month=income_month,
                                income_source_id=stream.id if stream.kind == "source" else None,
                                income_category_id=stream.id if stream.kind == "category" else None,
                                source_name=stream.name, month=budget_month, amount=value, percent=pct, note=note)
    db.add(row)
    db.commit()
    db.refresh(row)
    return _addition_dict(row)


def update_addition(db: Session, scope: Scope, fund_id: int, addition_id: int, amount: Optional[float], percent: Optional[float],
                    note: Optional[str] = None) -> dict:
    fund = _require(db, scope, fund_id)
    row = next((a for a in fund.additions if a.id == addition_id), None)
    if row is None:
        raise HTTPException(status_code=404, detail="That addition was not found.")
    if amount is not None or percent is not None:
        if row.income_source_id is None and row.income_category_id is None:
            raise HTTPException(status_code=400, detail="Its income stream was deleted, so the amount cannot change. Delete it and add it again.")
        stream = _find_stream(db, scope, row.income_source_id, row.income_category_id)
        _m, value, pct = _check_addition(db, scope, fund, stream, row.income_month or row.month, amount, percent, except_id=row.id)
        row.amount, row.percent = value, pct
    if note is not None:
        row.note = note.strip()[:80] or None
    db.commit()
    db.refresh(row)
    return _addition_dict(row)


def delete_addition(db: Session, scope: Scope, fund_id: int, addition_id: int) -> None:
    fund = _require(db, scope, fund_id)
    row = next((a for a in fund.additions if a.id == addition_id), None)
    if row is None:
        raise HTTPException(status_code=404, detail="That addition was not found.")
    db.delete(row)
    db.commit()


# ---- the monthly budget (v0.16.0) -------------------------------------------------------------------------------------------------

def leaving_ids(db: Session, ledger_id: int) -> set:
    """Ids of the expenses that are paid from a fund and so do not count in their category budget: tagged to a fund and dated in or after
    that fund's `budget_from` month. Their cost was counted when the money was set aside (`month_charges`)."""
    rows = (
        db.query(TransactionModel.id, TransactionModel.date, CarefreeFundModel.budget_from, CarefreeFundModel.started_on)
        .join(CarefreeFundModel, CarefreeFundModel.id == TransactionModel.carefree_fund_id)
        .filter(CarefreeFundModel.ledger_id == ledger_id, TransactionModel.kind == "expense").all()
    )
    return {tid for tid, d, bf, st in rows if d >= (bf or st)}


def month_charges(db: Session, ledger_id: int, start: date, end: date) -> dict:
    """month (a 1st) -> {"charge": dollars, "funds": [per fund figures]} for the months in [start, end), the "Carefree" expense line.

    Each month a fund's charge is what was set aside for it (the monthly top-up plus anything added from an income stream), plus any
    overspend: spending that the money set aside since `budget_from` did not cover. The overspend is charged when it happens and falls
    away as later top-ups cover it, so what has been charged in all is the larger of what was set aside and what was spent. A fund's
    own balance, which also counts the months before `budget_from`, is not what this uses."""
    out: dict = {}
    last = _first(end)
    if _first(end) == end:
        last = date(end.year - (end.month == 1), (end.month - 2) % 12 + 1, 1)  # the month before `end`
    start = _first(start)
    for fund in db.query(CarefreeFundModel).filter(CarefreeFundModel.ledger_id == ledger_id).order_by(CarefreeFundModel.id).all():
        first = fund.budget_from or fund.started_on
        if first > last:
            continue
        added: dict = {}
        for a in fund.additions:
            added[a.month] = added.get(a.month, 0.0) + a.amount
        spent_by: dict = {}
        for t in _tagged(db, fund).filter(TransactionModel.kind == "expense", TransactionModel.date >= first):
            k = _first(t.date)
            spent_by[k] = spent_by.get(k, 0.0) + (-t.amount)
        balance, owed_before, month = 0.0, 0.0, first
        while month <= last:
            monthly, extra, out_ = _rate_in(fund.rates, month), added.get(month, 0.0), spent_by.get(month, 0.0)
            set_aside = monthly + extra
            balance += set_aside - out_
            owed = max(-balance, 0.0)
            charge = set_aside + (owed - owed_before)
            owed_before = owed
            if month >= start:
                row = out.setdefault(month, {"charge": 0.0, "funds": []})
                row["charge"] = round(row["charge"] + charge, 2)
                row["funds"].append({"fund_id": fund.id, "name": fund.name, "monthly": round(monthly, 2), "extra": round(extra, 2),
                                     "spent": round(out_, 2), "overspent": round(owed, 2), "charge": round(charge, 2)})
            month = _next_month(month)
    return out
