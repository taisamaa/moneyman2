from datetime import date
from typing import List, Optional

from pydantic import BaseModel


# -------- requests --------

class LotCreate(BaseModel):
    ticker: str
    shares: float
    price_per_share: float
    acquired_on: Optional[date] = None
    name: Optional[str] = None


class LotUpdate(BaseModel):
    shares: Optional[float] = None
    price_per_share: Optional[float] = None
    acquired_on: Optional[date] = None


class ContributionSplit(BaseModel):
    ticker: str
    pct: float
    name: Optional[str] = None


class ContributionCreate(BaseModel):
    amount: float
    on: date
    splits: List[ContributionSplit]


class ManualPriceUpdate(BaseModel):
    price: float


class TrackingToggle(BaseModel):
    is_investment: bool


class TickerRename(BaseModel):
    ticker: str


class LotDrivenToggle(BaseModel):
    # True → "fully itemized": balance becomes the holdings' live value.
    # False → keep the user-maintained total while still itemizing.
    lot_driven: bool


# -------- responses (built as plain dicts by the service; these document shape) --------

class LotView(BaseModel):
    id: int
    holding_id: int
    shares: float
    price_per_share: float
    acquired_on: Optional[date]
    source: str
    cost_basis: float
    market_value: float
    gain: float
    term: Optional[str]
    priced: bool


class HoldingView(BaseModel):
    id: int
    ticker: str
    name: Optional[str]
    shares: float
    current_price: Optional[float]
    priced: bool
    unpriceable: bool
    manual_price: Optional[float]
    cost_basis: float
    market_value: float
    gain: float
    gain_pct: float
    lots: List[LotView]


class InvestmentAccountSummary(BaseModel):
    id: int
    name: str
    type: str
    is_investment: bool
    cost_basis: float
    current_value: float
    gain: float
    gain_pct: float
    short_term_gain: float
    short_term_pct: float
    long_term_gain: float
    long_term_pct: float
    undated_gain: float
    period_start: date
    period_gain: Optional[float]
    period_contributions: float
    holdings: List[HoldingView]
