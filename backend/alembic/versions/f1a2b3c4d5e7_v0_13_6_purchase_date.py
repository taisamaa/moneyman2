"""v0.13.6: the date of purchase for bank-synced transactions

transactions.posted_date keeps the day a charge settled; transactions.date now holds the day it was made (Plaid's authorized_date when
the bank sends one). Plaid only resends a transaction when it changes, so each expense bank's cursor is cleared once: the next sync
re-reads its history and the sync corrects the date of lines already stored (never one the member changed by hand). That is the same safe
re-read the "Re-categorize" action does; nothing is duplicated, and lines the member deleted stay deleted.

Revision ID: f1a2b3c4d5e7
Revises: e0f1a2b3c4d6
"""
import sqlalchemy as sa
from alembic import op

revision = "f1a2b3c4d5e7"
down_revision = "e0f1a2b3c4d6"
branch_labels = None
depends_on = None


def upgrade() -> None:
    with op.batch_alter_table("transactions") as batch:
        batch.add_column(sa.Column("posted_date", sa.Date(), nullable=True))
    op.execute("UPDATE plaid_items SET cursor = NULL WHERE purpose = 'expenses' AND cursor IS NOT NULL")


def downgrade() -> None:
    with op.batch_alter_table("transactions") as batch:
        batch.drop_column("posted_date")
