"""v0.16.0: money added to a Carefree fund from an income stream, and the fund's "from month" for the budget

carefree_additions: one row per amount set aside for a fund from an income stream in a month.
carefree_funds.budget_from: the month (a 1st) from which the fund counts in the monthly budget. A fund that already exists gets the
month of this upgrade, so earlier months keep their figures; funds made later get their start month from the app.

Revision ID: d7e8f9a0b1c2
Revises: b3c4d5e6f7a9
"""
from datetime import date

import sqlalchemy as sa
from alembic import op

revision = "d7e8f9a0b1c2"
down_revision = "b3c4d5e6f7a9"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("carefree_funds", sa.Column("budget_from", sa.Date(), nullable=True))
    first = date.today().replace(day=1)
    funds = sa.table("carefree_funds", sa.column("started_on", sa.Date()), sa.column("budget_from", sa.Date()))
    # the later of the fund's own start and this month (a fund that starts next month counts from then)
    op.execute(funds.update().values(budget_from=sa.case((funds.c.started_on > first, funds.c.started_on), else_=first)))
    op.create_table(
        "carefree_additions",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("ledger_id", sa.Integer(), sa.ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False),
        sa.Column("fund_id", sa.Integer(), sa.ForeignKey("carefree_funds.id", ondelete="CASCADE"), nullable=False),
        sa.Column("user_id", sa.Integer(), sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
        sa.Column("income_source_id", sa.Integer(), sa.ForeignKey("income_sources.id", ondelete="SET NULL"), nullable=True),
        sa.Column("income_category_id", sa.Integer(), sa.ForeignKey("categories.id", ondelete="SET NULL"), nullable=True),
        sa.Column("source_name", sa.String(), nullable=False),
        sa.Column("month", sa.Date(), nullable=False),
        sa.Column("amount", sa.Float(), nullable=False),
        sa.Column("percent", sa.Float(), nullable=True),
        sa.Column("note", sa.String(), nullable=True),
        sa.Column("created_at", sa.DateTime(), server_default=sa.func.now()),
    )
    op.create_index("ix_carefree_additions_ledger_id", "carefree_additions", ["ledger_id"])
    op.create_index("ix_carefree_additions_fund_id", "carefree_additions", ["fund_id"])
    op.create_index("ix_carefree_additions_income_source_id", "carefree_additions", ["income_source_id"])
    op.create_index("ix_carefree_additions_income_category_id", "carefree_additions", ["income_category_id"])


def downgrade() -> None:
    op.drop_index("ix_carefree_additions_income_category_id", table_name="carefree_additions")
    op.drop_index("ix_carefree_additions_income_source_id", table_name="carefree_additions")
    op.drop_index("ix_carefree_additions_fund_id", table_name="carefree_additions")
    op.drop_index("ix_carefree_additions_ledger_id", table_name="carefree_additions")
    op.drop_table("carefree_additions")
    with op.batch_alter_table("carefree_funds") as batch:
        batch.drop_column("budget_from")
