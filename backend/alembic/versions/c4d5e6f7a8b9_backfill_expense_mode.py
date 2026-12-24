"""backfill expense_mode from the old plaid_display_enabled setting

Revision ID: c4d5e6f7a8b9
Revises: d8e9f0a1b2c3
Create Date: 2026-09-14 00:00:00.000000

"""
from typing import Sequence, Union

from alembic import op

revision: str = 'c4d5e6f7a8b9'
down_revision: Union[str, Sequence[str], None] = 'd8e9f0a1b2c3'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    conn = op.get_bind()
    # plaid_display_enabled was a pure display preference (default true —
    # anything but a literal "false" counted as on). expense_mode is the new
    # authoritative master toggle ("manual"/"plaid", default "manual"). Only
    # backfill users who explicitly had the old key set; everyone else keeps
    # the new default via services/plaid_service.py's get_expense_mode
    # fallback, so an absent row here is correct, not a gap.
    rows = conn.exec_driver_sql(
        "SELECT user_id, value FROM app_settings WHERE key = 'plaid_display_enabled'"
    ).fetchall()
    for user_id, value in rows:
        mode = 'manual' if value == 'false' else 'plaid'
        conn.exec_driver_sql(
            "INSERT INTO app_settings (user_id, key, value) VALUES (?, 'expense_mode', ?) "
            "ON CONFLICT(user_id, key) DO UPDATE SET value = excluded.value",
            (user_id, mode),
        )


def downgrade() -> None:
    conn = op.get_bind()
    conn.exec_driver_sql("DELETE FROM app_settings WHERE key = 'expense_mode'")
