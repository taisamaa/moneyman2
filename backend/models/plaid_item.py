from sqlalchemy import Column, ForeignKey, Integer, String, DateTime, UniqueConstraint
from sqlalchemy.sql import func

from core.database import Base


class PlaidItemModel(Base):
    """One linked bank login (a Plaid "Item"). One Item can cover several
    real accounts (e.g. a Chase login exposing checking + two cards) —
    see AccountModel.plaid_item_id for the per-account link.

    Disconnecting an Item (see routers/plaid_router.py) does NOT delete this
    row or its linked accounts/transactions — it's marked 'disconnected' and
    its access token is cleared, but history is kept read-only. This is why
    `access_token_encrypted` is nullable: it's cleared, not the row removed.
    """

    __tablename__ = "plaid_items"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    # The LEDGER owns this row (all access is by ledger membership); user_id above is just the creator.
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    # Which Plaid credential set created this Item (NULL = the instance/env keys). A Plaid Item only works with the
    # client_id that created it, so this sticks even if the ledger later points at different keys.
    credential_id = Column(Integer, ForeignKey("plaid_credentials.id", ondelete="SET NULL"), nullable=True)
    item_id = Column(String, unique=True, nullable=False, index=True)
    access_token_encrypted = Column(String, nullable=True)
    institution_id = Column(String, nullable=True)
    institution_name = Column(String, nullable=True)
    # /transactions/sync pagination cursor. NULL = never successfully synced.
    # Only advanced after a full sync run completes (see plaid_sync_service),
    # so a crash mid-pagination re-fetches from the last known-good point
    # rather than silently skipping unprocessed pages.
    cursor = Column(String, nullable=True)
    # active | error | disconnected
    status = Column(String, nullable=False, default="active")
    last_sync_at = Column(DateTime, nullable=True)
    last_error = Column(String, nullable=True)
    # Investments (holdings) sync state — tracked separately from `status`
    # above so a holdings failure/lack of consent never marks the whole Item
    # "error" and never blocks its transaction sync. NULL = not attempted yet.
    #   ok            holdings synced
    #   needs_consent Item was linked before the investments product was
    #                 requested — re-consent via Link update mode
    #   unsupported   institution/account has no investments data
    #   error         transient failure (retried next sync)
    # What this Item is FOR, chosen when the user connects it: "expenses"
    # (checking/cards — transactions sync, drives the Expenses tab) or
    # "investments" (brokerage/401k/IRA — holdings + investment transactions,
    # drives the Invest tab). Fixed at link time because the two need
    # different Plaid products and follow independent manual/auto toggles.
    purpose = Column(String, nullable=False, default="expenses", server_default="expenses")
    investments_status = Column(String, nullable=True)
    investments_error = Column(String, nullable=True)
    last_investments_sync_at = Column(DateTime, nullable=True)
    # Connection health (v0.11.1), kept apart from `status` above, which older code and the app still read. See
    # core/plaid_errors.py for the states and services/plaid_health_service.py for how they move.
    #   healthy | delayed | needs_login | expiring | revoked | config   (a removed bank is `status = disconnected`)
    health = Column(String, nullable=False, default="healthy", server_default="healthy")
    error_code = Column(String, nullable=True)        # Plaid's error_code (or NETWORK / TIMEOUT / UNKNOWN) of the latest failure
    failure_count = Column(Integer, nullable=False, default=0, server_default="0")  # consecutive failures; drives the backoff
    first_failed_at = Column(DateTime, nullable=True)  # start of the current run of failures (UTC)
    last_success_at = Column(DateTime, nullable=True)  # last time Plaid answered this bank successfully (UTC)
    next_retry_at = Column(DateTime, nullable=True)    # earliest time the server tries (or checks) this bank again; NULL = nothing scheduled
    last_checked_at = Column(DateTime, nullable=True)  # last `item/get` look at the bank's own state (UTC)
    consent_expires_at = Column(DateTime, nullable=True)  # when the bank's access to this login ends, if the bank says (UTC)
    created_at = Column(DateTime, server_default=func.now())
    updated_at = Column(DateTime, server_default=func.now(), onupdate=func.now())


class PlaidItemEventModel(Base):
    """One line in a bank's "what happened" timeline: a failure, a recovery, a repair, a re-link. Only changes are recorded, never every
    successful sync, and each bank keeps its latest 50 (see plaid_health_service._trim)."""

    __tablename__ = "plaid_item_events"

    id = Column(Integer, primary_key=True, index=True)
    item_id = Column(Integer, ForeignKey("plaid_items.id", ondelete="CASCADE"), nullable=False, index=True)
    created_at = Column(DateTime, server_default=func.now(), nullable=False)
    kind = Column(String, nullable=False)   # failed | recovered | repaired | probe_failed | expiring | relinked | retry_now
    code = Column(String, nullable=True)
    message = Column(String, nullable=True)


class PlaidExcludedTransactionModel(Base):
    """A Plaid transaction the user explicitly deleted — excluded permanently
    so a future sync never re-inserts it, even if Plaid re-reports it (e.g.
    a pending->posted 'modified' event). Mirrors IgnoreRuleModel's role for
    statement imports, but keyed on Plaid's own transaction_id rather than a
    description pattern, since a Plaid transaction has a stable real id.
    """

    __tablename__ = "plaid_excluded_transactions"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    account_id = Column(Integer, nullable=False, index=True)
    plaid_transaction_id = Column(String, nullable=False, index=True)
    created_at = Column(DateTime, server_default=func.now())

    __table_args__ = (
        UniqueConstraint("account_id", "plaid_transaction_id", name="uq_plaid_excluded_txn"),
    )
