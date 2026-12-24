from typing import Optional

from pydantic import BaseModel


class InvestTagSet(BaseModel):
    """Tag an account (leave `ticker` out) or one position in it. `group`: cash | invest | retirement | hidden, or null to remove the tag."""
    account_id: int
    ticker: Optional[str] = None
    group: Optional[str] = None
    kind: Optional[str] = None


class InvestRuleSet(BaseModel):
    """What happens when a money-market-like holding shows up: `ask` (wait for the member) or `cash` (place it in HYSA & cash)."""
    new_holdings: str


class AnchorSet(BaseModel):
    """What the member typed for a retirement account and year: the balance on Dec 31 of the year before, and/or the total put in that
    year. Send only what changed; null clears a value."""
    account_id: int
    year: int
    start_balance: Optional[float] = None
    contributions: Optional[float] = None


class BrokerageTransferConfirm(BaseModel):
    out_txn_id: int
    inv_txn_id: int


class BankTransferConfirm(BaseModel):
    out_txn_id: int
    in_txn_id: int


class TransferReject(BaseModel):
    out_txn_id: int
    in_txn_id: Optional[int] = None
    inv_txn_id: Optional[int] = None
