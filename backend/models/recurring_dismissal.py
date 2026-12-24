from sqlalchemy import Column, DateTime, ForeignKey, Integer, String, UniqueConstraint
from sqlalchemy.sql import func

from core.database import Base


class RecurringDismissalModel(Base):
    """A merchant the user said isn't actually recurring — e.g. two unrelated
    charges to the same normalized merchant that happened to land about a
    month apart. Keyed on (merchant_normalized, kind) exactly like the
    detector groups transactions, so dismissing one hides it from every
    future detection run without touching any transaction."""

    __tablename__ = "recurring_dismissals"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    # The LEDGER owns this row (all access is by ledger membership); user_id above is just the creator.
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    merchant_normalized = Column(String, nullable=False)
    kind = Column(String, nullable=False)
    created_at = Column(DateTime, server_default=func.now())

    __table_args__ = (
        UniqueConstraint("ledger_id", "merchant_normalized", "kind", name="uq_recurring_dismissal"),
    )
