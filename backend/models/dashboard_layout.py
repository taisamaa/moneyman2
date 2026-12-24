from sqlalchemy import Column, DateTime, ForeignKey, Integer, Text, UniqueConstraint
from sqlalchemy.sql import func

from core.database import Base


class DashboardLayoutModel(Base):
    """One member's Dashboard Overview layout in one ledger (v0.11.0): which widgets, in what order, at what size, and which are
    hidden, as JSON. A member with no row sees the MoneyMan default (services/dashboard_service.py). Layouts are private to
    their owner: nobody else in the ledger can read or change them."""

    __tablename__ = "dashboard_layouts"

    id = Column(Integer, primary_key=True, index=True)
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    layout = Column(Text, nullable=False)
    updated_at = Column(DateTime, server_default=func.now(), onupdate=func.now())

    __table_args__ = (UniqueConstraint("ledger_id", "user_id", name="uq_dashboard_layout_member"),)
