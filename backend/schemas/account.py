from datetime import date, datetime, timedelta
from typing import Dict, Optional

from pydantic import BaseModel, field_validator

# A backfilled entry is meant to record a *past* balance — reject anything
# meaningfully in the future (e.g. a typo'd year) as an obvious mistake.
# Generous 2-day tolerance rather than a strict "not after utcnow()" check:
# the frontend's date picker works in the device's *local* time (sent as a
# naive ISO string with no offset), so a user meaningfully ahead of UTC
# picking "today" can appear to be in the future once compared against the
# server's UTC clock — a strict cutoff would incorrectly reject that.
_FUTURE_TOLERANCE = timedelta(days=2)


def _reject_far_future(value: Optional[datetime]) -> Optional[datetime]:
    if value is not None and value > datetime.utcnow() + _FUTURE_TOLERANCE:
        raise ValueError('Balance history entries must be backdated, not in the future.')
    return value


class AccountCreate(BaseModel):
    name: str
    type: str
    balance: float = 0.0
    # Opt the account into investment tracking (holdings/lots/gains) at creation.
    is_investment: bool = False
    # Opt the account into liability tracking (credit cards): net worth
    # subtracts its balance, and its balance is derived from transactions
    # rather than held manually — see AccountModel.is_liability.
    is_liability: bool = False
    opening_balance: float = 0.0


class AccountUpdate(BaseModel):
    # Optional now: a liability account's balance is derived, not set
    # directly — see `opening_balance` below for how to adjust it instead.
    balance: Optional[float] = None
    # Optional rename. When provided, the new name must be unique across accounts.
    name: Optional[str] = None
    # Liability accounts only: adjust the pre-tracking balance; the account's
    # visible `balance` is recomputed from this plus its transactions.
    opening_balance: Optional[float] = None

class DepositRequest(BaseModel):
    amount: float
    # v0.11.0: which income this deposit is (see models/income_source.py). None = an unnamed deposit.
    income_source_id: Optional[int] = None

class BalanceHistoryEntryCreate(BaseModel):
    balance: float
    # When to backdate the entry to — e.g. filling in a HYSA/401k balance
    # from an earlier month. Does not touch the account's live balance.
    recorded_at: datetime

    _validate_recorded_at = field_validator('recorded_at')(_reject_far_future)


class BalanceHistoryEntryUpdate(BaseModel):
    balance: Optional[float] = None
    recorded_at: Optional[datetime] = None

    _validate_recorded_at = field_validator('recorded_at')(_reject_far_future)


class BalanceHistoryEntryResponse(BaseModel):
    id: int
    account_id: int
    balance: float
    recorded_at: datetime
    source: str

    class Config:
        from_attributes = True


class NetWorthHistoryPoint(BaseModel):
    date: str
    net_worth: float


class NetWorthHistoryResponse(BaseModel):
    points: list[NetWorthHistoryPoint]


class NetWorthBreakdownResponse(BaseModel):
    cash: float
    investments: float
    debt: float
    net_worth: float


class AccountResponse(BaseModel):
    id: int
    name: str
    type: str
    balance: float
    is_investment: Optional[bool] = False
    is_liability: Optional[bool] = False
    opening_balance: Optional[float] = 0.0
    # True for a Plaid-synced expense account — the frontend must exclude
    # these entirely from the Ledger/net-worth views, not just hide/subtract
    # like is_liability. See AccountModel.is_plaid_linked.
    is_plaid_linked: Optional[bool] = False
    # True for ANY Plaid-synced account, including investment accounts (which
    # deliberately are NOT is_plaid_linked — that flag means "expense-only,
    # excluded from net worth"). Synced accounts are read-only in the app.
    is_plaid_synced: bool = False
    # Whether this account counts toward the Ledger / net worth right now,
    # given the user's expense and investment manual/auto switches (see
    # services/account_scope_service.py). Only list_accounts computes it per
    # request; single-account responses default to True.
    ledger_visible: bool = True
    # v0.13.0: syncing is chosen per account. sync_enabled False = switched to By hand; is_actively_synced = linked AND syncing now.
    sync_enabled: bool = True
    sync_paused_at: Optional[date] = None
    is_actively_synced: bool = False
    # The bank a linked account comes from and when it last synced (null for hand-kept accounts). Filled by list_accounts.
    institution_name: Optional[str] = None
    last_synced_at: Optional[datetime] = None

    class Config:
        from_attributes = True


class SyncResumeRequest(BaseModel):
    """What to do with each of the member's typed lines that look like a bank line when an account is switched back to Synced:
    {typed transaction id: "merge" | "keep"}. A line with no decision is merged (the recommended default)."""
    decisions: Dict[int, str] = {}
