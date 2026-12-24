from typing import Optional

from pydantic import BaseModel, Field


class IncomeSourceCreate(BaseModel):
    name: str = Field(..., min_length=1, max_length=60)
    account_id: int
    income_category_id: Optional[int] = None
    monthly_amount: Optional[float] = Field(None, ge=0)
    gross_pay: Optional[float] = Field(None, ge=0)
    tax_withheld: Optional[float] = Field(None, ge=0)
    pretax_savings: Optional[float] = Field(None, ge=0)


class IncomeSourceUpdate(BaseModel):
    """The account an income arrives in cannot change: rules and recorded deposits are tied to it."""
    name: Optional[str] = Field(None, min_length=1, max_length=60)
    income_category_id: Optional[int] = None
    monthly_amount: Optional[float] = Field(None, ge=0)
    # Paycheck details (v0.12.0), per paycheck. Send null to clear one.
    gross_pay: Optional[float] = Field(None, ge=0)
    tax_withheld: Optional[float] = Field(None, ge=0)
    pretax_savings: Optional[float] = Field(None, ge=0)
