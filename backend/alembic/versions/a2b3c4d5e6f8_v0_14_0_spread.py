"""v0.14.0: spread an expense over the months it covers

expense_spreads: which expense is shown as an equal monthly share, from which month, for how many months. The transaction itself
and the account balance are untouched; only the reports read this table.

Revision ID: a2b3c4d5e6f8
Revises: f1a2b3c4d5e7
"""
import sqlalchemy as sa
from alembic import op

revision = "a2b3c4d5e6f8"
down_revision = "f1a2b3c4d5e7"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "expense_spreads",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("ledger_id", sa.Integer(), sa.ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False),
        sa.Column("transaction_id", sa.Integer(), sa.ForeignKey("transactions.id", ondelete="CASCADE"), nullable=False),
        sa.Column("start_month", sa.Date(), nullable=False),
        sa.Column("months", sa.Integer(), nullable=False),
        sa.Column("created_at", sa.DateTime(), server_default=sa.func.now()),
        sa.UniqueConstraint("transaction_id", name="uq_spread_transaction"),
    )
    op.create_index("ix_expense_spreads_ledger_id", "expense_spreads", ["ledger_id"])
    op.create_index("ix_expense_spreads_transaction_id", "expense_spreads", ["transaction_id"])


def downgrade() -> None:
    op.drop_index("ix_expense_spreads_transaction_id", table_name="expense_spreads")
    op.drop_index("ix_expense_spreads_ledger_id", table_name="expense_spreads")
    op.drop_table("expense_spreads")
