"""plaid items + account links + excluded transactions

Revision ID: df8a520bf9b7
Revises: b1e2f3a4c5d6
Create Date: 2026-08-06 19:10:00.000000

"""
from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


# revision identifiers, used by Alembic.
revision: str = 'df8a520bf9b7'
down_revision: Union[str, Sequence[str], None] = 'b1e2f3a4c5d6'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    """Upgrade schema."""
    op.create_table(
        'plaid_items',
        sa.Column('id', sa.Integer(), nullable=False),
        sa.Column('item_id', sa.String(), nullable=False),
        sa.Column('access_token_encrypted', sa.String(), nullable=True),
        sa.Column('institution_id', sa.String(), nullable=True),
        sa.Column('institution_name', sa.String(), nullable=True),
        sa.Column('cursor', sa.String(), nullable=True),
        sa.Column('status', sa.String(), nullable=False),
        sa.Column('last_sync_at', sa.DateTime(), nullable=True),
        sa.Column('last_error', sa.String(), nullable=True),
        sa.Column('created_at', sa.DateTime(), server_default=sa.text('CURRENT_TIMESTAMP'), nullable=True),
        sa.Column('updated_at', sa.DateTime(), server_default=sa.text('CURRENT_TIMESTAMP'), nullable=True),
        sa.PrimaryKeyConstraint('id'),
        sa.UniqueConstraint('item_id'),
    )
    op.create_index(op.f('ix_plaid_items_id'), 'plaid_items', ['id'], unique=False)
    op.create_index(op.f('ix_plaid_items_item_id'), 'plaid_items', ['item_id'], unique=True)

    op.create_table(
        'plaid_excluded_transactions',
        sa.Column('id', sa.Integer(), nullable=False),
        sa.Column('account_id', sa.Integer(), nullable=False),
        sa.Column('plaid_transaction_id', sa.String(), nullable=False),
        sa.Column('created_at', sa.DateTime(), server_default=sa.text('CURRENT_TIMESTAMP'), nullable=True),
        sa.PrimaryKeyConstraint('id'),
        sa.UniqueConstraint('account_id', 'plaid_transaction_id', name='uq_plaid_excluded_txn'),
    )
    op.create_index(op.f('ix_plaid_excluded_transactions_id'), 'plaid_excluded_transactions', ['id'], unique=False)
    op.create_index(op.f('ix_plaid_excluded_transactions_account_id'), 'plaid_excluded_transactions', ['account_id'], unique=False)
    op.create_index(op.f('ix_plaid_excluded_transactions_plaid_transaction_id'), 'plaid_excluded_transactions', ['plaid_transaction_id'], unique=False)

    with op.batch_alter_table('accounts', schema=None) as batch_op:
        batch_op.add_column(sa.Column('is_plaid_linked', sa.Boolean(), nullable=True))
        batch_op.add_column(sa.Column('plaid_item_id', sa.Integer(), nullable=True))
        batch_op.add_column(sa.Column('plaid_account_id', sa.String(), nullable=True))
        batch_op.create_foreign_key(
            'fk_accounts_plaid_item_id_plaid_items',
            'plaid_items', ['plaid_item_id'], ['id'],
            ondelete='SET NULL',
        )
        batch_op.create_index(batch_op.f('ix_accounts_plaid_item_id'), ['plaid_item_id'], unique=False)
        batch_op.create_index('ix_accounts_plaid_account_id', ['plaid_account_id'], unique=True)


def downgrade() -> None:
    """Downgrade schema."""
    with op.batch_alter_table('accounts', schema=None) as batch_op:
        batch_op.drop_index('ix_accounts_plaid_account_id')
        batch_op.drop_index(batch_op.f('ix_accounts_plaid_item_id'))
        batch_op.drop_constraint('fk_accounts_plaid_item_id_plaid_items', type_='foreignkey')
        batch_op.drop_column('plaid_account_id')
        batch_op.drop_column('plaid_item_id')
        batch_op.drop_column('is_plaid_linked')

    op.drop_index(op.f('ix_plaid_excluded_transactions_plaid_transaction_id'), table_name='plaid_excluded_transactions')
    op.drop_index(op.f('ix_plaid_excluded_transactions_account_id'), table_name='plaid_excluded_transactions')
    op.drop_index(op.f('ix_plaid_excluded_transactions_id'), table_name='plaid_excluded_transactions')
    op.drop_table('plaid_excluded_transactions')

    op.drop_index(op.f('ix_plaid_items_item_id'), table_name='plaid_items')
    op.drop_index(op.f('ix_plaid_items_id'), table_name='plaid_items')
    op.drop_table('plaid_items')
