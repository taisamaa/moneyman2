"""v0.13.1: the Carefree fund

  - carefree_funds: one per ledger (a monthly top-up, started on the 1st of a month)
  - carefree_rates: the top-up amount from a month onwards (changing it adds a row; past months keep theirs)
  - transactions.carefree_fund_id: the optional tag; SET NULL when the fund is deleted

Revision ID: b7c8d9e0f1a3
Revises: f2a3b4c5d6e7
"""
import sqlalchemy as sa
from alembic import op

revision = "b7c8d9e0f1a3"
down_revision = "f2a3b4c5d6e7"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "carefree_funds",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("ledger_id", sa.Integer(), sa.ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, unique=True),
        sa.Column("user_id", sa.Integer(), sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
        sa.Column("name", sa.String(), nullable=False),
        sa.Column("started_on", sa.Date(), nullable=False),
        sa.Column("created_at", sa.DateTime(), server_default=sa.func.now()),
    )
    op.create_index("ix_carefree_funds_id", "carefree_funds", ["id"])
    op.create_index("ix_carefree_funds_user_id", "carefree_funds", ["user_id"])
    op.create_table(
        "carefree_rates",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("fund_id", sa.Integer(), sa.ForeignKey("carefree_funds.id", ondelete="CASCADE"), nullable=False),
        sa.Column("effective_from", sa.Date(), nullable=False),
        sa.Column("amount", sa.Float(), nullable=False),
        sa.UniqueConstraint("fund_id", "effective_from", name="uq_carefree_rate_month"),
    )
    op.create_index("ix_carefree_rates_id", "carefree_rates", ["id"])
    op.create_index("ix_carefree_rates_fund_id", "carefree_rates", ["fund_id"])
    with op.batch_alter_table("transactions") as batch:
        batch.add_column(sa.Column("carefree_fund_id", sa.Integer(), nullable=True))
        batch.create_foreign_key("fk_transactions_carefree_fund", "carefree_funds", ["carefree_fund_id"], ["id"], ondelete="SET NULL")
        batch.create_index("ix_transactions_carefree_fund_id", ["carefree_fund_id"])


def downgrade() -> None:
    with op.batch_alter_table("transactions") as batch:
        batch.drop_index("ix_transactions_carefree_fund_id")
        batch.drop_constraint("fk_transactions_carefree_fund", type_="foreignkey")
        batch.drop_column("carefree_fund_id")
    op.drop_table("carefree_rates")
    op.drop_table("carefree_funds")
