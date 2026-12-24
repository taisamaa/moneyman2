from sqlalchemy import Column, Date, DateTime, ForeignKey, Integer, UniqueConstraint
from sqlalchemy.sql import func

from core.database import Base


class ExpenseSpreadModel(Base):
    """An expense that covers several months, shown as an equal share in each of them (v0.14.0).

    The transaction and the account balance are never touched. Reports (budgets, the Money Map, the Expenses totals) show
    `net / months` in each month from `start_month` instead of the whole charge in the month it was paid, where `net` is the cost
    minus what has been refunded (a refund is matched with the same link shared-expense repayments use). One spread per expense.
    See services/spread_service.py.
    """

    __tablename__ = "expense_spreads"

    id = Column(Integer, primary_key=True, index=True)
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    transaction_id = Column(Integer, ForeignKey("transactions.id", ondelete="CASCADE"), nullable=False, index=True)
    start_month = Column(Date, nullable=False)  # always the 1st of a month
    months = Column(Integer, nullable=False)
    created_at = Column(DateTime, server_default=func.now())

    __table_args__ = (UniqueConstraint("transaction_id", name="uq_spread_transaction"),)
