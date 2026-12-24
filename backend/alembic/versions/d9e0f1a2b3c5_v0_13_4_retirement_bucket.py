"""v0.13.4: retirement buckets that total up the accounts linked to them

buckets.kind ("standard" for everything that exists today, or "retirement") and bucket_account_links (which accounts a retirement bucket
totals, and optionally how much of each it counts). Existing buckets are untouched.

Revision ID: d9e0f1a2b3c5
Revises: c8d9e0f1a2b4
"""
import sqlalchemy as sa
from alembic import op

revision = "d9e0f1a2b3c5"
down_revision = "c8d9e0f1a2b4"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.add_column("buckets", sa.Column("kind", sa.String(), nullable=False, server_default="standard"))
    op.create_table(
        "bucket_account_links",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("bucket_id", sa.Integer(), sa.ForeignKey("buckets.id", ondelete="CASCADE"), nullable=False),
        sa.Column("account_id", sa.Integer(), sa.ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False),
        sa.Column("counted_amount", sa.Float(), nullable=True),
        sa.UniqueConstraint("bucket_id", "account_id", name="uq_bucket_link_account"),
    )
    op.create_index("ix_bucket_account_links_id", "bucket_account_links", ["id"])
    op.create_index("ix_bucket_account_links_bucket_id", "bucket_account_links", ["bucket_id"])
    op.create_index("ix_bucket_account_links_account_id", "bucket_account_links", ["account_id"])


def downgrade() -> None:
    op.drop_table("bucket_account_links")
    with op.batch_alter_table("buckets") as b:
        b.drop_column("kind")
