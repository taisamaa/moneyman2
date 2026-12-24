from sqlalchemy import Column, Integer, String, Date, DateTime, ForeignKey, UniqueConstraint
from sqlalchemy.sql import func
from sqlalchemy.orm import relationship

from core.database import Base


class TripModel(Base):
    """A user-defined date range + account scope for grouping expenses while
    traveling (e.g. a vacation). Transactions are auto-associated by
    services.trip_service (both a one-time backfill on create/widen, and an
    ongoing hook at transaction-creation time in expense_service/
    expense_import_service/plaid_sync_service) but stay freely editable
    afterward via transactions.trip_id.
    """

    __tablename__ = "trips"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    # The LEDGER owns this row (all access is by ledger membership); user_id above is just the creator.
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    name = Column(String, nullable=False)
    location = Column(String, nullable=True)
    start_date = Column(Date, nullable=False)
    end_date = Column(Date, nullable=False)
    created_at = Column(DateTime, server_default=func.now())

    accounts = relationship(
        "TripAccountModel", back_populates="trip", cascade="all, delete-orphan"
    )


class TripAccountModel(Base):
    """One account in a trip's account scope — a transaction only
    auto-associates to a trip if it's on one of these accounts."""

    __tablename__ = "trip_accounts"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    trip_id = Column(Integer, ForeignKey("trips.id", ondelete="CASCADE"), nullable=False, index=True)
    account_id = Column(Integer, ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False, index=True)

    trip = relationship("TripModel", back_populates="accounts")

    __table_args__ = (
        UniqueConstraint("trip_id", "account_id", name="uq_trip_account"),
    )
