from sqlalchemy import Column, ForeignKey, Integer, String, Boolean, DateTime, UniqueConstraint
from sqlalchemy.sql import func

from core.database import Base


class CategoryModel(Base):
    """A spend or income category (Groceries, Paycheck, ...).

    `kind` separates the two category sets shown as distinct views in the
    Expenses tab (Spending vs Income) — a category never applies to both.
    Fully per-user: each user gets their own copy of the starter set seeded
    at account creation (services/expense_seed_service.py), not a shared
    global set — `is_system` just marks a row as part of that starter set
    (still user-owned, editable) rather than user-created from scratch.
    """

    __tablename__ = "categories"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    # The LEDGER owns this row (all access is by ledger membership); user_id above is just the creator.
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    name = Column(String, nullable=False)
    kind = Column(String, nullable=False)  # "expense" | "income"
    icon = Column(String, nullable=True)
    color = Column(String, nullable=True)
    is_system = Column(Boolean, nullable=True, default=False)
    # True only for the built-in "Ignored" category — excludes its
    # transactions from income/expense totals (services/expense_service.py's
    # get_summary). Not a general per-category toggle: there's no
    # update/delete endpoint for categories, so this is set at creation time
    # only (expense_seed_service.py) and never exposed as settable via the API.
    is_excluded_from_totals = Column(Boolean, nullable=False, default=False, server_default="0")
    created_at = Column(DateTime, server_default=func.now())

    __table_args__ = (
        UniqueConstraint("ledger_id", "name", name="uq_category_ledger_name"),
    )
