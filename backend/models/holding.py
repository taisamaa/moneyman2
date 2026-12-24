from sqlalchemy import Column, Integer, String, Float, Boolean, DateTime, ForeignKey
from sqlalchemy.orm import relationship

from core.database import Base


class HoldingModel(Base):
    """A single security position (one ticker) inside an investment account.

    A holding is the roll-up of one or more purchase lots of the same ticker.
    Current value = sum(lot.shares) * current_price, where current_price comes
    from the price service (cached in ``security_prices``). If the free price
    API cannot quote the ticker (common for some employer 401k funds), the
    holding is marked ``unpriceable`` and valued from ``manual_price`` instead.
    """

    __tablename__ = "holdings"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    account_id = Column(
        Integer,
        ForeignKey("accounts.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    ticker = Column(String, nullable=False, index=True)
    name = Column(String, nullable=True)  # human-readable security/fund name

    # Plaid's security type (equity | etf | mutual fund | cash | fixed income |
    # derivative | ...) — powers the Invest tab's allocation breakdown for
    # synced accounts. NULL for hand-entered holdings.
    security_type = Column(String, nullable=True)

    # Fallback valuation when the price API can't quote this ticker.
    unpriceable = Column(Boolean, nullable=True, default=False)
    manual_price = Column(Float, nullable=True)
    manual_price_at = Column(DateTime, nullable=True)

    account = relationship("AccountModel")
    lots = relationship(
        "InvestmentLotModel", back_populates="holding", cascade="all, delete-orphan"
    )
