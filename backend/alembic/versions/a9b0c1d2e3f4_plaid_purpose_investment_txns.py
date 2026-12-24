"""plaid item purpose (expenses|investments), holding security_type,
investment_transactions table

Additive only. Existing Items are backfilled: any Item that already owns an
investment account (the user's Fidelity link) becomes purpose='investments';
everything else stays 'expenses'.

Revision ID: a9b0c1d2e3f4
Revises: f7a8b9c0d1e2
Create Date: 2026-09-20 00:00:00.000000

"""
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = 'a9b0c1d2e3f4'
down_revision: Union[str, Sequence[str], None] = 'f7a8b9c0d1e2'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.add_column(
        'plaid_items',
        sa.Column('purpose', sa.String(), nullable=False, server_default='expenses'),
    )
    op.add_column('holdings', sa.Column('security_type', sa.String(), nullable=True))

    op.create_table(
        'investment_transactions',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('user_id', sa.Integer(), nullable=False),
        sa.Column('account_id', sa.Integer(), nullable=False),
        sa.Column('plaid_transaction_id', sa.String(), nullable=False),
        sa.Column('date', sa.Date(), nullable=False),
        sa.Column('name', sa.String(), nullable=True),
        sa.Column('type', sa.String(), nullable=True),
        sa.Column('subtype', sa.String(), nullable=True),
        sa.Column('ticker', sa.String(), nullable=True),
        sa.Column('quantity', sa.Float(), nullable=True),
        sa.Column('price', sa.Float(), nullable=True),
        sa.Column('amount', sa.Float(), nullable=False, server_default='0'),
        sa.Column('created_at', sa.DateTime(), server_default=sa.text('CURRENT_TIMESTAMP')),
        sa.ForeignKeyConstraint(['user_id'], ['users.id'], ondelete='CASCADE'),
        sa.ForeignKeyConstraint(['account_id'], ['accounts.id'], ondelete='CASCADE'),
        sa.UniqueConstraint('account_id', 'plaid_transaction_id', name='uq_investment_txn'),
    )
    op.create_index('ix_investment_transactions_user_id', 'investment_transactions', ['user_id'])
    op.create_index('ix_investment_transactions_account_id', 'investment_transactions', ['account_id'])
    op.create_index('ix_investment_transactions_date', 'investment_transactions', ['date'])
    op.create_index('ix_investment_transactions_ticker', 'investment_transactions', ['ticker'])

    op.get_bind().execute(sa.text(
        "UPDATE plaid_items SET purpose = 'investments' WHERE id IN "
        "(SELECT DISTINCT plaid_item_id FROM accounts "
        " WHERE plaid_item_id IS NOT NULL AND is_investment = 1)"
    ))


def downgrade() -> None:
    op.drop_table('investment_transactions')
    with op.batch_alter_table('holdings') as batch:
        batch.drop_column('security_type')
    with op.batch_alter_table('plaid_items') as batch:
        batch.drop_column('purpose')
