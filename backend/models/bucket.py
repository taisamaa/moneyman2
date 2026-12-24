from datetime import date

from sqlalchemy import Column, Integer, String, Boolean, Float, ForeignKey, Date, UniqueConstraint
from sqlalchemy.orm import relationship

from core.database import Base


class BucketModel(Base):
    __tablename__ = "buckets"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    # The LEDGER owns this row (all access is by ledger membership); user_id above is just the creator.
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    name = Column(String, nullable=False)
    is_split_routing = Column(Boolean, default=False)
    global_weight = Column(Integer, default=0)  # Relative distribution weight across all buckets
    balance = Column(Float, default=0.0)
    max_limit = Column(Float, nullable=True)

    # --- Goal fields (v0.11.0). All optional: a bucket with none of them behaves exactly as before. ---
    # What the goal is saving toward and by when. `max_limit` stays what it always was (routing pauses once the balance
    # reaches it); the app's "Stop routing at target" switch simply sets max_limit = target_amount.
    target_amount = Column(Float, nullable=True)
    target_date = Column(Date, nullable=True)
    icon = Column(String, nullable=True)   # a key the app maps to an icon, e.g. "home"
    color = Column(String, nullable=True)  # a key the app maps to a colour, e.g. "violet"
    # "active" | "completed" | "archived". Only active buckets receive routed deposits.
    status = Column(String, nullable=False, default="active", server_default="active")
    completed_at = Column(Date, nullable=True)
    # When the goal started; pace is measured from here to target_date. Buckets that existed before v0.11.0 get the
    # day they were migrated (we have no earlier date).
    started_on = Column(Date, nullable=True, default=date.today)
    # v0.13.4: "standard" (money is routed in by rules) or "retirement" (its balance is the live total of the accounts linked to it, see
    # BucketLinkModel; nothing is routed in or taken out).
    kind = Column(String, nullable=False, default="standard", server_default="standard")

    allocations = relationship(
        "BucketAllocationModel", back_populates="bucket", cascade="all, delete-orphan"
    )
    seeds = relationship(
        "BucketSeedModel", back_populates="bucket", cascade="all, delete-orphan"
    )
    links = relationship(
        "BucketLinkModel", back_populates="bucket", cascade="all, delete-orphan"
    )

    __table_args__ = (
        UniqueConstraint("ledger_id", "name", name="uq_bucket_ledger_name"),
    )


class BucketSeedModel(Base):
    """Per-account dollar earmark making up a bucket's initial balance.

    A bucket's starting balance is composed of amounts drawn (as a virtual
    earmark — the account balance is never reduced) from one or more linked
    accounts. Tracking it per account lets us cap total earmarks against an
    account's balance when creating future buckets.

    References the account by id, not name (account names are only unique
    per-user now, so a name-based FK would ambiguously match another user's
    account of the same name).
    """

    __tablename__ = "bucket_seeds"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    bucket_id = Column(Integer, ForeignKey("buckets.id", ondelete="CASCADE"), nullable=False)
    account_id = Column(Integer, ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False, index=True)
    amount = Column(Float, nullable=False)

    bucket = relationship("BucketModel", back_populates="seeds")


class BucketAllocationModel(Base):
    __tablename__ = "bucket_allocations"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    bucket_id = Column(Integer, ForeignKey("buckets.id", ondelete="CASCADE"), nullable=False)
    account_id = Column(Integer, ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False, index=True)
    percentage = Column(Integer, nullable=True)
    fixed_amount = Column(Float, nullable=True)
    start_date = Column(Date, nullable=True)
    end_date = Column(Date, nullable=True)
    # v0.11.0: the income this rule applies to. NULL = every deposit into the account (how rules always worked). Set =
    # only deposits recorded as that income (see models/income_source.py).
    income_source_id = Column(Integer, ForeignKey("income_sources.id", ondelete="SET NULL"), nullable=True, index=True)

    bucket = relationship("BucketModel", back_populates="allocations")


class BucketLinkModel(Base):
    """An account a retirement bucket totals up (v0.13.4). The bucket counts the account's whole balance unless `counted_amount` is set,
    in which case it counts only that much (an account shared with other purposes, say)."""

    __tablename__ = "bucket_account_links"

    id = Column(Integer, primary_key=True, index=True)
    bucket_id = Column(Integer, ForeignKey("buckets.id", ondelete="CASCADE"), nullable=False, index=True)
    account_id = Column(Integer, ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False, index=True)
    counted_amount = Column(Float, nullable=True)  # NULL = the account's whole balance

    bucket = relationship("BucketModel", back_populates="links")

    __table_args__ = (UniqueConstraint("bucket_id", "account_id", name="uq_bucket_link_account"),)
