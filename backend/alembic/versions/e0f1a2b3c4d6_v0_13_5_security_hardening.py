"""v0.13.5: security hardening

users.mfa_last_step, the authenticator-code step last accepted, so a code can't be replayed inside its window;
refresh_tokens.rotated_at, to tell a token used up by a refresh (replaying it is a theft signal) from one that was logged out.

Revision ID: e0f1a2b3c4d6
Revises: d9e0f1a2b3c5
"""
import sqlalchemy as sa
from alembic import op

revision = "e0f1a2b3c4d6"
down_revision = "d9e0f1a2b3c5"
branch_labels = None
depends_on = None


def upgrade() -> None:
    with op.batch_alter_table("users") as batch:
        batch.add_column(sa.Column("mfa_last_step", sa.Integer(), nullable=True))
    with op.batch_alter_table("refresh_tokens") as batch:
        batch.add_column(sa.Column("rotated_at", sa.DateTime(), nullable=True))


def downgrade() -> None:
    with op.batch_alter_table("users") as batch:
        batch.drop_column("mfa_last_step")
    with op.batch_alter_table("refresh_tokens") as batch:
        batch.drop_column("rotated_at")
