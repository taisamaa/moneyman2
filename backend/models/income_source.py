from sqlalchemy import Column, DateTime, Float, ForeignKey, Integer, String, UniqueConstraint
from sqlalchemy.sql import func

from core.database import Base


class IncomeSourceModel(Base):
    """A named stream of income that arrives in one of the ledger's (manual) accounts, e.g. "Sam paycheck" = Paycheck deposits
    into Checking. Bucket rules can be tied to one so a goal is funded by that income only (v0.11.0).

    `income_category_id` ties the source to an income category (Paycheck, Bonus, ...) and is informational for routing: a
    deposit is routed by the source the user names when recording it. `monthly_amount` is the user's own typical total per
    month; when empty the figure is derived from the deposits recorded in the last 90 days (services/routing_service.py).
    """

    __tablename__ = "income_sources"

    id = Column(Integer, primary_key=True, index=True)
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False)
    name = Column(String, nullable=False)
    account_id = Column(Integer, ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False, index=True)
    income_category_id = Column(Integer, ForeignKey("categories.id", ondelete="SET NULL"), nullable=True)
    monthly_amount = Column(Float, nullable=True)
    # Paycheck details (v0.12.0), all per paycheck and optional. What lands in the account (the net) is gross - tax - pretax. The
    # Money Map scales these by the deposits it sees in `income_category_id` to show taxes and pre-tax savings it never received.
    gross_pay = Column(Float, nullable=True)
    tax_withheld = Column(Float, nullable=True)
    pretax_savings = Column(Float, nullable=True)
    created_at = Column(DateTime, server_default=func.now())

    __table_args__ = (UniqueConstraint("ledger_id", "name", name="uq_income_source_ledger_name"),)


class AccountDepositModel(Base):
    """One deposit recorded by hand through POST /accounts/{id}/deposit — the full amount before it is split between buckets.
    Kept so Routing can work out what an income typically brings in each month."""

    __tablename__ = "account_deposits"

    id = Column(Integer, primary_key=True, index=True)
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    account_id = Column(Integer, ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False, index=True)
    income_source_id = Column(Integer, ForeignKey("income_sources.id", ondelete="SET NULL"), nullable=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False)
    amount = Column(Float, nullable=False)
    created_at = Column(DateTime, server_default=func.now(), index=True)
