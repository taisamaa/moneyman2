"""v0.11.1: connection health for Plaid items (state, retry schedule, consent expiry) and a per-bank event timeline

Additive only. Existing banks keep working exactly as before:
  - plaid_items: health, error_code, failure_count, first_failed_at, last_success_at, next_retry_at, last_checked_at, consent_expires_at.
    A bank that was `active` becomes `healthy`; one in `error` becomes `delayed` with one failure counted so the scheduler retries it
    on its next run instead of leaving it as it was; a disconnected one stays `healthy` (its `status` says disconnected).
  - plaid_item_events: the "what happened" timeline.
  - accounts.plaid_adopt_dedup: set on an account that a new bank link took over, until that link's first sync has matched the
    transactions the account already had (so re-linking never duplicates history).

Revision ID: d9e0f1a2b3c4
Revises: c7d8e9f0a1b2
"""
import sqlalchemy as sa
from alembic import op

revision = "d9e0f1a2b3c4"
down_revision = "c7d8e9f0a1b2"
branch_labels = None
depends_on = None

_COLS = ("health", "error_code", "failure_count", "first_failed_at", "last_success_at", "next_retry_at", "last_checked_at", "consent_expires_at")


def upgrade() -> None:
    with op.batch_alter_table("plaid_items") as batch:
        batch.add_column(sa.Column("health", sa.String(), nullable=False, server_default="healthy"))
        batch.add_column(sa.Column("error_code", sa.String(), nullable=True))
        batch.add_column(sa.Column("failure_count", sa.Integer(), nullable=False, server_default="0"))
        batch.add_column(sa.Column("first_failed_at", sa.DateTime(), nullable=True))
        batch.add_column(sa.Column("last_success_at", sa.DateTime(), nullable=True))
        batch.add_column(sa.Column("next_retry_at", sa.DateTime(), nullable=True))
        batch.add_column(sa.Column("last_checked_at", sa.DateTime(), nullable=True))
        batch.add_column(sa.Column("consent_expires_at", sa.DateTime(), nullable=True))
    with op.batch_alter_table("accounts") as batch:
        batch.add_column(sa.Column("plaid_adopt_dedup", sa.Boolean(), nullable=False, server_default=sa.false()))

    op.create_table(
        "plaid_item_events",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("item_id", sa.Integer(), sa.ForeignKey("plaid_items.id", ondelete="CASCADE"), nullable=False),
        sa.Column("created_at", sa.DateTime(), nullable=False, server_default=sa.func.now()),
        sa.Column("kind", sa.String(), nullable=False),
        sa.Column("code", sa.String(), nullable=True),
        sa.Column("message", sa.String(), nullable=True),
    )
    op.create_index("ix_plaid_item_events_item_id", "plaid_item_events", ["item_id"])

    conn = op.get_bind()
    # A bank that was in `error` is retried on the scheduler's next run (it is already due), with one failure counted.
    conn.execute(sa.text("UPDATE plaid_items SET health = 'delayed', failure_count = 1, first_failed_at = datetime('now') WHERE status = 'error'"))
    conn.execute(sa.text("UPDATE plaid_items SET last_success_at = last_sync_at WHERE last_sync_at IS NOT NULL"))


def downgrade() -> None:
    op.drop_index("ix_plaid_item_events_item_id", table_name="plaid_item_events")
    op.drop_table("plaid_item_events")
    with op.batch_alter_table("accounts") as batch:
        batch.drop_column("plaid_adopt_dedup")
    with op.batch_alter_table("plaid_items") as batch:
        for col in reversed(_COLS):
            batch.drop_column(col)
