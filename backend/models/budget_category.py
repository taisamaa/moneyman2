from sqlalchemy import Column, Date, DateTime, Float, ForeignKey, Integer, String, UniqueConstraint
from sqlalchemy.orm import relationship
from sqlalchemy.sql import func

from core.database import Base


class BudgetCategoryModel(Base):
    """A ledger-defined spending BUCKET for budgeting — e.g. "Food" — distinct
    from the expense CATEGORIES transactions actually carry (Groceries,
    Eating Out, Food Delivery). A budget category rolls up one or more member
    expense categories, mapped via BudgetCategoryMemberModel below, and its
    per-month amount lives in BudgetAmountModel (effective-dated). Replaces
    the earlier v1 of Budgets, which set a limit directly on one expense
    category — too rigid, since a household thinks of "Food" as one number
    even though the app tracks groceries/eating-out/delivery as separate
    transaction categories for other reasons (rules, reports). See
    decisions.md.

    Owned by a LEDGER (ledger_id), not a single user — every member of the
    ledger sees and edits the same budget categories. user_id stays as the
    creator (audit only).
    """

    __tablename__ = "budget_categories"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    name = Column(String, nullable=False)
    icon = Column(String, nullable=True)
    color = Column(String, nullable=True)
    # LEGACY (pre-v0.10.1): the single flat limit. No longer read or written —
    # amounts live in BudgetAmountModel now. Kept (not dropped) so nothing is
    # destroyed by the upgrade; a later release can remove it.
    monthly_limit = Column(Float, nullable=True)
    # "fixed" (rent, wifi) | "variable" (groceries, gas) | NULL (unclassified).
    expense_type = Column(String, nullable=True)
    created_at = Column(DateTime, server_default=func.now())
    updated_at = Column(DateTime, server_default=func.now(), onupdate=func.now())

    members = relationship(
        "BudgetCategoryMemberModel", cascade="all, delete-orphan", backref="budget_category"
    )
    amounts = relationship("BudgetAmountModel", cascade="all, delete-orphan", backref="budget_category")

    __table_args__ = (
        UniqueConstraint("ledger_id", "name", name="uq_budget_category_ledger_name"),
    )


class BudgetCategoryMemberModel(Base):
    """One expense category's membership in a budget category, for a range of
    months: [start_month, end_month) — NULL start = since forever, NULL end =
    still a member. Ranges let membership change over time (a Costco
    membership starting in September joins "Groceries" from September, while
    earlier months keep their old figures). Within a ledger an expense
    category belongs to at most ONE budget category in any given month, so
    spend is never double-counted — enforced in budget_service (ranges can't
    be a plain unique constraint). A category with no covering row in a month
    is "unbudgeted" for that month.
    """

    __tablename__ = "budget_category_members"

    id = Column(Integer, primary_key=True, index=True)
    budget_category_id = Column(
        Integer, ForeignKey("budget_categories.id", ondelete="CASCADE"), nullable=False, index=True
    )
    category_id = Column(Integer, ForeignKey("categories.id", ondelete="CASCADE"), nullable=False, index=True)
    start_month = Column(Date, nullable=True)  # first day of the first month covered (inclusive)
    end_month = Column(Date, nullable=True)  # first day of the first month NOT covered (exclusive)


class BudgetAmountModel(Base):
    """A budget amount taking effect from `effective_month` and carrying
    forward until the next row. amount NULL is an explicit "not set" marker
    (a zero or cleared budget is stored this way — 0 means unset), which
    also stops an earlier amount carrying into later months."""

    __tablename__ = "budget_amounts"

    id = Column(Integer, primary_key=True, index=True)
    budget_category_id = Column(
        Integer, ForeignKey("budget_categories.id", ondelete="CASCADE"), nullable=False, index=True
    )
    effective_month = Column(Date, nullable=False)  # always the 1st of a month
    amount = Column(Float, nullable=True)

    __table_args__ = (
        UniqueConstraint("budget_category_id", "effective_month", name="uq_budget_amount_month"),
    )
