from sqlalchemy import Column, Integer, String, Float, Date, ForeignKey
from sqlalchemy.orm import relationship

from core.database import Base


class InvestmentLotModel(Base):
    """One purchase lot of a holding: N shares bought at a price on a date.

    The lot is the unit of cost-basis and capital-gains accounting:
      cost_basis   = shares * price_per_share
      market_value = shares * current_price
      gain         = market_value - cost_basis
    Holding period (for unrealized short- vs long-term gains, "if sold today")
    is measured from ``acquired_on``. ``acquired_on`` may be NULL for lots seeded
    from a Fidelity Positions CSV (which carries no per-lot dates); such lots are
    excluded from the ST/LT split until the user supplies a date.
    """

    __tablename__ = "investment_lots"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    holding_id = Column(
        Integer,
        ForeignKey("holdings.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    shares = Column(Float, nullable=False)
    price_per_share = Column(Float, nullable=False)
    acquired_on = Column(Date, nullable=True)
    source = Column(String, nullable=False, default="manual")  # manual | fidelity_csv | fidelity_401k_pdf

    holding = relationship("HoldingModel", back_populates="lots")
