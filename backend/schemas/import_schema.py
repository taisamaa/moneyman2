from datetime import date as _date
from typing import List, Optional

from pydantic import BaseModel


class ParsedTransaction(BaseModel):
    # Aliased import (`_date`) is required here: naming this field `date` while
    # also using the bare `date` type would make Pydantic resolve the
    # annotation against this class's own `date` attribute instead of the
    # datetime.date import, silently collapsing the type to NoneType and
    # rejecting every real date (found via the test suite — every statement
    # import with a dated transaction was hitting a 500). The wire field name
    # is unaffected — Pydantic serializes by field name, not import alias.
    date: Optional[_date] = None
    amount: float
    description: str
    type: Optional[str] = None
    fitid: Optional[str] = None


class ImportSummary(BaseModel):
    account_id: int
    account_name: str
    source_format: str                      # ofx | csv
    detected_account_id: Optional[str] = None   # ACCTID from the file, if present
    statement_balance: Optional[float] = None
    statement_date: Optional[_date] = None
    previous_balance: float
    new_balance: float
    balance_updated: bool                   # True only if we actually changed the balance
    applied: bool                           # False for a dry-run preview
    transaction_count: int
    transactions: List[ParsedTransaction] = []
    truncated: bool = False                 # True if transactions list was capped
    warnings: List[str] = []
