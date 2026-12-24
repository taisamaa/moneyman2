from sqlalchemy import Column, Date, DateTime, Float, ForeignKey, Integer, String, UniqueConstraint
from sqlalchemy.orm import relationship
from sqlalchemy.sql import func

from core.database import Base


class CarefreeFundModel(Base):
    """One of a ledger's Carefree funds (v0.13.1; several per ledger from v0.13.3): a set amount is added every month from `started_on`, and every expense tagged to the fund
    (`transactions.carefree_fund_id`) is taken out. Its balance is never stored: it is what has been added so far minus what has been
    tagged, worked out on every read, so an edited, deleted or re-tagged transaction can never leave it wrong. A ledger may have several; how many each member can make is the CAREFREE_MAX_FUNDS_PER_USER setting."""

    __tablename__ = "carefree_funds"

    id = Column(Integer, primary_key=True, index=True)
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)  # the creator
    name = Column(String, nullable=False)
    started_on = Column(Date, nullable=False)  # always the 1st of the first month that is topped up
    # v0.16.0: from this month (a 1st) the fund's top-ups are a "Carefree" expense in the monthly budget and its tagged spending leaves the
    # category budgets. A fund made from v0.16.0 on has `started_on` here; one that existed before gets the month it was upgraded in, so
    # earlier months keep the figures they always had.
    budget_from = Column(Date, nullable=True)
    created_at = Column(DateTime, server_default=func.now())

    rates = relationship("CarefreeRateModel", back_populates="fund", cascade="all, delete-orphan", order_by="CarefreeRateModel.effective_from")
    additions = relationship("CarefreeAdditionModel", back_populates="fund", cascade="all, delete-orphan", order_by="CarefreeAdditionModel.id")


class CarefreeRateModel(Base):
    """The monthly top-up from `effective_from` (a 1st of a month) until the next row. Earlier months keep the amount they had."""

    __tablename__ = "carefree_rates"

    id = Column(Integer, primary_key=True, index=True)
    fund_id = Column(Integer, ForeignKey("carefree_funds.id", ondelete="CASCADE"), nullable=False, index=True)
    effective_from = Column(Date, nullable=False)
    amount = Column(Float, nullable=False)

    fund = relationship("CarefreeFundModel", back_populates="rates")

    __table_args__ = (UniqueConstraint("fund_id", "effective_from", name="uq_carefree_rate_month"),)


class CarefreeAdditionModel(Base):
    """Money set aside for a fund from one income stream in one month (v0.16.0): "$300 of my Bonus to Fun". It adds to the fund's balance,
    comes out of what that income stream had left that month (so several funds can share a stream until it runs out), and shows as a
    "Carefree" expense in the budget of the month it was added. `percent` is only what the member typed; the dollars in `amount` are what counts."""

    __tablename__ = "carefree_additions"

    id = Column(Integer, primary_key=True, index=True)
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    fund_id = Column(Integer, ForeignKey("carefree_funds.id", ondelete="CASCADE"), nullable=False, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False)
    income_source_id = Column(Integer, ForeignKey("income_sources.id", ondelete="SET NULL"), nullable=True, index=True)
    # An income stream is an income source (an account set up by hand) or an income category (Paycheck, Bonus, ...), which also works for
    # accounts that sync from a bank. Exactly one of the two is set while the stream exists.
    income_category_id = Column(Integer, ForeignKey("categories.id", ondelete="SET NULL"), nullable=True, index=True)
    source_name = Column(String, nullable=False)  # kept so the history still names the stream if it is deleted
    month = Column(Date, nullable=False)  # the 1st of the month whose budget it is a Carefree expense in (the month it was added)
    # the 1st of the month whose income it was taken from (v0.16.2: any month up to this one). NULL, for rows made before that, means `month`.
    income_month = Column(Date, nullable=True)
    amount = Column(Float, nullable=False)
    percent = Column(Float, nullable=True)
    note = Column(String, nullable=True)
    created_at = Column(DateTime, server_default=func.now())

    fund = relationship("CarefreeFundModel", back_populates="additions")
