"""add nullable user_id columns (+ bucket account_id) to owned tables

Nullable at this stage so it doesn't fail against existing rows — backfilled
in the next migration, then tightened to NOT NULL once backfilled (see
e5f6a7b8c9d0_tighten_user_id_not_null.py).

Revision ID: c3d4e5f6a7b8
Revises: b2c3d4e5f6a7
Create Date: 2026-08-07 00:10:00.000000

"""
from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa


revision: str = 'c3d4e5f6a7b8'
down_revision: Union[str, Sequence[str], None] = 'b2c3d4e5f6a7'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None

# (table, index_name) — every owned table gets the same nullable user_id FK.
_TABLES = [
    "plaid_items",
    "accounts",
    "plaid_excluded_transactions",
    "balance_history",
    "buckets",
    "bucket_seeds",
    "bucket_allocations",
    "holdings",
    "investment_lots",
    "transactions",
    "ignore_rules",
    "categories",
    "category_rules",
]


def upgrade() -> None:
    for table in _TABLES:
        with op.batch_alter_table(table, schema=None) as batch_op:
            batch_op.add_column(sa.Column('user_id', sa.Integer(), nullable=True))
            batch_op.create_foreign_key(
                f'fk_{table}_user_id_users', 'users', ['user_id'], ['id'], ondelete='CASCADE',
            )
            batch_op.create_index(f'ix_{table}_user_id', ['user_id'], unique=False)

    # bucket_seeds/bucket_allocations: add account_id alongside the legacy
    # account_name FK (not yet dropped — backfilled by name in the next
    # migration, then account_name is dropped once account_id is populated).
    for table in ("bucket_seeds", "bucket_allocations"):
        with op.batch_alter_table(table, schema=None) as batch_op:
            batch_op.add_column(sa.Column('account_id', sa.Integer(), nullable=True))
            batch_op.create_foreign_key(
                f'fk_{table}_account_id_accounts', 'accounts', ['account_id'], ['id'], ondelete='CASCADE',
            )
            batch_op.create_index(f'ix_{table}_account_id', ['account_id'], unique=False)


def downgrade() -> None:
    for table in ("bucket_seeds", "bucket_allocations"):
        with op.batch_alter_table(table, schema=None) as batch_op:
            batch_op.drop_index(f'ix_{table}_account_id')
            batch_op.drop_constraint(f'fk_{table}_account_id_accounts', type_='foreignkey')
            batch_op.drop_column('account_id')

    for table in reversed(_TABLES):
        with op.batch_alter_table(table, schema=None) as batch_op:
            batch_op.drop_index(f'ix_{table}_user_id')
            batch_op.drop_constraint(f'fk_{table}_user_id_users', type_='foreignkey')
            batch_op.drop_column('user_id')
