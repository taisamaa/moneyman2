from sqlalchemy import Column, Date, DateTime, Float, ForeignKey, Integer, String, UniqueConstraint
from sqlalchemy.sql import func

from core.database import Base


class InvestmentTransactionModel(Base):
    """One brokerage/401k transaction synced from Plaid's
    /investments/transactions/get — buys, sells, dividends, contributions,
    fees. Kept separate from TransactionModel on purpose: those rows feed the
    Expenses tab's spend/income totals, and a stock purchase or a dividend
    reinvestment must never leak into them.

    Powers the Invest tab's dividend/contribution figures (real numbers
    Plaid can supply, unlike YTD price gain which needs purchase dates) and
    the HYSA account's activity list (SPAXX buys/sells — see
    plaid_investment_sync_service).

    `amount` keeps PLAID'S sign convention (positive = cash debited from the
    account, e.g. a purchase; negative = cash credited, e.g. a dividend or
    sale) — converted at read time, never mutated on write, so what's stored
    is exactly what Plaid said.
    """

    __tablename__ = "investment_transactions"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    account_id = Column(Integer, ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False, index=True)
    plaid_transaction_id = Column(String, nullable=False)
    date = Column(Date, nullable=False, index=True)
    name = Column(String, nullable=True)
    type = Column(String, nullable=True)      # buy | sell | cash | fee | transfer | cancel
    subtype = Column(String, nullable=True)   # dividend, interest, contribution, deposit, ...
    ticker = Column(String, nullable=True, index=True)
    quantity = Column(Float, nullable=True)
    price = Column(Float, nullable=True)
    amount = Column(Float, nullable=False, default=0.0)
    created_at = Column(DateTime, server_default=func.now())

    __table_args__ = (
        UniqueConstraint("account_id", "plaid_transaction_id", name="uq_investment_txn"),
    )
