"""Income sources (v0.11.0): a named income that arrives in one of the ledger's manual accounts. See models/income_source.py."""
from datetime import date
from typing import List, Optional

from fastapi import HTTPException
from sqlalchemy.orm import Session

from core.scope import Scope
from models.account import AccountModel
from models.bucket import BucketAllocationModel
from models.category import CategoryModel
from models.income_source import IncomeSourceModel
from schemas.income_source import IncomeSourceCreate, IncomeSourceUpdate
from services import ledger_service, routing_service
from core import clock


def _require_source(db: Session, source_id: int, scope: Scope) -> IncomeSourceModel:
    src = db.query(IncomeSourceModel).filter(
        IncomeSourceModel.id == source_id, IncomeSourceModel.ledger_id == scope.ledger_id).first()
    if not src:
        raise HTTPException(status_code=404, detail="Income source not found.")
    return src


def _require_income_category(db: Session, category_id: Optional[int], scope: Scope) -> None:
    if category_id is None:
        return
    cat = db.query(CategoryModel).filter(CategoryModel.id == category_id, CategoryModel.ledger_id == scope.ledger_id).first()
    if not cat or cat.kind != "income":
        raise HTTPException(status_code=400, detail="Pick one of your income categories.")


def _clash(db: Session, scope: Scope, name: str, exclude_id: Optional[int] = None) -> None:
    q = db.query(IncomeSourceModel).filter(IncomeSourceModel.ledger_id == scope.ledger_id, IncomeSourceModel.name == name)
    if exclude_id is not None:
        q = q.filter(IncomeSourceModel.id != exclude_id)
    if q.first():
        raise HTTPException(status_code=400, detail=f"An income source named '{name}' already exists.")


def paycheck_net(gross: Optional[float], tax: Optional[float], pretax: Optional[float]) -> Optional[float]:
    """What lands in the account per paycheck: gross - tax - pre-tax savings. None when there is no gross pay."""
    if not gross:
        return None
    return round(gross - (tax or 0.0) - (pretax or 0.0), 2)


def _check_paycheck(gross: Optional[float], tax: Optional[float], pretax: Optional[float]) -> None:
    if gross is None:
        if tax or pretax:
            raise HTTPException(status_code=400, detail="Enter the gross pay before the tax or pre-tax savings.")
        return
    net = paycheck_net(gross, tax, pretax)
    if net is not None and net <= 0:
        raise HTTPException(status_code=400, detail="Tax and pre-tax savings add up to more than the gross pay.")


def _check_one_breakdown_per_category(db: Session, scope: Scope, category_id: Optional[int], gross: Optional[float], exclude_id: Optional[int] = None) -> None:
    """The Money Map scales a paycheck breakdown by the deposits in its income category, and cannot tell two sources apart inside one
    category. So only one source per category may carry a breakdown: refuse a second one rather than quietly ignoring it."""
    if not gross or category_id is None:
        return
    q = db.query(IncomeSourceModel).filter(
        IncomeSourceModel.ledger_id == scope.ledger_id, IncomeSourceModel.income_category_id == category_id,
        IncomeSourceModel.gross_pay.isnot(None))
    if exclude_id is not None:
        q = q.filter(IncomeSourceModel.id != exclude_id)
    other = q.first()
    if other:
        raise HTTPException(
            status_code=400,
            detail=f"'{other.name}' already has paycheck details for this income category. Use a different income category, "
                   f"or clear the details on '{other.name}' first, so the Money Map can tell the two apart.")


def _to_dict(db: Session, src: IncomeSourceModel, today: date) -> dict:
    acct = db.query(AccountModel).filter(AccountModel.id == src.account_id).first()
    cat = db.query(CategoryModel).filter(CategoryModel.id == src.income_category_id).first() if src.income_category_id else None
    monthly, per_month = routing_service.source_base(db, src, today)
    rules = db.query(BucketAllocationModel).filter(BucketAllocationModel.income_source_id == src.id).count()
    return {
        "id": src.id, "name": src.name, "account_id": src.account_id, "account_name": acct.name if acct else "",
        "income_category_id": src.income_category_id, "income_category_name": cat.name if cat else None,
        "monthly_amount": src.monthly_amount, "typical_monthly": None if monthly is None else round(monthly, 2),
        "deposits_per_month": round(per_month, 2), "rule_count": rules,
        "gross_pay": src.gross_pay, "tax_withheld": src.tax_withheld, "pretax_savings": src.pretax_savings,
        "net_pay": paycheck_net(src.gross_pay, src.tax_withheld, src.pretax_savings),
    }


def list_sources(db: Session, scope: Scope, today: Optional[date] = None) -> List[dict]:
    today = today or clock.today()
    rows = db.query(IncomeSourceModel).filter(IncomeSourceModel.ledger_id == scope.ledger_id).order_by(IncomeSourceModel.name).all()
    return [_to_dict(db, s, today) for s in rows]


def create_source(db: Session, payload: IncomeSourceCreate, scope: Scope) -> dict:
    acct = ledger_service.require_account(db, payload.account_id, scope)
    if acct.is_liability:
        raise HTTPException(status_code=400, detail="Income cannot arrive in a card or loan account.")
    if acct.is_actively_synced:
        raise HTTPException(status_code=400, detail="This account is synced from your bank, so deposits cannot be routed through it by hand.")
    name = payload.name.strip()
    if not name:
        raise HTTPException(status_code=400, detail="Give the income source a name.")
    _clash(db, scope, name)
    _require_income_category(db, payload.income_category_id, scope)
    _check_paycheck(payload.gross_pay, payload.tax_withheld, payload.pretax_savings)
    _check_one_breakdown_per_category(db, scope, payload.income_category_id, payload.gross_pay)
    src = IncomeSourceModel(ledger_id=scope.ledger_id, user_id=scope.user_id, name=name, account_id=acct.id,
                            income_category_id=payload.income_category_id, monthly_amount=payload.monthly_amount,
                            gross_pay=payload.gross_pay, tax_withheld=payload.tax_withheld, pretax_savings=payload.pretax_savings)
    db.add(src)
    db.commit()
    db.refresh(src)
    return _to_dict(db, src, clock.today())


def update_source(db: Session, source_id: int, payload: IncomeSourceUpdate, scope: Scope) -> dict:
    src = _require_source(db, source_id, scope)
    data = payload.dict(exclude_unset=True)
    if "name" in data:
        name = (data["name"] or "").strip()
        if not name:
            raise HTTPException(status_code=400, detail="Give the income source a name.")
        _clash(db, scope, name, exclude_id=src.id)
        src.name = name
    if "income_category_id" in data:
        _require_income_category(db, data["income_category_id"], scope)
        _check_one_breakdown_per_category(db, scope, data["income_category_id"], src.gross_pay, exclude_id=src.id)
        src.income_category_id = data["income_category_id"]
    if "monthly_amount" in data:
        src.monthly_amount = data["monthly_amount"]
    if {"gross_pay", "tax_withheld", "pretax_savings"} & set(data):
        gross = data["gross_pay"] if "gross_pay" in data else src.gross_pay
        tax = data["tax_withheld"] if "tax_withheld" in data else src.tax_withheld
        pretax = data["pretax_savings"] if "pretax_savings" in data else src.pretax_savings
        _check_paycheck(gross, tax, pretax)
        category = data["income_category_id"] if "income_category_id" in data else src.income_category_id
        _check_one_breakdown_per_category(db, scope, category, gross, exclude_id=src.id)
        src.gross_pay, src.tax_withheld, src.pretax_savings = gross, tax, pretax
    db.commit()
    db.refresh(src)
    return _to_dict(db, src, clock.today())


def delete_source(db: Session, source_id: int, scope: Scope) -> None:
    src = _require_source(db, source_id, scope)
    used = db.query(BucketAllocationModel).filter(BucketAllocationModel.income_source_id == src.id).count()
    if used:
        raise HTTPException(
            status_code=400,
            detail=f"'{src.name}' is used by {used} rule{'s' if used != 1 else ''}. Remove those rules from the goals first.")
    db.delete(src)
    db.commit()
