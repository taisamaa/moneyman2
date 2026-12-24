"""v0.13.3: a ledger can have several Carefree funds

carefree_funds.ledger_id was UNIQUE (one fund per ledger). It is now a plain indexed column; how many funds a member may make is a
server setting (CAREFREE_MAX_FUNDS_PER_USER), not a schema rule. Existing funds and their tags are untouched.

Revision ID: c8d9e0f1a2b4
Revises: b7c8d9e0f1a3
"""
import sqlalchemy as sa
from alembic import op

revision = "c8d9e0f1a2b4"
down_revision = "b7c8d9e0f1a3"
branch_labels = None
depends_on = None


def _table(unique_ledger: bool) -> sa.Table:
    md = sa.MetaData()
    return sa.Table(
        "carefree_funds", md,
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("ledger_id", sa.Integer(), sa.ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, unique=unique_ledger),
        sa.Column("user_id", sa.Integer(), sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
        sa.Column("name", sa.String(), nullable=False),
        sa.Column("started_on", sa.Date(), nullable=False),
        sa.Column("created_at", sa.DateTime(), server_default=sa.func.now()),
    )


def upgrade() -> None:
    # recreate the table from the new shape (no UNIQUE on ledger_id); SQLite cannot drop an unnamed constraint any other way
    with op.batch_alter_table("carefree_funds", copy_from=_table(False), recreate="always"):
        pass
    op.create_index("ix_carefree_funds_ledger_id", "carefree_funds", ["ledger_id"])


def downgrade() -> None:
    op.drop_index("ix_carefree_funds_ledger_id", table_name="carefree_funds")
    # Back to one fund per ledger: keep the oldest of each ledger's funds (its tags move to it) and drop the rest.
    op.execute(
        """
        UPDATE transactions SET carefree_fund_id = (
            SELECT MIN(f2.id) FROM carefree_funds f1 JOIN carefree_funds f2 ON f2.ledger_id = f1.ledger_id
             WHERE f1.id = transactions.carefree_fund_id)
         WHERE carefree_fund_id IS NOT NULL
        """
    )
    op.execute("DELETE FROM carefree_funds WHERE id NOT IN (SELECT MIN(id) FROM carefree_funds GROUP BY ledger_id)")
    with op.batch_alter_table("carefree_funds", copy_from=_table(True), recreate="always"):
        pass
