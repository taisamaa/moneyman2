from datetime import date
from typing import List, Optional

from pydantic import BaseModel


class TransactionCreate(BaseModel):
    account_id: int
    date: date
    amount: float  # positive; sign is derived from `kind`
    description: str
    kind: str  # "expense" | "income"
    category_id: Optional[int] = None
    carefree: bool = False  # take it out of a Carefree fund (v0.13.1): the oldest one, unless carefree_fund_id says which
    carefree_fund_id: Optional[int] = None  # which fund (v0.13.3)


class TransactionUpdate(BaseModel):
    category_id: Optional[int] = None
    kind: Optional[str] = None
    description: Optional[str] = None
    trip_id: Optional[int] = None
    # Explicit detach flags — Optional[int] = None can't distinguish "leave
    # unchanged" from "unset" on its own, so clearing either back to none
    # needs its own signal.
    clear_trip: bool = False
    clear_category: bool = False
    # Carefree fund tag (v0.13.1): true takes the expense out of the fund, false puts it back.
    carefree: Optional[bool] = None
    carefree_fund_id: Optional[int] = None  # tag it to this fund (v0.13.3); `carefree: false` clears the tag
    # Shared expenses (v0.12.0). `others_share` is what other people owe for it; clear_others_share unsets it.
    is_shared: Optional[bool] = None
    others_share: Optional[float] = None
    clear_others_share: bool = False
    share_written_off: Optional[bool] = None


class CategoryCreate(BaseModel):
    name: str
    kind: str  # "expense" | "income"
    icon: Optional[str] = None
    color: Optional[str] = None


class BudgetCategoryCreate(BaseModel):
    name: str
    icon: Optional[str] = None
    color: Optional[str] = None
    monthly_limit: Optional[float] = None
    category_ids: List[int] = []
    # "fixed" | "variable" | omitted (unclassified).
    expense_type: Optional[str] = None
    # 'YYYY-MM' the limit and members take effect from (default: this month).
    effective_month: Optional[str] = None


class BudgetCategoryUpdate(BaseModel):
    name: Optional[str] = None
    icon: Optional[str] = None
    color: Optional[str] = None
    monthly_limit: Optional[float] = None
    category_ids: Optional[List[int]] = None
    # Explicit clear flag — monthly_limit: Optional[float] = None can't tell
    # "leave unchanged" from "unset" on its own (same asymmetry as
    # TransactionUpdate.clear_trip/clear_category above).
    clear_limit: bool = False
    expense_type: Optional[str] = None
    clear_expense_type: bool = False
    # monthly_limit / clear_limit / category_ids apply to `effective_month`
    # ('YYYY-MM', default this month) with `scope`: "this_month" (only that
    # month) or "onwards" (that month and every later one).
    effective_month: Optional[str] = None
    scope: str = "onwards"


class BudgetAmountEntry(BaseModel):
    month: str  # 'YYYY-MM'
    amount: Optional[float] = None  # None or 0 = not set
    scope: str = "this_month"


class BudgetAmountsUpdate(BaseModel):
    entries: List[BudgetAmountEntry]


class LedgerUpdate(BaseModel):
    budget_year_start_month: Optional[int] = None


class TripBucketLink(BaseModel):
    bucket_id: Optional[int] = None  # None = unlink


class RecurringDismissRequest(BaseModel):
    merchant_normalized: str
    kind: str = "expense"


class CategoryRuleCreate(BaseModel):
    pattern: str
    category_id: int


class CategoryRuleUpdate(BaseModel):
    pattern: Optional[str] = None
    category_id: Optional[int] = None


class DescriptionRuleCreate(BaseModel):
    match_text: str
    new_name: str
    category_id: Optional[int] = None
    apply_to_existing: bool = False   # also rename matching transactions that already exist
    replace_conflicts: bool = False   # delete overlapping rules that would name things differently


class DescriptionRuleUpdate(BaseModel):
    match_text: Optional[str] = None
    new_name: Optional[str] = None
    category_id: Optional[int] = None
    clear_category: bool = False
    apply_to_existing: bool = False
    replace_conflicts: bool = False


class PlaidCategoryChoice(BaseModel):
    """One Plaid category -> one of the user's categories (existing by id, or
    a new one by name)."""
    kind: str  # "expense" | "income"
    plaid_key: str
    category_id: Optional[int] = None
    new_category_name: Optional[str] = None


class PlaidCategoryApply(BaseModel):
    choices: List[PlaidCategoryChoice]


class IgnoreDescriptionRequest(BaseModel):
    description: str


class TransactionBulkDelete(BaseModel):
    ids: List[int]


class RepaymentCreate(BaseModel):
    """Match `amount` of a credit (money received) to a shared expense. Re-sending the same pair sets the amount. Leave `amount` out
    to match as much as fits."""
    expense_id: int
    credit_id: int
    amount: Optional[float] = None


class SpreadSet(BaseModel):
    """Spread an expense over `months` (2 to 60) months starting at `start_month` ("YYYY-MM")."""
    start_month: str
    months: int


class SpreadRefund(BaseModel):
    """Match a credit as a refund of a spread charge. Leave `amount` out to match as much as the credit has left."""
    credit_id: int
    amount: Optional[float] = None
