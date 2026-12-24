"""backfill user_id (+ bucket account_id) onto the bootstrap admin (data migration)

At this point in the migration chain exactly one user exists (the bootstrap
admin created by b2c3d4e5f6a7), so every pre-existing row unambiguously
belongs to them — no join/matching needed for user_id itself. bucket_seeds/
bucket_allocations.account_id is backfilled by joining the legacy
account_name column against accounts.name (still safe to match by bare name
here, since only one user's accounts exist at this point in history).

Revision ID: d4e5f6a7b8c9
Revises: c3d4e5f6a7b8
Create Date: 2026-08-07 00:15:00.000000

"""
from typing import Sequence, Union

from alembic import op

revision: str = 'd4e5f6a7b8c9'
down_revision: Union[str, Sequence[str], None] = 'c3d4e5f6a7b8'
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


def upgrade() -> None:
    conn = op.get_bind()
    admin_id = conn.exec_driver_sql("SELECT id FROM users ORDER BY id LIMIT 1").scalar()
    if admin_id is None:
        return  # no data to backfill (fresh install with no bootstrap admin somehow)

    for table in _TABLES:
        conn.exec_driver_sql(
            f"UPDATE {table} SET user_id = ? WHERE user_id IS NULL", (admin_id,)
        )

    for table in ("bucket_seeds", "bucket_allocations"):
        conn.exec_driver_sql(
            f"""
            UPDATE {table}
            SET account_id = (
                SELECT accounts.id FROM accounts
                WHERE accounts.name = {table}.account_name
                LIMIT 1
            )
            WHERE account_id IS NULL
            """
        )


def downgrade() -> None:
    # One-directional data migration — see bootstrap_admin_user.py for why
    # this is a documented no-op rather than attempting to un-backfill.
    pass
