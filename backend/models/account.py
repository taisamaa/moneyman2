import sqlalchemy as sa
from sqlalchemy import Column, Integer, String, Float, Boolean, Date, ForeignKey, UniqueConstraint

from core.database import Base


class AccountModel(Base):
    __tablename__ = "accounts"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    # The LEDGER owns this row (all access is by ledger membership); user_id above is just the creator.
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    # Unique per-user, not globally (see UniqueConstraint below) — two users
    # sharing one backend can both name an account "Checking".
    name = Column(String, nullable=False)
    type = Column(String, nullable=False)  # 401k, HYSA, Stocks, Roth IRA, Checking Acc
    balance = Column(Float, default=0.0)
    # When True this account is tracked as an investment: its `balance` is a
    # *derived* current value (sum of holding market values), and cost basis /
    # gains / capital-gains come from its holdings and lots rather than a plain
    # cash balance. Nullable + default False so existing (cash) accounts are
    # unaffected — see the additive investment-tracking migration.
    is_investment = Column(Boolean, nullable=True, default=False)
    # For an investment account, controls where `balance` comes from:
    #   False  → balance is the total the user maintains by hand (monthly entry);
    #            holdings are tracked alongside for invested/gain, but a price
    #            refresh does NOT overwrite the balance. This is the state while
    #            the user is still itemizing the account.
    #   True   → "fully itemized": balance is derived from the holdings' live
    #            value (a price refresh overwrites it), the original behavior.
    # Nullable + default False so existing accounts keep their manual totals.
    lot_driven = Column(Boolean, nullable=True, default=False)
    # A liability (credit card, ...): `balance` is what's OWED, not held, so
    # net worth must subtract it rather than add it. For a liability account,
    # `balance` is *derived* (opening_balance minus the running sum of its own
    # transactions — see services.account_service.recompute_liability_balance),
    # recomputed after every manual entry or statement import, the same
    # "derived vs. manual" split already used for lot_driven investment
    # accounts. Nullable + default False so existing (asset) accounts are
    # unaffected.
    is_liability = Column(Boolean, nullable=True, default=False)
    # The liability's balance before this app started tracking its
    # transactions (e.g. what was already owed on the card when it was
    # added). Only meaningful when is_liability is True.
    opening_balance = Column(Float, nullable=True, default=0.0)
    # A Plaid-synced expense account: exists purely to hold transactions
    # pulled from a linked bank, and must be excluded ENTIRELY from net
    # worth and the Ledger's Accounts tab (not subtracted like a liability —
    # fully invisible to that system). Deliberately a separate flag from
    # is_liability, which means something different (derived, subtracted
    # balance) — see plaid_item_id below for the same distinction at the
    # data-source level. Nullable + default False so existing accounts are
    # unaffected.
    is_plaid_linked = Column(Boolean, nullable=True, default=False)
    # Which linked bank login (PlaidItemModel) this account came from. Kept
    # even after that Item is disconnected (ondelete="SET NULL", not
    # CASCADE) — disconnecting a bank must not delete transaction history,
    # only stop new syncing (see routers/plaid_router.py).
    plaid_item_id = Column(Integer, ForeignKey("plaid_items.id", ondelete="SET NULL"), nullable=True, index=True)
    # Plaid's own account_id — the identity this account's transactions sync
    # against. Unique since each Plaid account maps to exactly one local row.
    plaid_account_id = Column(String, nullable=True, unique=True)
    # True from the moment a NEW bank link takes over this account (see plaid_service.commit_accounts, `adopt`) until that link's
    # first full sync has matched the transactions the account already had, so re-linking a bank never duplicates its history.
    plaid_adopt_dedup = Column(Boolean, nullable=False, default=False, server_default=sa.false())

    # v0.13.0: syncing is chosen per account. A linked account can be switched to "by hand" (sync_enabled False): nothing syncs into it
    # and it can be edited like any hand-kept account, until it is switched back (see services/account_sync_service.py). Only
    # meaningful when plaid_account_id is set.
    sync_enabled = Column(Boolean, nullable=False, default=True, server_default=sa.true())
    # The day syncing was switched off, so resuming knows how far back to ask the bank. Cleared on resume.
    sync_paused_at = Column(Date, nullable=True)

    @property
    def is_actively_synced(self) -> bool:
        """Plaid is feeding this account right now: it is linked AND not switched to by-hand. This, not plaid_account_id, decides whether the
        app may edit it (name, balance, holdings, transactions, imports)."""
        return self.plaid_account_id is not None and self.sync_enabled is not False

    @property
    def is_plaid_synced(self) -> bool:
        """Plaid owns this account's name/balance/holdings (expense OR
        investment). Distinct from is_plaid_linked, see comment there."""
        return self.plaid_account_id is not None

    __table_args__ = (
        UniqueConstraint("ledger_id", "name", name="uq_account_ledger_name"),
    )
