from sqlalchemy import Boolean, Column, Integer, String, Float, Date, DateTime, ForeignKey, UniqueConstraint
from sqlalchemy.sql import func
from sqlalchemy.orm import relationship

from core.database import Base


class TransactionModel(Base):
    """A single ledger line: an expense, income, credit, or billpay entry.

    `kind` ("expense" | "income" | "credit" | "billpay") is inferred from the
    amount's sign at parse/entry time (negative -> expense, positive ->
    income), with a self-payment pattern check (see expense_import_service.
    BILLPAY_PATTERNS — e.g. a credit-card autopay debit from checking, or
    the matching payment-received credit on the card itself) taking priority
    over the sign. `billpay` is still a real dollar movement (it's still
    saved and still reduces a liability account's balance) — it just never
    appears anywhere in the app (no spend, no income, not in the visible
    transaction list). `credit` (an unmatched credit-card credit — a
    marketplace credit/refund/adjustment) IS shown, just kept out of the
    Income total since it isn't earnings. Always user-overridable afterwards
    (e.g. a positive refund isn't income). `external_id` is a hash of
    date+amount+description used to de-dup re-imports of the same statement;
    it's NULL for manual entries, which are never deduped against anything.
    """

    __tablename__ = "transactions"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    account_id = Column(Integer, ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False, index=True)
    # The day the purchase was made. For a bank-synced line that is Plaid's `authorized_date` when the bank sends one (else the posted date).
    date = Column(Date, nullable=False)
    # The day a bank-synced charge settled (what the card statement shows); NULL while pending, and for hand-typed or imported lines.
    posted_date = Column(Date, nullable=True)
    description = Column(String, nullable=False)
    # What the bank sent, kept when a rename rule (or an edit) changes `description`. Classification and rename rules
    # match on this; NULL means `description` is still the original.
    original_description = Column(String, nullable=True)
    amount = Column(Float, nullable=False)
    kind = Column(String, nullable=False)  # "expense" | "income"
    category_id = Column(Integer, ForeignKey("categories.id", ondelete="SET NULL"), nullable=True, index=True)
    merchant_normalized = Column(String, nullable=True, index=True)
    source = Column(String, nullable=False)  # pdf_<bank> | csv | ofx | manual | plaid
    # For source='plaid', this is Plaid's own transaction_id directly (already
    # globally unique — no hashing needed, unlike the statement-import hash
    # used for pdf/csv/ofx rows below).
    external_id = Column(String, nullable=True)
    raw_mcc = Column(String, nullable=True)
    # Populated only for source='plaid' (Plaid's transaction `location` object
    # — city/region). Manual entries and statement imports have no structured
    # location data, so these stay NULL for them; trip location-matching
    # (services/trip_service.py) falls back to a substring match against
    # `description` in that case.
    # Plaid's own classification of the transaction (personal_finance_category
    # primary / detailed, e.g. FOOD_AND_DRINK / FOOD_AND_DRINK_RESTAURANT), kept
    # so it can be re-mapped to the user's categories without re-fetching from
    # Plaid. NULL for non-Plaid transactions, and for Plaid ones synced before
    # this was stored (a "Re-categorize" re-sync fills it in).
    plaid_category_primary = Column(String, nullable=True)
    plaid_category_detailed = Column(String, nullable=True, index=True)
    location_city = Column(String, nullable=True)
    location_region = Column(String, nullable=True)
    created_at = Column(DateTime, server_default=func.now())
    # SET NULL (not CASCADE): deleting a trip keeps transaction history,
    # same rationale as category_id above. Freely reassignable afterward via
    # expense_service.update_transaction (trip_id / clear_trip).
    trip_id = Column(Integer, ForeignKey("trips.id", ondelete="SET NULL"), nullable=True, index=True)
    # Shared expenses (v0.12.0): an expense others will pay part of back. `others_share` is what they owe (optional); repayments
    # are matched to it through `expense_repayments`. A member can give up on a share (`share_written_off`), which stops it
    # counting as money fronted for others.
    is_shared = Column(Boolean, nullable=False, default=False, server_default="0")
    others_share = Column(Float, nullable=True)
    share_written_off = Column(Boolean, nullable=False, default=False, server_default="0")

    account = relationship("AccountModel")
    category = relationship("CategoryModel")
    # The Carefree fund this expense is taken out of (v0.13.1); NULL when untagged. Deleting the fund clears the tag.
    carefree_fund_id = Column(Integer, ForeignKey("carefree_funds.id", ondelete="SET NULL"), nullable=True, index=True)
    carefree_fund = relationship("CarefreeFundModel")
    trip = relationship("TripModel")

    __table_args__ = (
        UniqueConstraint("account_id", "external_id", name="uq_transaction_dedup"),
    )
