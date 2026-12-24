from sqlalchemy import Column, Integer, String, Boolean, DateTime, ForeignKey
from sqlalchemy.sql import func
from sqlalchemy.orm import relationship

from core.database import Base


class CategoryRuleModel(Base):
    """A merchant-name rule the categorizer checks before falling back to MCC.

    `pattern` is a regex (or plain substring, which is valid regex) matched
    against the lowercased, normalized merchant name. Lower `priority` is
    checked first; user corrections are inserted at top priority so they
    always win over the seeded defaults — this table *is* the "gets smarter
    over time" learning loop.
    """

    __tablename__ = "category_rules"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    # The LEDGER owns this row (all access is by ledger membership); user_id above is just the creator.
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    pattern = Column(String, nullable=False)
    category_id = Column(Integer, ForeignKey("categories.id", ondelete="CASCADE"), nullable=False, index=True)
    priority = Column(Integer, nullable=False, default=100)
    is_user_defined = Column(Boolean, nullable=True, default=False)
    created_at = Column(DateTime, server_default=func.now())

    category = relationship("CategoryModel")
