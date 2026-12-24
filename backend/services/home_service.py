"""Support for the Home planner (v0.11.0). The planner's maths runs in the app; the server provides what the app cannot know on its
own: figures from the ledger to prefill, and storage for saved scenarios."""
import json
import re
from datetime import date, datetime, time, timedelta
from typing import List, Optional

from fastapi import HTTPException
from sqlalchemy import or_
from sqlalchemy.orm import Session

from core.scope import Scope
from models.account import AccountModel
from models.bucket import BucketModel
from models.category import CategoryModel
from models.home_scenario import HomeScenarioModel
from models.transaction import TransactionModel
from services import ledger_service
from core import clock

MAX_SCENARIOS = 10
MAX_DATA_BYTES = 6000
# Lenders count income before tax. We only see what was deposited, so the prefill grosses it up and says it is an estimate.
TAKE_HOME_SHARE = 0.75
_HOME_BUCKET = re.compile(r"house|home|down\s*payment", re.IGNORECASE)


def prefill(db: Session, scope: Scope, today: Optional[date] = None) -> dict:
    today = today or clock.today()
    accessible = ledger_service.account_ids(db, scope)
    paycheck = db.query(CategoryModel).filter(
        CategoryModel.ledger_id == scope.ledger_id, CategoryModel.kind == "income", CategoryModel.name == "Paycheck").first()
    def income_since(category_id: Optional[int] = None) -> list:
        q = db.query(TransactionModel).filter(
            TransactionModel.account_id.in_(accessible), TransactionModel.kind == "income",
            TransactionModel.date > today - timedelta(days=90), TransactionModel.date <= today)
        if category_id is not None:
            q = q.filter(TransactionModel.category_id == category_id)
        return q.all()

    # Prefer deposits filed as Paycheck. A ledger with none (or whose Paycheck category is empty) falls back to all income.
    deposits = income_since(paycheck.id) if paycheck is not None else []
    from_paychecks = bool(deposits)
    if not deposits:
        deposits = income_since()
    take_home = round(sum(t.amount for t in deposits) / 3.0, 2) if deposits else None
    liabilities = db.query(AccountModel).filter(AccountModel.ledger_id == scope.ledger_id, AccountModel.is_liability.is_(True)).all()
    goals = db.query(BucketModel).filter(BucketModel.ledger_id == scope.ledger_id, BucketModel.status == "active").order_by(BucketModel.name).all()
    suggested = next((g for g in goals if _HOME_BUCKET.search(g.name or "")), None)
    return {
        "income_source": "Paycheck deposits" if from_paychecks else ("income deposits" if deposits else None),
        "monthly_take_home": take_home,
        "estimated_annual_gross": None if take_home is None else round(take_home * 12 / TAKE_HOME_SHARE, -2),
        "liabilities_total": round(sum(abs(a.balance or 0.0) for a in liabilities), 2),
        "goals": [{"id": g.id, "name": g.name, "balance": round(g.balance or 0.0, 2), "target_amount": g.target_amount} for g in goals],
        "suggested_goal_id": suggested.id if suggested else None,
    }


def _dict(row: HomeScenarioModel) -> dict:
    return {"id": row.id, "name": row.name, "data": json.loads(row.data), "created_at": row.created_at}


def list_scenarios(db: Session, scope: Scope) -> List[dict]:
    rows = db.query(HomeScenarioModel).filter(
        HomeScenarioModel.ledger_id == scope.ledger_id, HomeScenarioModel.user_id == scope.user_id).order_by(HomeScenarioModel.id).all()
    return [_dict(r) for r in rows]


def create_scenario(db: Session, scope: Scope, name: str, data: dict) -> dict:
    name = (name or "").strip()
    if not name:
        raise HTTPException(status_code=400, detail="Give the scenario a name.")
    blob = json.dumps(data)
    if len(blob) > MAX_DATA_BYTES:
        raise HTTPException(status_code=400, detail="That scenario is too large to save.")
    count = db.query(HomeScenarioModel).filter(
        HomeScenarioModel.ledger_id == scope.ledger_id, HomeScenarioModel.user_id == scope.user_id).count()
    if count >= MAX_SCENARIOS:
        raise HTTPException(status_code=400, detail=f"You can keep up to {MAX_SCENARIOS} scenarios. Remove one first.")
    row = HomeScenarioModel(ledger_id=scope.ledger_id, user_id=scope.user_id, name=name[:60], data=blob)
    db.add(row)
    db.commit()
    db.refresh(row)
    return _dict(row)


def delete_scenario(db: Session, scope: Scope, scenario_id: int) -> None:
    # Scenarios are private to the member who saved them: another member of the ledger gets the same 404 as for a missing one.
    row = db.query(HomeScenarioModel).filter(
        HomeScenarioModel.id == scenario_id, HomeScenarioModel.ledger_id == scope.ledger_id,
        HomeScenarioModel.user_id == scope.user_id).first()
    if not row:
        raise HTTPException(status_code=404, detail="Scenario not found.")
    db.delete(row)
    db.commit()
