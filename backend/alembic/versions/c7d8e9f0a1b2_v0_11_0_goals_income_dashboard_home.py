"""v0.11.0: goals (target/date/status on buckets), income sources, bucket history, dashboard layouts, saved home scenarios

Additive only — nothing existing changes meaning:
  - buckets: target_amount, target_date, icon, color, status ('active'), completed_at, started_on (= the day of this
    migration for buckets that already exist; we have no earlier date).
  - bucket_allocations.income_source_id (NULL = every deposit, how rules always worked).
  - new tables: income_sources, account_deposits, bucket_history, dashboard_layouts, home_scenarios.
  - every bucket that already holds money gets one "opening" history row so its balance chart starts at what it has now.

Revision ID: c7d8e9f0a1b2
Revises: f8a9b0c1d2e3
"""
from datetime import date

import sqlalchemy as sa
from alembic import op

revision = "c7d8e9f0a1b2"
down_revision = "f8a9b0c1d2e3"
branch_labels = None
depends_on = None


def upgrade() -> None:
    op.create_table(
        "income_sources",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("ledger_id", sa.Integer(), sa.ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False),
        sa.Column("user_id", sa.Integer(), sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
        sa.Column("name", sa.String(), nullable=False),
        sa.Column("account_id", sa.Integer(), sa.ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False),
        sa.Column("income_category_id", sa.Integer(), sa.ForeignKey("categories.id", ondelete="SET NULL"), nullable=True),
        sa.Column("monthly_amount", sa.Float(), nullable=True),
        sa.Column("created_at", sa.DateTime(), server_default=sa.func.now()),
        sa.UniqueConstraint("ledger_id", "name", name="uq_income_source_ledger_name"),
    )
    op.create_index("ix_income_sources_id", "income_sources", ["id"])
    op.create_index("ix_income_sources_ledger_id", "income_sources", ["ledger_id"])
    op.create_index("ix_income_sources_account_id", "income_sources", ["account_id"])

    op.create_table(
        "account_deposits",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("ledger_id", sa.Integer(), sa.ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False),
        sa.Column("account_id", sa.Integer(), sa.ForeignKey("accounts.id", ondelete="CASCADE"), nullable=False),
        sa.Column("income_source_id", sa.Integer(), sa.ForeignKey("income_sources.id", ondelete="SET NULL"), nullable=True),
        sa.Column("user_id", sa.Integer(), sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
        sa.Column("amount", sa.Float(), nullable=False),
        sa.Column("created_at", sa.DateTime(), server_default=sa.func.now()),
    )
    op.create_index("ix_account_deposits_id", "account_deposits", ["id"])
    op.create_index("ix_account_deposits_ledger_id", "account_deposits", ["ledger_id"])
    op.create_index("ix_account_deposits_account_id", "account_deposits", ["account_id"])
    op.create_index("ix_account_deposits_income_source_id", "account_deposits", ["income_source_id"])
    op.create_index("ix_account_deposits_created_at", "account_deposits", ["created_at"])

    op.create_table(
        "bucket_history",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("bucket_id", sa.Integer(), sa.ForeignKey("buckets.id", ondelete="CASCADE"), nullable=False),
        sa.Column("kind", sa.String(), nullable=False),
        sa.Column("amount", sa.Float(), nullable=False),
        sa.Column("balance_after", sa.Float(), nullable=False),
        sa.Column("note", sa.String(), nullable=True),
        sa.Column("created_at", sa.DateTime(), server_default=sa.func.now()),
    )
    op.create_index("ix_bucket_history_id", "bucket_history", ["id"])
    op.create_index("ix_bucket_history_bucket_id", "bucket_history", ["bucket_id"])
    op.create_index("ix_bucket_history_created_at", "bucket_history", ["created_at"])

    op.create_table(
        "dashboard_layouts",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("ledger_id", sa.Integer(), sa.ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False),
        sa.Column("user_id", sa.Integer(), sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
        sa.Column("layout", sa.Text(), nullable=False),
        sa.Column("updated_at", sa.DateTime(), server_default=sa.func.now()),
        sa.UniqueConstraint("ledger_id", "user_id", name="uq_dashboard_layout_member"),
    )
    op.create_index("ix_dashboard_layouts_id", "dashboard_layouts", ["id"])
    op.create_index("ix_dashboard_layouts_ledger_id", "dashboard_layouts", ["ledger_id"])
    op.create_index("ix_dashboard_layouts_user_id", "dashboard_layouts", ["user_id"])

    op.create_table(
        "home_scenarios",
        sa.Column("id", sa.Integer(), primary_key=True),
        sa.Column("ledger_id", sa.Integer(), sa.ForeignKey("ledgers.id", ondelete="CASCADE"), nullable=False),
        sa.Column("user_id", sa.Integer(), sa.ForeignKey("users.id", ondelete="CASCADE"), nullable=False),
        sa.Column("name", sa.String(), nullable=False),
        sa.Column("data", sa.Text(), nullable=False),
        sa.Column("created_at", sa.DateTime(), server_default=sa.func.now()),
    )
    op.create_index("ix_home_scenarios_id", "home_scenarios", ["id"])
    op.create_index("ix_home_scenarios_ledger_id", "home_scenarios", ["ledger_id"])
    op.create_index("ix_home_scenarios_user_id", "home_scenarios", ["user_id"])

    with op.batch_alter_table("buckets") as batch:
        batch.add_column(sa.Column("target_amount", sa.Float(), nullable=True))
        batch.add_column(sa.Column("target_date", sa.Date(), nullable=True))
        batch.add_column(sa.Column("icon", sa.String(), nullable=True))
        batch.add_column(sa.Column("color", sa.String(), nullable=True))
        batch.add_column(sa.Column("status", sa.String(), nullable=False, server_default="active"))
        batch.add_column(sa.Column("completed_at", sa.Date(), nullable=True))
        batch.add_column(sa.Column("started_on", sa.Date(), nullable=True))
    with op.batch_alter_table("bucket_allocations") as batch:
        batch.add_column(sa.Column(
            "income_source_id", sa.Integer(),
            sa.ForeignKey("income_sources.id", ondelete="SET NULL", name="fk_bucket_allocations_income_source"), nullable=True))
        batch.create_index("ix_bucket_allocations_income_source_id", ["income_source_id"])

    conn = op.get_bind()
    # The server's own calendar day, as the app computes "today" everywhere else. SQLite's date('now') is UTC, which is
    # tomorrow's (or yesterday's) date on a server whose time zone is ahead of (or behind) UTC for part of the day.
    conn.execute(sa.text("UPDATE buckets SET started_on = :today WHERE started_on IS NULL"), {"today": date.today().isoformat()})
    # One opening row per bucket that already holds money, so its history starts at what it has today.
    conn.execute(sa.text(
        "INSERT INTO bucket_history (bucket_id, kind, amount, balance_after, note, created_at) "
        "SELECT id, 'opening', balance, balance, 'Balance before history began', datetime('now') "
        "FROM buckets WHERE balance IS NOT NULL AND balance != 0"
    ))


def downgrade() -> None:
    with op.batch_alter_table("bucket_allocations") as batch:
        batch.drop_index("ix_bucket_allocations_income_source_id")
        batch.drop_column("income_source_id")
    with op.batch_alter_table("buckets") as batch:
        for col in ("started_on", "completed_at", "status", "color", "icon", "target_date", "target_amount"):
            batch.drop_column(col)
    for table in ("home_scenarios", "dashboard_layouts", "bucket_history", "account_deposits", "income_sources"):
        op.drop_table(table)
