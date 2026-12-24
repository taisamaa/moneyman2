from sqlalchemy import Column, DateTime, ForeignKey, Integer, UniqueConstraint
from sqlalchemy.sql import func

from core.database import Base


class AccountAccessModel(Base):
    """LEGACY since v0.10.2 — per-account sharing is retired: ledger membership is the only
    access rule now (see services/ledger_service.py). This table is no longer read or written;
    it is kept so nothing is destroyed by the upgrade (the v0.10.2 migration reads it only to
    know what it was)."""

    __tablename__ = "account_access"

    id = Column(Integer, primary_key=True, index=True)
    account_id = Column(Integer, ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    created_at = Column(DateTime, server_default=func.now())

    __table_args__ = (
        UniqueConstraint("account_id", "user_id", name="uq_account_access"),
    )
