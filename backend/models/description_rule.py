from sqlalchemy import Column, DateTime, ForeignKey, Integer, String
from sqlalchemy.orm import relationship
from sqlalchemy.sql import func

from core.database import Base


class DescriptionRuleModel(Base):
    """A rename rule (v0.10.3): any transaction whose ORIGINAL description contains `match_text` (case-insensitive,
    literal — `*` is just a character) is shown as `new_name`, optionally with `category_id`. Applies to future
    syncs/imports always, and to existing transactions when the user chooses. The ledger owns it; user_id is the
    creator. Transactions keep their original text (transactions.original_description)."""

    __tablename__ = "description_rules"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    match_text = Column(String, nullable=False)
    new_name = Column(String, nullable=False)
    category_id = Column(Integer, ForeignKey("categories.id", ondelete="SET NULL"), nullable=True)
    created_at = Column(DateTime, server_default=func.now())

    category = relationship("CategoryModel")
