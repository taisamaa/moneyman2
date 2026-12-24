"""store Plaid's category on transactions; per-user Plaid-category -> own-category map

Additive only (two nullable columns + one new table).

Revision ID: b0c1d2e3f4a5
Revises: a9b0c1d2e3f4
Create Date: 2026-09-20 00:00:00.000000

"""
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = 'b0c1d2e3f4a5'
down_revision: Union[str, Sequence[str], None] = 'a9b0c1d2e3f4'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.add_column('transactions', sa.Column('plaid_category_primary', sa.String(), nullable=True))
    op.add_column('transactions', sa.Column('plaid_category_detailed', sa.String(), nullable=True))
    op.create_index('ix_transactions_plaid_category_detailed', 'transactions', ['plaid_category_detailed'])

    op.create_table(
        'plaid_category_map',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('user_id', sa.Integer(), nullable=False),
        sa.Column('kind', sa.String(), nullable=False),
        sa.Column('plaid_key', sa.String(), nullable=False),
        sa.Column('category_id', sa.Integer(), nullable=False),
        sa.Column('created_at', sa.DateTime(), server_default=sa.text('CURRENT_TIMESTAMP')),
        sa.ForeignKeyConstraint(['user_id'], ['users.id'], ondelete='CASCADE'),
        sa.ForeignKeyConstraint(['category_id'], ['categories.id'], ondelete='CASCADE'),
        sa.UniqueConstraint('user_id', 'kind', 'plaid_key', name='uq_plaid_category_map'),
    )
    op.create_index('ix_plaid_category_map_user_id', 'plaid_category_map', ['user_id'])


def downgrade() -> None:
    op.drop_table('plaid_category_map')
    with op.batch_alter_table('transactions') as batch:
        batch.drop_index('ix_transactions_plaid_category_detailed')
        batch.drop_column('plaid_category_detailed')
        batch.drop_column('plaid_category_primary')
