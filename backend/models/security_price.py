from sqlalchemy import Column, Integer, String, Float, Date, DateTime, UniqueConstraint
from sqlalchemy.orm import relationship

from core.database import Base


class SecurityPriceModel(Base):
    """Cached security price point, keyed by (ticker, as_of, kind).

    The free price APIs (Twelve Data ~800 req/day, Alpha Vantage ~25 req/day)
    are rate-limited, so every quote we fetch is cached here and reused:
      - kind="current": the latest quote for a ticker (one row kept fresh).
      - kind="historical": the closing price on a specific date, used to derive
        shares from dollar contributions and to anchor YTD / date-range gains.
    """

    __tablename__ = "security_prices"
    __table_args__ = (
        UniqueConstraint("ticker", "as_of", "kind", name="uq_security_price_point"),
    )

    id = Column(Integer, primary_key=True, index=True)
    ticker = Column(String, nullable=False, index=True)
    price = Column(Float, nullable=False)
    as_of = Column(Date, nullable=False)
    kind = Column(String, nullable=False, default="historical")  # current | historical
    source = Column(String, nullable=True)  # twelvedata | alphavantage | manual
    fetched_at = Column(DateTime, nullable=True)
