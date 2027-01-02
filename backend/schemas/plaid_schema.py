from datetime import datetime
from typing import Dict, List, Optional

from pydantic import BaseModel


class LinkTokenResponse(BaseModel):
    link_token: str


class PublicTokenExchange(BaseModel):
    public_token: str
    # Plaid Link's success metadata already includes these — accepting them
    # from the frontend avoids an extra /institutions/get_by_id call.
    institution_id: Optional[str] = None
    institution_name: Optional[str] = None
    # "expenses" (checking/cards) or "investments" (brokerage/401k/IRA) —
    # what the user chose to connect; see PlaidItemModel.purpose.
    purpose: str = "expenses"


class PlaidItemResponse(BaseModel):
    id: int
    institution_id: Optional[str] = None
    institution_name: Optional[str] = None
    status: str
    purpose: str = "expenses"
    last_sync_at: Optional[datetime] = None
    last_error: Optional[str] = None
    investments_status: Optional[str] = None
    investments_error: Optional[str] = None
    last_investments_sync_at: Optional[datetime] = None
    # Connection health (v0.11.1): the state, a plain-language cause, the steps to fix it, and which button applies. See
    # services/plaid_health_service.describe. All optional so an older server's response still parses in a newer app.
    health: str = "healthy"                 # healthy | delayed | needs_login | expiring | revoked | config | disconnected
    health_title: Optional[str] = None
    health_what: Optional[str] = None
    health_steps: List[str] = []
    action: str = "none"                    # none | retry | repair | relink | admin
    auto_retry: bool = False                # the server is retrying by itself
    attention: bool = False                 # worth the member's eyes (not just a passing hiccup)
    stale: bool = False                     # nothing has synced for a long while
    error_code: Optional[str] = None
    failure_count: int = 0
    next_retry_at: Optional[datetime] = None
    last_success_at: Optional[datetime] = None
    consent_expires_at: Optional[datetime] = None
    first_failed_at: Optional[datetime] = None

    class Config:
        from_attributes = True


class PlaidItemEvent(BaseModel):
    id: int
    created_at: Optional[datetime] = None
    kind: str
    code: Optional[str] = None
    message: Optional[str] = None
    # A plain-language title for the event's code ("Your bank is down for the moment"), from core/plaid_errors; null when there is none.
    title: Optional[str] = None

    class Config:
        from_attributes = True


class ExchangeResponse(BaseModel):
    item: PlaidItemResponse


class PlaidAccountOption(BaseModel):
    """One account Plaid reports under a linked Item, not yet persisted as a
    local Account — what the in-app picker screen shows."""
    plaid_account_id: str
    name: str
    mask: Optional[str] = None
    type: Optional[str] = None
    subtype: Optional[str] = None
    current_balance: Optional[float] = None
    # An existing account from a connection that is gone which this one looks like (same last digits and kind). The app pre-selects it.
    adopt_candidate: Optional[dict] = None
    # An account that a WORKING connection to the same bank already added (the bank was linked a second time). Adding it again would
    # count its money twice, so the app leaves it unticked.
    duplicate_of: Optional[dict] = None


class PlaidAccountSelection(BaseModel):
    plaid_account_ids: List[str]
    # Re-linking a bank whose old connection is gone: plaid_account_id -> the existing local account that new Plaid account takes over.
    # The account keeps its history; the first sync of the new link matches stored transactions instead of importing them twice.
    adopt: Dict[str, int] = {}


class SyncResult(BaseModel):
    added: int
    modified: int
    removed: int
    # Investment-purpose Items report holdings/transactions instead.
    holdings: int = 0
    investment_transactions: int = 0


class RecheckResult(SyncResult):
    """The answer to "ask the bank to re-check": what the immediate sync found, plus whether Plaid accepted the ask."""
    asked: bool                       # True when Plaid accepted the request to go to the bank now
    note: Optional[str] = None        # why it was not asked (Plaid's reason, in plain words); the sync still ran
    follow_up_seconds: int = 0        # when the server syncs again by itself to collect what Plaid fetched (0 = it won't)


class ExpenseMode(BaseModel):
    # "manual" (hand-entered/imported statements) | "plaid" (automated,
    # bank-synced). One authoritative mode per user — see
    # services/plaid_service.py's get_expense_mode/set_expense_mode.
    mode: str


class PlaidConnectionStatus(BaseModel):
    """Whether this user can actually reach Plaid right now — checked
    proactively (attempts create_link_token) rather than only surfacing an
    error after a failed Link attempt."""
    connected: bool
    error: Optional[str] = None
