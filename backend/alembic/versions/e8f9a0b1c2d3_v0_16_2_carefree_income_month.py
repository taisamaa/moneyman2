"""v0.16.2: money added to a Carefree fund can be taken from an earlier month's income

carefree_additions.income_month: the month (a 1st) whose income an addition was taken from. `month` stays the month whose budget it is an
expense in (the month it was added). NULL, which is every row made before this, means the same month as `month`.

Revision ID: e8f9a0b1c2d3
Revises: d7e8f9a0b1c2
"""
import sqlalchemy as sa
from alembic import op

revision = "e8f9a0b1c2d3"
down_revision = "d7e8f9a0b1c2"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("carefree_additions", sa.Column("income_month", sa.Date(), nullable=True))


def downgrade() -> None:
    # An addition taken from an earlier month's income would, without the column, look as if it was taken from the month it was added in:
    # that could overdraw a stream that month, so put it back to the month it was taken from (its budget month goes with it).
    additions = sa.table("carefree_additions", sa.column("month", sa.Date()), sa.column("income_month", sa.Date()))
    op.execute(additions.update().where(additions.c.income_month.isnot(None)).values(month=additions.c.income_month))
    with op.batch_alter_table("carefree_additions") as batch:
        batch.drop_column("income_month")
