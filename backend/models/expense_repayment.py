from sqlalchemy import Column, DateTime, Float, ForeignKey, Integer, UniqueConstraint
from sqlalchemy.sql import func

from core.database import Base


class ExpenseRepaymentModel(Base):
    """Part of a credit (a Venmo/Zelle payment received) that repays part of a shared expense (v0.12.0).

    One credit can repay many expenses (three months of phone bill paid at once) and one expense can be repaid by many credits.
    The repaid amount stops counting as a plain credit in the month it arrived and instead reduces the expense's own month and
    category, so Net saved over a range holding both is unchanged and only the attribution moves. See services/repayment_service.py.
    """

    __tablename__ = "expense_repayments"

    id = Column(Integer, primary_key=True, index=True)
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    expense_id = Column(Integer, ForeignKey("transactions.id", ondelete="CASCADE"), nullable=False, index=True)
    credit_id = Column(Integer, ForeignKey("transactions.id", ondelete="CASCADE"), nullable=False, index=True)
    amount = Column(Float, nullable=False)
    created_at = Column(DateTime, server_default=func.now())

    __table_args__ = (UniqueConstraint("expense_id", "credit_id", name="uq_repayment_expense_credit"),)
