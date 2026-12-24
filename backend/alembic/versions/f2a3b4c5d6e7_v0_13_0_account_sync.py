"""v0.13.0: syncing is chosen per account, not per ledger

  - accounts.sync_enabled (default true): a bank-linked account can be switched to "by hand" and back. Nothing syncs into one that is off.
  - accounts.sync_paused_at: the day it was switched off, so resuming knows how far back to ask the bank.

The ledger-wide Manual/Auto switch (ledgers.expense_mode) is retired but its column is kept (never dropped). To keep what members
saw: a ledger that was in Manual mode had its linked expense accounts hidden and not in use, so those accounts start switched to
"by hand" (nothing changes until the member turns one on); a ledger in Automated mode keeps every linked account syncing.
Investment accounts were never gated by the switch and keep syncing.

Revision ID: f2a3b4c5d6e7
Revises: e1f2a3b4c5d6
"""
import sqlalchemy as sa
from alembic import op

revision = "f2a3b4c5d6e7"
down_revision = "e1f2a3b4c5d6"
branch_labels = None
depends_on = None


def upgrade() -> None:
    with op.batch_alter_table("accounts") as batch:
        batch.add_column(sa.Column("sync_enabled", sa.Boolean(), nullable=False, server_default=sa.true()))
        batch.add_column(sa.Column("sync_paused_at", sa.Date(), nullable=True))
    # Manual-mode ledgers: their linked expense accounts were not in use, so they start by hand.
    op.execute(
        """
        UPDATE accounts
           SET sync_enabled = 0, sync_paused_at = date('now')
         WHERE plaid_account_id IS NOT NULL
           AND COALESCE(is_investment, 0) = 0
           AND ledger_id IN (SELECT id FROM ledgers WHERE expense_mode = 'manual')
           AND (plaid_item_id IS NULL OR plaid_item_id IN (SELECT id FROM plaid_items WHERE COALESCE(purpose, 'expenses') = 'expenses'))
        """
    )


def downgrade() -> None:
    with op.batch_alter_table("accounts") as batch:
        batch.drop_column("sync_paused_at")
        batch.drop_column("sync_enabled")
