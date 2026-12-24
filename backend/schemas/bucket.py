from typing import Optional, List
from datetime import date
from pydantic import BaseModel, Field, model_validator


class AllocationSchema(BaseModel):
    account_name: str
    percentage: Optional[int] = None
    fixed_amount: Optional[float] = None
    start_date: Optional[date] = None
    end_date: Optional[date] = None
    # v0.11.0: the income this rule applies to (None = every deposit into the account).
    income_source_id: Optional[int] = None
    # Filled in on responses only (ignored on input).
    income_source_name: Optional[str] = None

    @model_validator(mode='after')
    def check_meaningful_allocation(self) -> 'AllocationSchema':
        # An allocation must actually move money: a positive percentage OR a
        # positive fixed amount. A 0% (or $0) row is meaningless and is rejected.
        has_pct = self.percentage is not None and self.percentage > 0
        has_fixed = self.fixed_amount is not None and self.fixed_amount > 0
        if not has_pct and not has_fixed:
            raise ValueError(
                'Each linked account must have a percentage or fixed amount greater than zero.'
            )
        if self.percentage is not None and self.percentage < 0:
            raise ValueError('Percentage cannot be negative.')
        if self.percentage is not None and self.percentage > 100:
            raise ValueError('Percentage cannot exceed 100.')
        if self.fixed_amount is not None and self.fixed_amount < 0:
            raise ValueError('Fixed amount cannot be negative.')
        return self


class SeedSchema(BaseModel):
    """A per-account dollar earmark contributing to a bucket's initial balance."""
    account_name: str
    amount: float = Field(..., gt=0)


GOAL_STATUSES = ("active", "completed", "archived")
BUCKET_KINDS = ("standard", "retirement")


class LinkSchema(BaseModel):
    """An account a retirement bucket totals. counted_amount empty = the account's whole balance."""
    account_name: str
    counted_amount: Optional[float] = Field(None, ge=0)
    # Filled in on responses only: the account's balance now and what the bucket counts of it.
    balance: Optional[float] = None
    counted: Optional[float] = None


class BucketCreate(BaseModel):
    name: str
    is_split_routing: bool
    global_weight: int = Field(..., ge=0, le=100)
    max_limit: Optional[float] = None
    # v0.11.0 goal fields, all optional.
    target_amount: Optional[float] = Field(None, gt=0)
    target_date: Optional[date] = None
    icon: Optional[str] = Field(None, max_length=32)
    color: Optional[str] = Field(None, max_length=32)
    # Per-account initial earmarks. The bucket's starting balance is their sum.
    seeds: List[SeedSchema] = Field(default_factory=list)
    # A standard bucket must be connected to at least one account (checked in the service); a retirement one links accounts instead.
    allocations: List[AllocationSchema] = Field(default_factory=list)
    kind: str = "standard"
    linked_accounts: List[LinkSchema] = Field(default_factory=list)

    @model_validator(mode='after')
    def check_kind(self) -> 'BucketCreate':
        if self.kind not in BUCKET_KINDS:
            raise ValueError("kind must be standard or retirement.")
        if self.kind == "standard" and not self.allocations:
            raise ValueError("A bucket must be connected to at least one account.")
        if self.kind == "retirement" and not self.linked_accounts:
            raise ValueError("A retirement bucket needs at least one linked account.")
        return self


class BucketUpdate(BaseModel):
    # Standard buckets must keep at least one (checked in the service, which knows the kind); a retirement bucket has none.
    allocations: List[AllocationSchema] = Field(default_factory=list)
    # Retirement buckets only: the accounts it totals. Sent = replaces the list.
    linked_accounts: Optional[List[LinkSchema]] = None
    balance: Optional[float] = None
    # Sent explicitly (incl. null to clear the cap). update_bucket uses
    # exclude_unset, so omitting it leaves the existing cap untouched.
    max_limit: Optional[float] = None
    # Optional rename. When provided, the new name must be unique across buckets.
    name: Optional[str] = None
    # v0.11.0 goal fields. Like max_limit they are only applied when sent (null clears them).
    target_amount: Optional[float] = Field(None, gt=0)
    target_date: Optional[date] = None
    icon: Optional[str] = Field(None, max_length=32)
    color: Optional[str] = Field(None, max_length=32)
    # active | completed | archived. Completing a goal stops deposits being routed into it.
    status: Optional[str] = None

    @model_validator(mode='after')
    def check_status(self) -> 'BucketUpdate':
        if self.status is not None and self.status not in GOAL_STATUSES:
            raise ValueError("status must be active, completed or archived.")
        return self


class BucketResponse(BaseModel):
    id: int
    name: str
    is_split_routing: bool
    global_weight: int
    balance: float
    max_limit: Optional[float] = None
    target_amount: Optional[float] = None
    target_date: Optional[date] = None
    icon: Optional[str] = None
    color: Optional[str] = None
    status: str = "active"
    kind: str = "standard"
    completed_at: Optional[date] = None
    started_on: Optional[date] = None
    linked_accounts: List[LinkSchema] = Field(default_factory=list)
    allocations: List[AllocationSchema]
    seeds: List[SeedSchema] = Field(default_factory=list)
    # Derived by services/goal_service.py: progress, pace status, monthly amount needed, projected finish, what the sources add up to.
    pace: Optional[dict] = None

    class Config:
        from_attributes = True

class PaymentRecord(BaseModel):
    amount: float
    source_account_name: Optional[str] = None
