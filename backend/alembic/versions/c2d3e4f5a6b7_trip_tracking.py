"""add trips, trip_accounts, transactions.trip_id

Revision ID: c2d3e4f5a6b7
Revises: b1c2d3e4f5a6
Create Date: 2026-08-28 00:00:00.000000

"""
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = 'c2d3e4f5a6b7'
down_revision: Union[str, Sequence[str], None] = 'b1c2d3e4f5a6'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.create_table(
        'trips',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('user_id', sa.Integer(), sa.ForeignKey('users.id', ondelete='CASCADE'), nullable=False),
        sa.Column('name', sa.String(), nullable=False),
        sa.Column('location', sa.String(), nullable=True),
        sa.Column('start_date', sa.Date(), nullable=False),
        sa.Column('end_date', sa.Date(), nullable=False),
        sa.Column('created_at', sa.DateTime(), server_default=sa.func.now()),
    )
    op.create_index('ix_trips_user_id', 'trips', ['user_id'])

    op.create_table(
        'trip_accounts',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('user_id', sa.Integer(), sa.ForeignKey('users.id', ondelete='CASCADE'), nullable=False),
        sa.Column('trip_id', sa.Integer(), sa.ForeignKey('trips.id', ondelete='CASCADE'), nullable=False),
        sa.Column('account_id', sa.Integer(), sa.ForeignKey('accounts.id', ondelete='CASCADE'), nullable=False),
        sa.UniqueConstraint('trip_id', 'account_id', name='uq_trip_account'),
    )
    op.create_index('ix_trip_accounts_user_id', 'trip_accounts', ['user_id'])
    op.create_index('ix_trip_accounts_trip_id', 'trip_accounts', ['trip_id'])
    op.create_index('ix_trip_accounts_account_id', 'trip_accounts', ['account_id'])

    with op.batch_alter_table('transactions') as batch_op:
        batch_op.add_column(sa.Column('trip_id', sa.Integer(), nullable=True))
        batch_op.create_foreign_key(
            'fk_transactions_trip_id', 'trips', ['trip_id'], ['id'], ondelete='SET NULL'
        )
    op.create_index('ix_transactions_trip_id', 'transactions', ['trip_id'])


def downgrade() -> None:
    op.drop_index('ix_transactions_trip_id', table_name='transactions')
    with op.batch_alter_table('transactions') as batch_op:
        batch_op.drop_constraint('fk_transactions_trip_id', type_='foreignkey')
        batch_op.drop_column('trip_id')

    op.drop_index('ix_trip_accounts_account_id', table_name='trip_accounts')
    op.drop_index('ix_trip_accounts_trip_id', table_name='trip_accounts')
    op.drop_index('ix_trip_accounts_user_id', table_name='trip_accounts')
    op.drop_table('trip_accounts')

    op.drop_index('ix_trips_user_id', table_name='trips')
    op.drop_table('trips')
