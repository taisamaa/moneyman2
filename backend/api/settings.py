from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, status
from pydantic import BaseModel
from sqlalchemy.orm import Session

from core import config as core_config
from core import prices
from core.auth_deps import get_current_user, get_scope
from core.plaid_client import instance_state, ledger_has_plaid_configured
from core.scope import Scope
from core.database import get_db
from models.account import AccountModel
from models.holding import HoldingModel
from models.user import UserModel
from services import settings_service

router = APIRouter(prefix="/api/settings", tags=["settings"])


class PriceCredentials(BaseModel):
    provider: str = "twelvedata"
    api_key: str


class PlaidCredentialsStatus(BaseModel):
    configured: bool
    env: str
    # Whether an instance-wide fallback (PLAID_CLIENT_ID/PLAID_SECRET env
    # vars) exists — lets the frontend tell "you don't need your own
    # credentials, your admin already set one up" apart from "bank-linking
    # genuinely isn't available yet" when configured=False. See
    # core/plaid_client.py's user_has_plaid_configured.
    instance_fallback_available: bool = False
    # The server holds a passphrase-locked Plaid secret that the admin has not unlocked since the last restart.
    instance_locked: bool = False


@router.get("/prices")
def get_price_settings(db: Session = Depends(get_db), user: UserModel = Depends(get_current_user)):
    """Whether a market-price API key is configured, and which provider.

    Never returns the key itself — the app only needs to know if it must prompt.
    """
    provider, _ = settings_service.get_price_credentials(db, user.id)
    return {
        "configured": settings_service.price_api_configured(db, user.id),
        "provider": provider,
    }


@router.get("/prices/test")
def test_price_settings(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Live diagnostic: force-fetch a known ticker (AAPL) plus every ticker the
    user actually holds, and report which ones the provider could price. This is
    how the app answers 'is my key working, and why isn't a holding updating?'.
    """
    provider, _ = settings_service.get_price_credentials(db, scope.user_id)
    configured = settings_service.price_api_configured(db, scope.user_id)

    inv_ids = [
        a.id
        for a in db.query(AccountModel)
        .filter(AccountModel.is_investment.is_(True), AccountModel.ledger_id == scope.ledger_id)
        .all()
    ]
    tickers = sorted({
        h.ticker
        for h in db.query(HoldingModel).filter(HoldingModel.account_id.in_(inv_ids)).all()
        if h.ticker
    }) if inv_ids else []

    probe = (["AAPL"] + tickers) if configured else []
    quotes = prices.probe_quotes(db, probe, scope.user_id) if probe else {}

    return {
        "configured": configured,
        "provider": provider,
        "sample_ticker": "AAPL",
        "sample_price": quotes.get("AAPL"),
        "valid": ("AAPL" in quotes) if configured else False,
        "quoted": sum(1 for t in tickers if t in quotes),
        "total": len(tickers),
        "results": [{"ticker": t, "price": quotes.get(t)} for t in tickers],
    }


@router.put("/prices", status_code=status.HTTP_200_OK)
def set_price_settings(
    body: PriceCredentials,
    db: Session = Depends(get_db),
    user: UserModel = Depends(get_current_user),
):
    """Store the price API credentials (entered in-app) and validate them by
    fetching one live quote. Returns whether the key actually works so the app
    can show immediate feedback."""
    # The app is Finnhub-only now (its free tier actually covers the user's
    # tickers), so normalize whatever the client sends.
    settings_service.set_price_credentials(db, "finnhub", body.api_key.strip(), user.id)
    # Validate by hitting the provider directly (bypasses cache + backfill so a
    # bad key can't look valid off a previously-cached quote).
    quotes = prices.probe_quotes(db, ["AAPL"], user.id)
    valid = "AAPL" in quotes
    return {
        "configured": True,
        # Always "finnhub" here, not body.provider: we just forced the stored
        # provider to finnhub above regardless of what the client sent, so
        # echoing body.provider back would misreport what was actually saved.
        "provider": "finnhub",
        "valid": valid,
        "sample": quotes.get("AAPL"),
    }


@router.get("/plaid-credentials", response_model=PlaidCredentialsStatus)
def get_plaid_credentials(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Whether the ACTIVE ledger can link a bank right now — never returns any secret. Plaid keys are
    managed by the instance admin per ledger (see /api/admin/plaid-credentials); users no longer enter
    their own."""
    from models.ledger import LedgerModel
    from models.plaid_credential import PlaidCredentialModel

    ledger = db.query(LedgerModel).filter(LedgerModel.id == scope.ledger_id).first()
    cred = db.query(PlaidCredentialModel).filter(PlaidCredentialModel.id == ledger.plaid_credential_id).first() \
        if ledger and ledger.plaid_credential_id else None
    return PlaidCredentialsStatus(
        configured=ledger_has_plaid_configured(db, scope.ledger_id),
        env=cred.env if cred else core_config.PLAID_ENV,
        instance_fallback_available=instance_state() == "ready",
        instance_locked=instance_state() == "locked",
    )
