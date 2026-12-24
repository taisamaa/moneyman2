"""v0.10.3: rename rules (description_rules) and transactions.original_description

Revision ID: e7f8a9b0c1d2
Revises: d6e7f8a9b0c1
"""
import sqlalchemy as sa
from alembic import op

revision = "e7f8a9b0c1d2"
down_revision = "d6e7f8a9b0c1"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "description_rules",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("user_id", sa.Integer(), sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
        sa.Column("ledger_id", sa.Integer(), sa.ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False),
        sa.Column("match_text", sa.String(), nullable=False),
        sa.Column("new_name", sa.String(), nullable=False),
        sa.Column("category_id", sa.Integer(), sa.ForeignKey("categories.id", ondelete="SET NULL"), nullable=True),
        sa.Column("created_at", sa.DateTime(), server_default=sa.func.now()),
    )
    op.create_index("ix_description_rules_id", "description_rules", ["id"])
    op.create_index("ix_description_rules_user_id", "description_rules", ["user_id"])
    op.create_index("ix_description_rules_ledger_id", "description_rules", ["ledger_id"])
    with op.batch_alter_table("transactions") as batch:
        batch.add_column(sa.Column("original_description", sa.String(), nullable=True))


def downgrade() -> None:
    # Put the bank's original wording back before the column that remembers it goes away.
    op.get_bind().execute(sa.text(
        "UPDATE transactions SET description = original_description WHERE original_description IS NOT NULL"
    ))
    with op.batch_alter_table("transactions") as batch:
        batch.drop_column("original_description")
    op.drop_index("ix_description_rules_ledger_id", table_name="description_rules")
    op.drop_index("ix_description_rules_user_id", table_name="description_rules")
    op.drop_index("ix_description_rules_id", table_name="description_rules")
    op.drop_table("description_rules")
