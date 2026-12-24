"""v0.12.0: Money Map. Paycheck details on income sources, shared expenses and the repayments that match them

Additive only; nothing existing changes meaning:
  - income_sources: gross_pay, tax_withheld, pretax_savings (all per paycheck, all optional). Empty means "no breakdown", exactly as before.
  - transactions: is_shared, others_share, share_written_off. Every existing row is not shared.
  - expense_repayments: which part of which credit (a Venmo/Zelle payment received) repays which shared expense.

Revision ID: e1f2a3b4c5d6
Revises: d9e0f1a2b3c4
"""
import sqlalchemy as sa
from alembic import op

revision = "e1f2a3b4c5d6"
down_revision = "d9e0f1a2b3c4"
branch_labels = None
depends_on = None


def upgrade() -> None:
    with op.batch_alter_table("income_sources") as batch:
        batch.add_column(sa.Column("gross_pay", sa.Float(), nullable=True))
        batch.add_column(sa.Column("tax_withheld", sa.Float(), nullable=True))
        batch.add_column(sa.Column("pretax_savings", sa.Float(), nullable=True))
    with op.batch_alter_table("transactions") as batch:
        batch.add_column(sa.Column("is_shared", sa.Boolean(), nullable=False, server_default=sa.false()))
        batch.add_column(sa.Column("others_share", sa.Float(), nullable=True))
        batch.add_column(sa.Column("share_written_off", sa.Boolean(), nullable=False, server_default=sa.false()))
    op.create_table(
        "expense_repayments",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("ledger_id", sa.Integer(), sa.ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False),
        sa.Column("expense_id", sa.Integer(), sa.ForeignKey("transactions.id", ondelete="CASCADE"), nullable=False),
        sa.Column("credit_id", sa.Integer(), sa.ForeignKey("transactions.id", ondelete="CASCADE"), nullable=False),
        sa.Column("amount", sa.Float(), nullable=False),
        sa.Column("created_at", sa.DateTime(), server_default=sa.func.now()),
        sa.UniqueConstraint("expense_id", "credit_id", name="uq_repayment_expense_credit"),
    )
    op.create_index("ix_expense_repayments_ledger_id", "expense_repayments", ["ledger_id"])
    op.create_index("ix_expense_repayments_expense_id", "expense_repayments", ["expense_id"])
    op.create_index("ix_expense_repayments_credit_id", "expense_repayments", ["credit_id"])


def downgrade() -> None:
    op.drop_index("ix_expense_repayments_credit_id", table_name="expense_repayments")
    op.drop_index("ix_expense_repayments_expense_id", table_name="expense_repayments")
    op.drop_index("ix_expense_repayments_ledger_id", table_name="expense_repayments")
    op.drop_table("expense_repayments")
    with op.batch_alter_table("transactions") as batch:
        batch.drop_column("share_written_off")
        batch.drop_column("others_share")
        batch.drop_column("is_shared")
    with op.batch_alter_table("income_sources") as batch:
        batch.drop_column("pretax_savings")
        batch.drop_column("tax_withheld")
        batch.drop_column("gross_pay")
