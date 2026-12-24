from datetime import date, timedelta
from typing import Optional

from fastapi import APIRouter, Depends, File, Form, HTTPException, Query, UploadFile, status
from fastapi.concurrency import run_in_threadpool
from sqlalchemy.orm import Session

from api.imports import read_capped
from core.scope import Scope
from core.auth_deps import get_scope
from core.database import get_db
from models.account import AccountModel
from models.user import UserModel
from schemas.investment import (
    ContributionCreate,
    LotCreate,
    LotDrivenToggle,
    LotUpdate,
    ManualPriceUpdate,
    TickerRename,
    TrackingToggle,
)
from core import prices
from services import ledger_service, settings_service
from services import investment_service, portfolio_performance_service, investment_import_service
from core import clock

router = APIRouter(prefix="/api/investments", tags=["investments"])


def _resolve_range_start(
    range_key: str, start: Optional[date], end: Optional[date]
) -> Optional[date]:
    """Turn a ``range`` query into the anchor date used for period gain.

    ytd    → Jan 1 of the current year
    1y     → 365 days ago
    all    → an epoch far in the past, so period gain == all-time gain
    custom → the supplied ``start`` date
    """
    today = clock.today()
    key = (range_key or "ytd").lower()
    if key == "1y":
        return today - timedelta(days=365)
    if key == "all":
        return date(1970, 1, 1)
    if key == "custom" and start is not None:
        return start
    return date(today.year, 1, 1)


@router.get("")
def list_investments(
    range: str = Query("ytd"),
    start: Optional[date] = None,
    end: Optional[date] = None,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return investment_service.list_investment_accounts(
        db, scope, range_start=_resolve_range_start(range, start, end)
    )


@router.post("/refresh-prices", status_code=status.HTTP_200_OK)
def refresh_prices(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return investment_service.refresh_prices(db, scope)


@router.get("/history")
def portfolio_history(
    start: Optional[date] = None,
    end: Optional[date] = None,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return investment_service.value_history(db, scope, account_id=None, start=start, end=end)


@router.get("/performance")
def portfolio_performance(
    start: Optional[date] = None,
    end: Optional[date] = None,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """The portfolio's return with the member's own deposits taken out (so it can be set beside an index), and which accounts it covers."""
    return portfolio_performance_service.performance(db, scope, start=start, end=end)


@router.get("/validate-ticker")
def validate_ticker(
    symbol: str,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Check whether a symbol resolves to a live price — catches typos like
    APPL vs AAPL at entry. `valid` is null when no price key is configured (we
    can't check), so the app treats that as 'unverified, allow'."""
    sym = (symbol or "").strip().upper()
    if not sym:
        return {"symbol": sym, "valid": False, "price": None, "configured": False}
    if not settings_service.price_api_configured(db, scope.user_id):
        return {"symbol": sym, "valid": None, "price": None, "configured": False}
    quotes = prices.probe_quotes(db, [sym], scope.user_id)
    price = quotes.get(sym)
    return {"symbol": sym, "valid": price is not None, "price": price, "configured": True}


@router.get("/by-year")
def portfolio_by_year(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Invested / value / gain grouped by purchase year, across every
    investment-tracked account (the portfolio view). See the per-account
    version at /{account_id}/by-year for a single account."""
    return investment_service.year_breakdown(db, None, scope)


# NOTE: the dynamic `/{account_id}` routes are declared *after* the static ones
# above (/refresh-prices, /history, /validate-ticker, /by-year) so Starlette
# doesn't match e.g. "history" as an account id.
@router.get("/insights")
def auto_insights(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Metrics for Auto (Plaid) mode: allocation, dividends, contributions.
    Registered before the /{account_id} route so "insights" isn't parsed as an id."""
    return investment_service.get_auto_insights(db, scope)


@router.get("/{account_id}")
def get_investment_detail(
    account_id: int,
    range: str = Query("ytd"),
    start: Optional[date] = None,
    end: Optional[date] = None,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return investment_service.get_account_detail(
        db, account_id, scope, range_start=_resolve_range_start(range, start, end)
    )


@router.get("/{account_id}/history")
def account_history(
    account_id: int,
    start: Optional[date] = None,
    end: Optional[date] = None,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return investment_service.value_history(
        db, scope, account_id=account_id, start=start, end=end
    )


@router.get("/{account_id}/by-year")
def account_by_year(
    account_id: int,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Invested / value / gain grouped by each lot's purchase year."""
    return investment_service.year_breakdown(db, account_id, scope)


@router.post("/{account_id}/tracking", status_code=status.HTTP_200_OK)
def set_tracking(
    account_id: int,
    body: TrackingToggle,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    account = ledger_service.require_account(db, account_id, scope)
    investment_service.reject_if_plaid_synced(account)
    account.is_investment = body.is_investment
    # Turning tracking off also drops the account back to a plain manual balance.
    if not body.is_investment:
        account.lot_driven = False
    db.commit()
    return {"account_id": account_id, "is_investment": body.is_investment}


@router.post("/{account_id}/lot-driven", status_code=status.HTTP_200_OK)
def set_lot_driven(
    account_id: int,
    body: LotDrivenToggle,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return investment_service.set_lot_driven(db, account_id, body.lot_driven, scope)


@router.post("/{account_id}/lots", status_code=status.HTTP_201_CREATED)
def add_lot(
    account_id: int,
    body: LotCreate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return investment_service.add_lot(
        db,
        account_id,
        ticker=body.ticker,
        shares=body.shares,
        price_per_share=body.price_per_share,
        acquired_on=body.acquired_on,
        scope=scope,
        name=body.name,
    )


@router.put("/lots/{lot_id}", status_code=status.HTTP_200_OK)
def update_lot(
    lot_id: int,
    body: LotUpdate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return investment_service.update_lot(
        db,
        lot_id,
        scope,
        shares=body.shares,
        price_per_share=body.price_per_share,
        acquired_on=body.acquired_on,
    )


@router.delete("/lots/{lot_id}", status_code=status.HTTP_200_OK)
def delete_lot(
    lot_id: int,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return investment_service.delete_lot(db, lot_id, scope)


@router.post("/holdings/{holding_id}/manual-price", status_code=status.HTTP_200_OK)
def set_manual_price(
    holding_id: int,
    body: ManualPriceUpdate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return investment_service.set_manual_price(db, holding_id, body.price, scope)


@router.post("/holdings/{holding_id}/ticker", status_code=status.HTTP_200_OK)
def rename_holding_ticker(
    holding_id: int,
    body: TickerRename,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return investment_service.rename_ticker(db, holding_id, body.ticker, scope)


@router.post("/{account_id}/contributions", status_code=status.HTTP_201_CREATED)
def add_contribution(
    account_id: int,
    body: ContributionCreate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return investment_service.add_contribution(
        db,
        account_id,
        amount=body.amount,
        on=body.on,
        splits=[s.model_dump() for s in body.splits],
        scope=scope,
    )


@router.post("/{account_id}/import", status_code=status.HTTP_200_OK)
async def import_positions(
    account_id: int,
    apply: bool = Form(False),
    file: UploadFile = File(...),
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Seed holdings/lots from a Fidelity Positions CSV or NetBenefits 401k PDF.

    ``apply=false`` previews the parsed positions without writing anything;
    ``apply=true`` creates the holdings and lots and recomputes the account value.
    """
    content = await read_capped(file)
    # Parsing (CSV/PDF) is synchronous and can be slow; offload to the
    # threadpool so it doesn't block the event loop for other requests.
    return await run_in_threadpool(
        investment_import_service.import_positions,
        db,
        account_id=account_id,
        filename=file.filename,
        content_bytes=content,
        apply=apply,
        scope=scope,
    )
