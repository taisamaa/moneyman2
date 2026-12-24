"""add categories.is_excluded_from_totals + backfill "Ignored" category

Adds a boolean column marking a category's transactions as excluded from
income/expense totals (services/expense_service.py's get_summary), and
backfills a built-in "Ignored" category (flagged True) for every existing
user who doesn't already have one — so this ships usable for existing
accounts, not just new ones (expense_seed_service.py seeds it for new users
going forward).

Revision ID: a9b8c7d6e5f4
Revises: f6a7b8c9d0e1
Create Date: 2026-08-09 00:00:00.000000

"""
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = 'a9b8c7d6e5f4'
down_revision: Union[str, Sequence[str], None] = 'f6a7b8c9d0e1'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None

_categories = sa.table(
    'categories',
    sa.column('id', sa.Integer),
    sa.column('user_id', sa.Integer),
    sa.column('name', sa.String),
    sa.column('kind', sa.String),
    sa.column('icon', sa.String),
    sa.column('color', sa.String),
    sa.column('is_system', sa.Boolean),
    sa.column('is_excluded_from_totals', sa.Boolean),
)
_users = sa.table('users', sa.column('id', sa.Integer))


def upgrade() -> None:
    with op.batch_alter_table('categories', schema=None) as batch_op:
        batch_op.add_column(
            sa.Column('is_excluded_from_totals', sa.Boolean(), nullable=False, server_default='0')
        )

    conn = op.get_bind()
    user_ids = [row[0] for row in conn.execute(sa.select(_users.c.id))]
    already_has_ignored = {
        row[0]
        for row in conn.execute(
            sa.select(_categories.c.user_id).where(_categories.c.name == 'Ignored')
        )
    }
    for user_id in user_ids:
        if user_id in already_has_ignored:
            continue
        conn.execute(
            sa.insert(_categories).values(
                user_id=user_id,
                name='Ignored',
                kind='expense',
                icon='block',
                color='#475569',
                is_system=True,
                is_excluded_from_totals=True,
            )
        )


def downgrade() -> None:
    with op.batch_alter_table('categories', schema=None) as batch_op:
        batch_op.drop_column('is_excluded_from_totals')
