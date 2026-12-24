"""shared account access — account_access junction table, auto-migrate
existing accounts to shared across every existing user

Revision ID: e5f6a7b8c9d1
Revises: c4d5e6f7a8b9
Create Date: 2026-09-19 00:00:00.000000

"""
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = 'e5f6a7b8c9d1'
down_revision: Union[str, Sequence[str], None] = 'c4d5e6f7a8b9'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.create_table(
        'account_access',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('account_id', sa.Integer(), nullable=False),
        sa.Column('user_id', sa.Integer(), nullable=False),
        sa.Column('created_at', sa.DateTime(), server_default=sa.text('CURRENT_TIMESTAMP')),
        sa.ForeignKeyConstraint(['account_id'], ['accounts.id'], ondelete='CASCADE'),
        sa.ForeignKeyConstraint(['user_id'], ['users.id'], ondelete='CASCADE'),
        sa.UniqueConstraint('account_id', 'user_id', name='uq_account_access'),
    )
    op.create_index('ix_account_access_account_id', 'account_access', ['account_id'])
    op.create_index('ix_account_access_user_id', 'account_access', ['user_id'])

    conn = op.get_bind()
    # Deliberate cross join: this is the one-time "make everything I already
    # have visible to everyone already on the server" step (the user chose
    # "auto-migrate existing data to shared" over sharing it manually).
    # Nothing going forward auto-shares — a newly created account only ever
    # gets an access row for its own creator (see services/account_service.py
    # and services/plaid_service.py's commit_accounts).
    conn.exec_driver_sql(
        "INSERT OR IGNORE INTO account_access (account_id, user_id, created_at) "
        "SELECT a.id, u.id, CURRENT_TIMESTAMP FROM accounts a, users u"
    )


def downgrade() -> None:
    op.drop_index('ix_account_access_user_id', table_name='account_access')
    op.drop_index('ix_account_access_account_id', table_name='account_access')
    op.drop_table('account_access')
