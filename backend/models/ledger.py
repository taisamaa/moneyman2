from sqlalchemy import Boolean, Column, DateTime, Float, ForeignKey, Integer, String, UniqueConstraint
from sqlalchemy.sql import func

from core.database import Base


class LedgerModel(Base):
    """The unit of data ownership and access (v0.10.2). A ledger owns every
    financial thing in the app — accounts (and their transactions, balances,
    holdings), categories and rules, buckets, trips, budgets, Plaid links.
    Access is by membership only: members see everything in it, non-members
    see nothing, and the instance admin gets no special access to a ledger's
    contents (the admin manages ledgers, not their data).

    One backend hosts many ledgers that know nothing about each other. Exactly
    one is the default (`is_default`): created with a fresh install, and the
    one new users join unless told otherwise. See docs/LEDGERS.md.
    """

    __tablename__ = "ledgers"

    id = Column(Integer, primary_key=True, index=True)
    name = Column(String, nullable=False, default="Default")
    is_default = Column(Boolean, nullable=False, default=False, server_default="0")
    # First month (1-12) of this ledger's budget year — 1 = Jan-Dec, 7 = Jul-Jun.
    budget_year_start_month = Column(Integer, nullable=False, default=1)
    # "manual" | "plaid": whether this ledger's cash/expense accounts are hand-entered or Plaid-synced. A ledger-wide
    # choice (it decides which accounts count and whether manual entry is allowed on linked ones), so every member
    # sees the same thing. Was a per-user setting before v0.10.2.
    expense_mode = Column(String, nullable=False, default="manual", server_default="manual")
    # The bucket (e.g. "Travel") that trip spend is deducted from — see
    # services/trip_bucket_service.py. NULL = no link.
    # use_alter: buckets belong to a ledger (buckets.ledger_id) AND a ledger links one bucket — a real FK
    # cycle, so this side is marked as the one to add after both tables exist.
    trip_bucket_id = Column(
        Integer, ForeignKey("buckets.id", ondelete="SET NULL", use_alter=True, name="fk_ledgers_trip_bucket"),
        nullable=True,
    )
    # Plaid keys used for NEW bank links in this ledger. NULL = the env keys
    # (docker compose), which only the default ledger may use.
    plaid_credential_id = Column(Integer, ForeignKey("plaid_credentials.id", ondelete="SET NULL"), nullable=True)
    created_at = Column(DateTime, server_default=func.now())


class LedgerMemberModel(Base):
    """A user's membership of a ledger. A user may be in several (switching
    between them in the app) or none (they see a "contact your admin" screen
    and can send a join request)."""

    __tablename__ = "ledger_members"

    id = Column(Integer, primary_key=True, index=True)
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    created_at = Column(DateTime, server_default=func.now())

    __table_args__ = (
        UniqueConstraint("ledger_id", "user_id", name="uq_ledger_member"),
    )


class LedgerJoinRequestModel(Base):
    """A user's request to be added to a ledger, awaiting the admin.
    status: pending | approved | denied. Only one pending request per
    (ledger, user)."""

    __tablename__ = "ledger_join_requests"

    id = Column(Integer, primary_key=True, index=True)
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    status = Column(String, nullable=False, default="pending")
    created_at = Column(DateTime, server_default=func.now())
    resolved_at = Column(DateTime, nullable=True)


class TripBucketDeductionModel(Base):
    """What has currently been deducted from a ledger's linked bucket for one
    trip transaction — the record `trip_bucket_service.reconcile` diffs the
    desired deductions against, so an edit/delete/un-tag of a trip
    transaction refunds exactly what was taken.

    transaction_id and bucket_id are deliberately PLAIN integers, not
    foreign keys: a cascading delete would silently remove this record when
    the transaction is deleted, and with it the only evidence that money
    needs to go back into the bucket. reconcile treats a row whose
    transaction no longer exists as "refund it".
    """

    __tablename__ = "trip_bucket_deductions"

    id = Column(Integer, primary_key=True, index=True)
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    transaction_id = Column(Integer, nullable=False, unique=True, index=True)
    bucket_id = Column(Integer, nullable=False)
    amount = Column(Float, nullable=False)  # positive: what was taken out of the bucket
