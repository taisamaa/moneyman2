"""How much more can go into each tax-advantaged account this year (#10).

A card is one IRS limit and the accounts that share it. Only limits that apply to accounts the ledger actually has are
returned, and only once money has gone into one of them this year or last (or the member asked to see it), so nobody sees
a card for an account they do not have or no longer pay into.

Contributions are what Plaid marked as a contribution (retirement_growth_service.flows), replaced by the figure the member
typed when there is one. An account Plaid tells us nothing about has an unknown amount, never zero.

The limits are IRS figures: notices 2025-67 and 2026-66, Rev. Proc. 2025-19 and 2026-24. Add a year here when the IRS
announces it (usually November).
"""
import re
from datetime import date
from typing import List, Optional

from fastapi import HTTPException
from sqlalchemy.orm import Session

from core import clock
from core.scope import Scope
from models.account import AccountModel
from models.invest import ContributionEntryModel, ContributionFigureModel, ContributionProfileModel
from models.investment_transaction import InvestmentTransactionModel
from services import invest_service, ledger_service, retirement_growth_service

LIMITS = {
    2026: {"workplace": 24500, "workplace_50": 8000, "workplace_60": 11250, "ira": 7500, "ira_50": 1100,
           "hsa_self": 4400, "hsa_family": 8750, "hsa_55": 1000, "sep": 72000, "simple": 17000, "simple_50": 4000, "simple_60": 5250},
    2027: {"workplace": 25500, "workplace_50": 8500, "workplace_60": 11750, "ira": 7500, "ira_50": 1100,
           "hsa_self": 4500, "hsa_family": 9000, "hsa_55": 1000, "sep": 75000, "simple": 17500, "simple_50": 4000, "simple_60": 5250},
}
LABELS = {
    "workplace": "401(k), 403(b), TSP and 457(b)", "workplace_50": "Workplace extra, 50+", "workplace_60": "Workplace extra, 60-63",
    "ira": "IRA, traditional and Roth together", "ira_50": "IRA extra, 50+", "hsa_self": "HSA, just you", "hsa_family": "HSA, family",
    "hsa_55": "HSA extra, 55+", "sep": "SEP IRA, up to", "simple": "SIMPLE IRA", "simple_50": "SIMPLE extra, 50+",
    "simple_60": "SIMPLE extra, 60-63",
}
AGE_BANDS = ("under50", "50-54", "55-59", "60-63", "64plus")
# Order matters: a SEP or SIMPLE IRA is not the ordinary IRA.
_GROUPS = (
    ("sep", r"\bsep\b"), ("simple", r"\bsimple\b"), ("hsa", r"\bhsa\b"), ("457b", r"\b457b?\b"),
    ("workplace", r"\b(401k|403b|tsp|thrift)\b"), ("ira", r"\b(ira|roth)\b"),
)
_FIGURES = {"workplace": ("workplace", "workplace_50", "workplace_60"), "457b": ("workplace", "workplace_50", "workplace_60"),
            "ira": ("ira", "ira_50"), "hsa": ("hsa_self", "hsa_family", "hsa_55"), "sep": ("sep",), "simple": ("simple", "simple_50", "simple_60")}


def group_of(account_type: Optional[str]) -> Optional[str]:
    label = re.sub(r"[()]", "", (account_type or "").lower())
    return next((g for g, pattern in _GROUPS if re.search(pattern, label)), None)


def _figures(db: Session, ledger_id: int, year: int) -> tuple:
    figures = dict(LIMITS[year])
    edited = set()
    for row in db.query(ContributionFigureModel).filter_by(ledger_id=ledger_id, year=year):
        if row.key in figures:
            figures[row.key] = row.amount
            edited.add(row.key)
    return figures, edited


def _limit(group: str, f: dict, age_band: str, hsa_family: bool) -> float:
    over50 = age_band != "under50"
    catch = lambda name: f[f"{name}_60"] if age_band == "60-63" else (f[f"{name}_50"] if over50 else 0)
    if group in ("workplace", "457b"):
        return f["workplace"] + catch("workplace")
    if group == "simple":
        return f["simple"] + catch("simple")
    if group == "ira":
        return f["ira"] + (f["ira_50"] if over50 else 0)
    if group == "hsa":
        return f["hsa_family" if hsa_family else "hsa_self"] + (f["hsa_55"] if age_band in ("55-59", "60-63", "64plus") else 0)
    return f["sep"]


def _accounts(db: Session, scope: Scope) -> List[AccountModel]:
    """Every account in the ledger with a yearly limit: linked or typed, unless the member hid it."""
    tags = invest_service.load_tags(db, scope.ledger_id)
    ids = ledger_service.account_ids(db, scope)
    rows = db.query(AccountModel).filter(AccountModel.id.in_(ids)).order_by(AccountModel.name.asc()).all()
    return [a for a in rows
            if not a.is_liability and group_of(a.type) and invest_service.account_group(a, tags) != "hidden"]


def _from_bank(db: Session, account_id: int, year: int) -> Optional[float]:
    q = db.query(InvestmentTransactionModel).filter(InvestmentTransactionModel.account_id == account_id)
    if q.first() is None:
        return None
    rows = q.filter(InvestmentTransactionModel.date >= date(year, 1, 1), InvestmentTransactionModel.date <= date(year, 12, 31)).all()
    return retirement_growth_service.flows(rows)["put_in"]


def _profile(db: Session, scope: Scope) -> ContributionProfileModel:
    return db.get(ContributionProfileModel, (scope.ledger_id, scope.user_id)) or ContributionProfileModel(
        ledger_id=scope.ledger_id, user_id=scope.user_id, age_band="under50", hsa_family=False)


def overview(db: Session, scope: Scope, year: Optional[int] = None, today: Optional[date] = None) -> dict:
    today = today or clock.today()
    years = [y for y in (today.year, today.year + 1) if y in LIMITS]
    year = year or (years[0] if years else max(LIMITS))
    if year not in LIMITS:
        raise HTTPException(status_code=400, detail=f"The app has no limits for {year}.")
    profile = _profile(db, scope)
    figures, edited = _figures(db, scope.ledger_id, year)
    accounts = _accounts(db, scope)
    entries = db.query(ContributionEntryModel).filter(
        ContributionEntryModel.account_id.in_([a.id for a in accounts])).all() if accounts else []

    grouped: dict = {}
    for a in accounts:
        entry = next((e for e in entries if e.account_id == a.id and e.year == year), None)
        typed = entry.contributed if entry else None
        bank = _from_bank(db, a.id, year) if year <= today.year else 0.0 if _from_bank(db, a.id, today.year) is not None else None
        amount = typed if typed is not None else bank
        recent = _from_bank(db, a.id, year - 1) or 0.0
        recent += sum(e.contributed or 0.0 for e in entries if e.account_id == a.id and year - 1 <= e.year <= year)
        asked = any(e.show for e in entries if e.account_id == a.id and e.year <= year)
        grouped.setdefault(group_of(a.type), []).append({
            "account_id": a.id, "name": a.name, "type": a.type, "contributed": amount,
            "source": "typed" if typed is not None else ("bank" if amount is not None else "unknown"),
            "_active": bool((amount or 0) > 0 or recent > 0 or asked),
        })

    cards, idle = [], []
    for group, _ in _GROUPS:
        members = grouped.get(group)
        if not members:
            continue
        active = any(m.pop("_active") for m in list(members))
        if not active:
            idle.extend(members)
            continue
        limit = _limit(group, figures, profile.age_band, profile.hsa_family)
        known = [m["contributed"] for m in members if m["contributed"] is not None]
        total = round(sum(known), 2) if known else None
        cards.append({
            "group": group, "limit": limit, "contributed": total,
            "left": None if total is None else round(max(0.0, limit - total), 2),
            "incomplete": len(known) < len(members), "accounts": members,
        })
    for m in idle:
        m.pop("_active", None)

    shown = {k for c in cards for k in _FIGURES[c["group"]]}
    return {
        "year": year, "years": years, "age_band": profile.age_band, "hsa_family": profile.hsa_family,
        "cards": cards, "idle": idle,
        "figures": [{"key": k, "label": LABELS[k], "amount": figures[k], "edited": k in edited} for k in LIMITS[year] if k in shown],
    }


def set_profile(db: Session, scope: Scope, age_band: Optional[str], hsa_family: Optional[bool]) -> None:
    if age_band is not None and age_band not in AGE_BANDS:
        raise HTTPException(status_code=400, detail=f"age_band must be one of {', '.join(AGE_BANDS)}.")
    row = _profile(db, scope)
    if age_band is not None:
        row.age_band = age_band
    if hsa_family is not None:
        row.hsa_family = hsa_family
    db.merge(row)
    db.commit()


def set_entry(db: Session, scope: Scope, account_id: int, year: int, fields: dict) -> None:
    """`fields` holds only what was sent: `contributed` (null goes back to the bank's figure) and/or `show`."""
    if account_id not in {a.id for a in _accounts(db, scope)}:
        raise HTTPException(status_code=404, detail="Account not found.")
    if year not in LIMITS:
        raise HTTPException(status_code=400, detail=f"The app has no limits for {year}.")
    if (fields.get("contributed") or 0) < 0:
        raise HTTPException(status_code=400, detail="Amounts cannot be negative.")
    row = db.query(ContributionEntryModel).filter_by(account_id=account_id, year=year).first()
    if row is None:
        row = ContributionEntryModel(ledger_id=scope.ledger_id, account_id=account_id, year=year, show=False)
        db.add(row)
    if "contributed" in fields:
        row.contributed = fields["contributed"]
    if fields.get("show") is not None:
        row.show = fields["show"]
    db.commit()


def set_figure(db: Session, scope: Scope, year: int, key: str, amount: Optional[float]) -> None:
    if year not in LIMITS or key not in LIMITS[year]:
        raise HTTPException(status_code=400, detail="There is no such limit.")
    if amount is not None and amount <= 0:
        raise HTTPException(status_code=400, detail="A limit must be more than zero.")
    row = db.get(ContributionFigureModel, (scope.ledger_id, year, key))
    if amount is None:
        if row:
            db.delete(row)
    elif row:
        row.amount = amount
    else:
        db.add(ContributionFigureModel(ledger_id=scope.ledger_id, year=year, key=key, amount=amount))
    db.commit()
