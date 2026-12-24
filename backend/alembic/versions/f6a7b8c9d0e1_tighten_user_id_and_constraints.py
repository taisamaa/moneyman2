"""tighten user_id to NOT NULL, fix bucket account_id/account_name, rebuild
per-user unique constraints on accounts/buckets/categories name columns

Revision ID: f6a7b8c9d0e1
Revises: e5f6a7b8c9d0
Create Date: 2026-08-07 00:25:00.000000

"""
from typing import Sequence, Union

from alembic import op
import sqlalchemy as sa

revision: str = 'f6a7b8c9d0e1'
down_revision: Union[str, Sequence[str], None] = 'e5f6a7b8c9d0'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None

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

# table -> (name_column, new_constraint_name)
_PER_USER_UNIQUE = {
    "accounts": ("name", "uq_account_user_name"),
    "buckets": ("name", "uq_bucket_user_name"),
    "categories": ("name", "uq_category_user_name"),
}


def _reflected_table_dropping_single_column_unique(conn, table_name: str, column: str) -> sa.Table:
    """Reflects `table_name` and strips any UNIQUE constraint/index that
    covers exactly `column` alone. SQLite renders an unnamed table-level
    UniqueConstraint (this repo's original `sa.UniqueConstraint('name')`) as
    an anonymous autoindex that SQLAlchemy's get_unique_constraints() does
    NOT surface by name, so batch_alter_table.drop_constraint(name=...) has
    nothing to target — it silently leaves the old single-column constraint
    in place. Passing this stripped table via batch_alter_table's
    `copy_from` bypasses that: batch mode rebuilds from copy_from's
    structure instead of a fresh (unfiltered) reflection.
    """
    md = sa.MetaData()
    table = sa.Table(table_name, md, autoload_with=conn)

    for constraint in list(table.constraints):
        if isinstance(constraint, sa.UniqueConstraint) and [c.name for c in constraint.columns] == [column]:
            table.constraints.discard(constraint)

    for index in list(table.indexes):
        if index.unique and [c.name for c in index.columns] == [column]:
            table.indexes.discard(index)

    return table


def upgrade() -> None:
    conn = op.get_bind()

    for table in _TABLES:
        with op.batch_alter_table(table, schema=None) as batch_op:
            batch_op.alter_column('user_id', existing_type=sa.Integer(), nullable=False)

    for table in ("bucket_seeds", "bucket_allocations"):
        with op.batch_alter_table(table, schema=None) as batch_op:
            batch_op.alter_column('account_id', existing_type=sa.Integer(), nullable=False)

    for table, (column, new_name) in _PER_USER_UNIQUE.items():
        filtered = _reflected_table_dropping_single_column_unique(conn, table, column)
        with op.batch_alter_table(table, schema=None, copy_from=filtered) as batch_op:
            batch_op.create_unique_constraint(new_name, ['user_id', column])

    # Drop the legacy name-based FK columns now that account_id is populated
    # and required (SQLite: batch mode rebuilds the table without them).
    for table in ("bucket_seeds", "bucket_allocations"):
        with op.batch_alter_table(table, schema=None) as batch_op:
            batch_op.drop_column('account_name')


def downgrade() -> None:
    for table in ("bucket_seeds", "bucket_allocations"):
        with op.batch_alter_table(table, schema=None) as batch_op:
            batch_op.add_column(sa.Column('account_name', sa.String(), nullable=True))

    conn = op.get_bind()
    for table in ("bucket_seeds", "bucket_allocations"):
        conn.exec_driver_sql(
            f"""
            UPDATE {table}
            SET account_name = (
                SELECT accounts.name FROM accounts WHERE accounts.id = {table}.account_id
            )
            """
        )
        with op.batch_alter_table(table, schema=None) as batch_op:
            batch_op.create_foreign_key(
                f'fk_{table}_account_name_accounts', 'accounts', ['account_name'], ['name'],
            )

    for table, (column, new_name) in _PER_USER_UNIQUE.items():
        with op.batch_alter_table(table, schema=None) as batch_op:
            batch_op.drop_constraint(new_name, type_='unique')
            batch_op.create_unique_constraint(f'uq_{table}_{column}_legacy', [column])

    for table in ("bucket_seeds", "bucket_allocations"):
        with op.batch_alter_table(table, schema=None) as batch_op:
            batch_op.alter_column('account_id', existing_type=sa.Integer(), nullable=True)

    for table in _TABLES:
        with op.batch_alter_table(table, schema=None) as batch_op:
            batch_op.alter_column('user_id', existing_type=sa.Integer(), nullable=True)
