from sqlalchemy import Column, DateTime, ForeignKey, Integer, String, UniqueConstraint
from sqlalchemy.sql import func

from core.database import Base


class PlaidCategoryMapModel(Base):
    """One user's choice of which of THEIR OWN categories a Plaid category
    (e.g. FOOD_AND_DRINK_RESTAURANT) should land in.

    Users name their categories however they like ("Outside Food", "Doordash
    Food"), so Plaid's categories can't be matched to them by name — the user
    says once, per Plaid category, where it goes (see the "Auto-categorize"
    screen), and every future synced transaction with that Plaid category is
    filed there automatically. Checked in core.categorize after the merchant
    rules (which are more specific, and include every correction the user has
    made) and before the built-in name-based defaults.

    `plaid_key` is a Plaid `detailed` code (FOOD_AND_DRINK_RESTAURANT) or a
    `primary` one (FOOD_AND_DRINK); detailed wins when both are mapped.
    """

    __tablename__ = "plaid_category_map"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    # The LEDGER owns this row (all access is by ledger membership); user_id above is just the creator.
    ledger_id = Column(Integer, ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, index=True)
    kind = Column(String, nullable=False)  # "expense" | "income"
    plaid_key = Column(String, nullable=False)
    category_id = Column(Integer, ForeignKey("categories.id", ondelete="CASCADE"), nullable=False)
    created_at = Column(DateTime, server_default=func.now())

    __table_args__ = (
        UniqueConstraint("ledger_id", "kind", "plaid_key", name="uq_plaid_category_map"),
    )
