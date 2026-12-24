from datetime import datetime

from sqlalchemy import Column, Integer, Float, String, DateTime, ForeignKey

from core.database import Base


class BalanceHistoryModel(Base):
    """A point-in-time snapshot of an account's balance.

    Free data sources (and even paid Plaid) cannot backfill balance history from
    before an account was connected, so we accumulate our own time-series here:
    one row is written every time a balance changes — whether by manual edit or
    by importing a statement. This is what powers net-worth-over-time charts.
    """

    __tablename__ = "balance_history"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    account_id = Column(
        Integer,
        ForeignKey("accounts.id", ondelete="CASCADE"),
        nullable=False,
        index=True,
    )
    balance = Column(Float, nullable=False)
    recorded_at = Column(DateTime, nullable=False, default=datetime.utcnow)
    source = Column(String, nullable=False, default="manual")  # manual | ofx | csv
