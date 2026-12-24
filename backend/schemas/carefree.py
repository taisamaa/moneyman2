from typing import Optional

from pydantic import BaseModel


class CarefreeCreate(BaseModel):
    name: str = "Carefree spending"
    monthly_amount: float
    start: str = "this_month"  # "this_month" | "next_month"


class CarefreeUpdate(BaseModel):
    name: Optional[str] = None
    # A new monthly amount. It takes effect from the 1st of next month; months already topped up keep theirs.
    monthly_amount: Optional[float] = None


class CarefreeAdditionCreate(BaseModel):
    """Money set aside for a fund from an income stream (an income source or an income category: give one of the two): give either dollars
    or a percentage of what the stream brought in that month."""
    income_source_id: Optional[int] = None
    income_category_id: Optional[int] = None
    amount: Optional[float] = None
    percent: Optional[float] = None
    note: Optional[str] = None
    month: Optional[str] = None  # "YYYY-MM": the month whose income it is taken from, this one or any earlier; this month when omitted


class CarefreeAdditionUpdate(BaseModel):
    amount: Optional[float] = None
    percent: Optional[float] = None
    note: Optional[str] = None
