"""yearly contribution limits: member profile, typed figures and corrected limits (#10)

Revision ID: a4b5c6d7e8f9
Revises: f2a3b4c5d6e8
"""
import sqlalchemy as sa
from alembic import op

revision = "a4b5c6d7e8f9"
down_revision = "f2a3b4c5d6e8"
branch_labels = None
depends_on = None


def _ledger(**kw):
    return sa.Column("ledger_id", sa.Integer(), sa.ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False, **kw)


def upgrade() -> None:
    op.create_table(
        "contribution_profiles",
        _ledger(primary_key=True),
        sa.Column("user_id", sa.Integer(), sa.ForeignKey("users.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("age_band", sa.String(), nullable=False, server_default="under50"),
        sa.Column("hsa_family", sa.Boolean(), nullable=False, server_default=sa.false()),
    )
    op.create_table(
        "contribution_entries",
        sa.Column("id", sa.Integer(), primary_key=True),
        _ledger(index=True),
        sa.Column("account_id", sa.Integer(), sa.ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False, index=True),
        sa.Column("year", sa.Integer(), nullable=False),
        sa.Column("contributed", sa.Float(), nullable=True),
        sa.Column("show", sa.Boolean(), nullable=False, server_default=sa.false()),
        sa.UniqueConstraint("account_id", "year", name="uq_contribution_entry"),
    )
    op.create_table(
        "contribution_figures",
        _ledger(primary_key=True),
        sa.Column("year", sa.Integer(), primary_key=True),
        sa.Column("key", sa.String(), primary_key=True),
        sa.Column("amount", sa.Float(), nullable=False),
    )


def downgrade() -> None:
    op.drop_table("contribution_figures")
    op.drop_table("contribution_entries")
    op.drop_table("contribution_profiles")
