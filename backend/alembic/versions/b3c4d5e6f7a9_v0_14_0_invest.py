"""v0.14.0: the Invest tab (Savings, Retirement) and generic transfers

invest_tags: which group (HYSA & cash, Investments, Retirement, Hidden) an account or one position belongs to.
invest_settings: the per-ledger rule for holdings that show up new.
retirement_anchors: balances and totals the member types where Plaid has no data.
transfer_links: money moved between the member's own accounts (bank to bank, or bank to a brokerage), confirmed or rejected.

Revision ID: b3c4d5e6f7a9
Revises: a2b3c4d5e6f8
"""
import sqlalchemy as sa
from alembic import op

revision = "b3c4d5e6f7a9"
down_revision = "a2b3c4d5e6f8"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "invest_tags",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("ledger_id", sa.Integer(), sa.ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False),
        sa.Column("account_id", sa.Integer(), sa.ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False),
        sa.Column("ticker", sa.String(), nullable=True),
        sa.Column("group", sa.String(), nullable=False),
        sa.Column("kind", sa.String(), nullable=True),
        sa.Column("created_at", sa.DateTime(), server_default=sa.func.now()),
        sa.UniqueConstraint("account_id", "ticker", name="uq_invest_tag_target"),
    )
    op.create_index("ix_invest_tags_ledger_id", "invest_tags", ["ledger_id"])
    op.create_index("ix_invest_tags_account_id", "invest_tags", ["account_id"])
    op.create_table(
        "invest_settings",
        sa.Column("ledger_id", sa.Integer(), sa.ForeignKey("ledgers.id", ondelete="CASCADE"), primary_key=True),
        sa.Column("new_holdings", sa.String(), nullable=False, server_default="ask"),
    )
    op.create_table(
        "retirement_anchors",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("ledger_id", sa.Integer(), sa.ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False),
        sa.Column("account_id", sa.Integer(), sa.ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False),
        sa.Column("year", sa.Integer(), nullable=False),
        sa.Column("start_balance", sa.Float(), nullable=True),
        sa.Column("contributions", sa.Float(), nullable=True),
        sa.Column("created_at", sa.DateTime(), server_default=sa.func.now()),
        sa.UniqueConstraint("account_id", "year", name="uq_retirement_anchor"),
    )
    op.create_index("ix_retirement_anchors_ledger_id", "retirement_anchors", ["ledger_id"])
    op.create_index("ix_retirement_anchors_account_id", "retirement_anchors", ["account_id"])
    op.create_table(
        "transfer_links",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("ledger_id", sa.Integer(), sa.ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False),
        sa.Column("out_txn_id", sa.Integer(), sa.ForeignKey("transactions.id", ondelete="CASCADE"), nullable=False),
        sa.Column("in_txn_id", sa.Integer(), sa.ForeignKey("transactions.id", ondelete="CASCADE"), nullable=True),
        sa.Column("inv_txn_id", sa.Integer(), sa.ForeignKey("investment_transactions.id", ondelete="CASCADE"), nullable=True),
        sa.Column("amount", sa.Float(), nullable=False),
        sa.Column("status", sa.String(), nullable=False, server_default="confirmed"),
        sa.Column("prev_out_kind", sa.String(), nullable=True),
        sa.Column("prev_in_kind", sa.String(), nullable=True),
        sa.Column("moved_on", sa.Date(), nullable=True),
        sa.Column("created_at", sa.DateTime(), server_default=sa.func.now()),
        sa.UniqueConstraint("out_txn_id", "in_txn_id", "inv_txn_id", name="uq_transfer_pair"),
    )
    op.create_index("ix_transfer_links_ledger_id", "transfer_links", ["ledger_id"])
    op.create_index("ix_transfer_links_out_txn_id", "transfer_links", ["out_txn_id"])
    op.create_index("ix_transfer_links_in_txn_id", "transfer_links", ["in_txn_id"])
    op.create_index("ix_transfer_links_inv_txn_id", "transfer_links", ["inv_txn_id"])


def downgrade() -> None:
    for ix in ("inv_txn_id", "in_txn_id", "out_txn_id", "ledger_id"):
        op.drop_index(f"ix_transfer_links_{ix}", table_name="transfer_links")
    op.drop_table("transfer_links")
    op.drop_index("ix_retirement_anchors_account_id", table_name="retirement_anchors")
    op.drop_index("ix_retirement_anchors_ledger_id", table_name="retirement_anchors")
    op.drop_table("retirement_anchors")
    op.drop_table("invest_settings")
    op.drop_index("ix_invest_tags_account_id", table_name="invest_tags")
    op.drop_index("ix_invest_tags_ledger_id", table_name="invest_tags")
    op.drop_table("invest_tags")
