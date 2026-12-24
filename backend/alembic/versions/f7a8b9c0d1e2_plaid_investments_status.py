"""plaid investments sync state on plaid_items

Purely additive (three nullable columns) so it can't fail on existing data.

Revision ID: f7a8b9c0d1e2
Revises: e5f6a7b8c9d1
Create Date: 2026-09-19 00:00:00.000000

"""
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = 'f7a8b9c0d1e2'
down_revision: Union[str, Sequence[str], None] = 'e5f6a7b8c9d1'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.add_column('plaid_items', sa.Column('investments_status', sa.String(), nullable=True))
    op.add_column('plaid_items', sa.Column('investments_error', sa.String(), nullable=True))
    op.add_column('plaid_items', sa.Column('last_investments_sync_at', sa.DateTime(), nullable=True))


def downgrade() -> None:
    with op.batch_alter_table('plaid_items') as batch:
        batch.drop_column('last_investments_sync_at')
        batch.drop_column('investments_error')
        batch.drop_column('investments_status')
