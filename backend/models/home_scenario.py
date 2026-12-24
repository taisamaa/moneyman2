from sqlalchemy import Column, DateTime, ForeignKey, Integer, String, Text
from sqlalchemy.sql import func

from core.database import Base


class HomeScenarioModel(Base):
    """A saved Home planner scenario (v0.11.0): the planner's inputs as JSON, private to the member who saved it within
    one ledger. The math runs in the app; the server only stores and returns the inputs."""

    __tablename__ = "home_scenarios"

    id = Column(Integer, primary_key=True, index=True)
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    name = Column(String, nullable=False)
    data = Column(Text, nullable=False)
    created_at = Column(DateTime, server_default=func.now())
