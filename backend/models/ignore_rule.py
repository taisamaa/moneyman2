from sqlalchemy import Column, ForeignKey, Integer, String, DateTime
from sqlalchemy.sql import func

from core.database import Base


class IgnoreRuleModel(Base):
    """A statement line the user has flagged as "not a real transaction"
    (e.g. a mis-parsed summary field like "Available Credit" or "Previous
    Balance" that a future statement's exact wording didn't already get
    caught by the built-in boilerplate filter — see
    statement_parsers.common._STATEMENT_BOILERPLATE_RE for the proactive,
    non-editable half of this same problem). `pattern` is matched against
    the lowercased, normalized description during import, before a row is
    even offered as a transaction — mirrors CategoryRuleModel's shape, but
    this is "never show this at all," not "categorize this as X."
    """

    __tablename__ = "ignore_rules"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    # The LEDGER owns this row (all access is by ledger membership); user_id above is just the creator.
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    pattern = Column(String, nullable=False)
    created_at = Column(DateTime, server_default=func.now())
