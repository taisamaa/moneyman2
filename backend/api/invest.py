"""The Invest tab: Savings (HYSA & cash, Investments), Retirement, money flow, and transfers between the member's own accounts (v0.14.0).
See services/invest_service.py, retirement_growth_service.py and transfer_service.py. Every route is scoped to the caller's ledger."""
from typing import Optional

from fastapi import APIRouter, Depends, Query
from sqlalchemy.orm import Session

from core.auth_deps import get_scope
from core.database import get_db
from core.scope import Scope
from schemas.invest import (AnchorSet, BankTransferConfirm, BrokerageTransferConfirm, ContributionEntrySet, ContributionFigureSet,
                            ContributionProfileSet, InvestRuleSet, InvestTagSet, TransferReject)
from services import contribution_limits_service, invest_service, retirement_growth_service, transfer_service

router = APIRouter(prefix="/api/invest", tags=["invest"])


@router.get("/sections")
def sections(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return invest_service.sections(db, scope)


@router.get("/savings")
def savings(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return invest_service.savings(db, scope)


@router.put("/tags")
def put_tag(payload: InvestTagSet, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Tag an account (no ticker) or one position in it with a group; group null removes the tag."""
    return invest_service.set_tag(db, scope, payload.account_id, payload.ticker, payload.group, payload.kind)


@router.put("/rules")
def put_rule(payload: InvestRuleSet, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return invest_service.set_rule(db, scope, payload.new_holdings)


@router.get("/retirement")
def retirement(period: Optional[str] = Query(None), db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return retirement_growth_service.overview(db, scope, period)


@router.put("/retirement/anchors")
def put_anchor(payload: AnchorSet, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    fields = {k: getattr(payload, k) for k in ("start_balance", "contributions") if k in payload.model_fields_set}
    return retirement_growth_service.set_anchor(db, scope, payload.account_id, payload.year, fields)


@router.get("/limits")
def limits(year: Optional[int] = Query(None), db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return contribution_limits_service.overview(db, scope, year)


@router.put("/limits/profile")
def put_limit_profile(payload: ContributionProfileSet, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    contribution_limits_service.set_profile(db, scope, payload.age_band, payload.hsa_family)
    return {"ok": True}


@router.put("/limits/accounts")
def put_limit_account(payload: ContributionEntrySet, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    fields = {k: getattr(payload, k) for k in ("contributed", "show") if k in payload.model_fields_set}
    contribution_limits_service.set_entry(db, scope, payload.account_id, payload.year, fields)
    return {"ok": True}


@router.put("/limits/figures")
def put_limit_figure(payload: ContributionFigureSet, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    contribution_limits_service.set_figure(db, scope, payload.year, payload.key, payload.amount)
    return {"ok": True}


@router.get("/flow")
def flow(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return transfer_service.flow(db, scope)


@router.post("/flow/links")
def confirm_brokerage(payload: BrokerageTransferConfirm, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return transfer_service.confirm_to_brokerage(db, scope, payload.out_txn_id, payload.inv_txn_id)


@router.post("/transfers/links")
def confirm_banks(payload: BankTransferConfirm, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return transfer_service.confirm_between_banks(db, scope, payload.out_txn_id, payload.in_txn_id)


@router.get("/transfers/suggestions")
def transfer_suggestions(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return transfer_service.suggestions(db, scope)


@router.post("/transfers/reject")
def reject_pair(payload: TransferReject, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return transfer_service.reject(db, scope, payload.out_txn_id, payload.in_txn_id, payload.inv_txn_id)


@router.delete("/transfers/links/{link_id}")
def unlink(link_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return transfer_service.unlink(db, scope, link_id)
