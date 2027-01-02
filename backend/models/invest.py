import sqlalchemy as sa
from sqlalchemy import Boolean, Column, Date, DateTime, Float, ForeignKey, Integer, String, UniqueConstraint
from sqlalchemy.sql import func

from core.database import Base


class InvestTagModel(Base):
    """Which Invest-tab group an account, or one position inside it, belongs to (v0.14.0).

    `ticker` NULL tags the whole account; a ticker tags that position, and a position tag beats its account's tag. `group` is
    "cash" (HYSA & cash), "invest" (Investments), "retirement" (an account the member wants under Retirement) or "hidden". `kind` is
    only a label (Money market fund, HYSA account, T-bills, CDs, Bonds). See services/invest_service.py.
    """

    __tablename__ = "invest_tags"

    id = Column(Integer, primary_key=True, index=True)
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    account_id = Column(Integer, ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False, index=True)
    ticker = Column(String, nullable=True)
    group = Column(String, nullable=False)
    kind = Column(String, nullable=True)
    created_at = Column(DateTime, server_default=func.now())

    __table_args__ = (UniqueConstraint("account_id", "ticker", name="uq_invest_tag_target"),)


class InvestSettingModel(Base):
    """Per-ledger Invest rules. `new_holdings`: "ask" (a new money-market-like holding waits for the member to choose) or "cash" (money
    market funds go to HYSA & cash by themselves)."""

    __tablename__ = "invest_settings"

    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), primary_key=True)
    new_holdings = Column(String, nullable=False, default="ask", server_default="ask")


class RetirementAnchorModel(Base):
    """Numbers the member types for a retirement account because Plaid cannot know them (v0.14.0): the balance on Dec 31 of the year before
    `year` (`start_balance`) and, for a year Plaid did not see in full, the total put in that year (`contributions`)."""

    __tablename__ = "retirement_anchors"

    id = Column(Integer, primary_key=True, index=True)
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    account_id = Column(Integer, ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False, index=True)
    year = Column(Integer, nullable=False)
    start_balance = Column(Float, nullable=True)
    contributions = Column(Float, nullable=True)
    created_at = Column(DateTime, server_default=func.now())

    __table_args__ = (UniqueConstraint("account_id", "year", name="uq_retirement_anchor"),)


class TransferLinkModel(Base):
    """A confirmed (or rejected) pairing of money leaving one account with the same money arriving in another (v0.14.0).

    The outflow is always a bank transaction (`out_txn_id`). The arrival is either another bank transaction (`in_txn_id`) or a brokerage
    cash deposit (`inv_txn_id`). Confirming re-kinds the bank side(s) so a move between the member's own accounts is not spending or
    income (the previous kinds are kept to undo it). A rejected pair is never proposed again. See services/transfer_service.py.
    """

    __tablename__ = "transfer_links"

    id = Column(Integer, primary_key=True, index=True)
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    out_txn_id = Column(Integer, ForeignKey("transactions.id", ondelete="CASCADE"), nullable=False, index=True)
    in_txn_id = Column(Integer, ForeignKey("transactions.id", ondelete="CASCADE"), nullable=True, index=True)
    inv_txn_id = Column(Integer, ForeignKey("investment_transactions.id", ondelete="CASCADE"), nullable=True, index=True)
    amount = Column(Float, nullable=False)
    status = Column(String, nullable=False, default="confirmed")  # confirmed | rejected
    prev_out_kind = Column(String, nullable=True)
    prev_in_kind = Column(String, nullable=True)
    moved_on = Column(Date, nullable=True)
    created_at = Column(DateTime, server_default=func.now())

    __table_args__ = (UniqueConstraint("out_txn_id", "in_txn_id", "inv_txn_id", name="uq_transfer_pair"),)


class ContributionProfileModel(Base):
    """What the yearly contribution limits depend on for one member of one ledger (#10): age band and HSA cover."""

    __tablename__ = "contribution_profiles"

    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), primary_key=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), primary_key=True)
    age_band = Column(String, nullable=False, default="under50", server_default="under50")
    hsa_family = Column(Boolean, nullable=False, default=False, server_default=sa.false())


class ContributionEntryModel(Base):
    """Per account and tax year (#10): the figure the member typed (a paystub's year to date), which replaces what Plaid
    saw, and whether they asked for a limit card for an account with nothing going in."""

    __tablename__ = "contribution_entries"

    id = Column(Integer, primary_key=True, index=True)
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    account_id = Column(Integer, ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False, index=True)
    year = Column(Integer, nullable=False)
    contributed = Column(Float, nullable=True)
    show = Column(Boolean, nullable=False, default=False, server_default=sa.false())

    __table_args__ = (UniqueConstraint("account_id", "year", name="uq_contribution_entry"),)


class ContributionFigureModel(Base):
    """A limit the member corrected for their ledger, replacing the figure the app ships with (#10)."""

    __tablename__ = "contribution_figures"

    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), primary_key=True)
    year = Column(Integer, primary_key=True)
    key = Column(String, primary_key=True)
    amount = Column(Float, nullable=False)
