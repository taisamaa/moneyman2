"""budget_categories + budget_category_members — replaces category_budgets

Budgets v1 set a monthly limit directly on one expense CATEGORY (Groceries,
Eating Out, ...). That's too rigid: a household thinks of "Food" as one
number even though the app deliberately keeps Groceries/Eating Out/Food
Delivery as separate transaction categories for other reasons (rules,
reports). This introduces a proper BUDGET category that rolls up one or
more expense categories, and retires the old 1:1 table.

Not purely additive: drops `category_budgets`. Safe because it was never
in a tagged release (shipped and retired within the same dev cycle) — but
backfills anyway, one budget category per existing row (same name/limit as
the expense category it was set on, 1:1-mapped to that same category), so
any local/QA data already keyed in isn't silently lost.

Revision ID: e0f1a2b3c4d5
Revises: d2e3f4a5b6c7
Create Date: 2026-09-23 00:00:00.000000

"""
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = 'e0f1a2b3c4d5'
down_revision: Union[str, Sequence[str], None] = 'd2e3f4a5b6c7'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def upgrade() -> None:
    op.create_table(
        'budget_categories',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('user_id', sa.Integer(), nullable=False),
        sa.Column('name', sa.String(), nullable=False),
        sa.Column('icon', sa.String(), nullable=True),
        sa.Column('color', sa.String(), nullable=True),
        sa.Column('monthly_limit', sa.Float(), nullable=True),
        sa.Column('created_at', sa.DateTime(), server_default=sa.text('CURRENT_TIMESTAMP')),
        sa.Column('updated_at', sa.DateTime(), server_default=sa.text('CURRENT_TIMESTAMP')),
        sa.ForeignKeyConstraint(['user_id'], ['users.id'], ondelete='CASCADE'),
        sa.UniqueConstraint('user_id', 'name', name='uq_budget_category_name'),
    )
    op.create_index('ix_budget_categories_user_id', 'budget_categories', ['user_id'])

    op.create_table(
        'budget_category_members',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('budget_category_id', sa.Integer(), nullable=False),
        sa.Column('category_id', sa.Integer(), nullable=False),
        sa.ForeignKeyConstraint(['budget_category_id'], ['budget_categories.id'], ondelete='CASCADE'),
        sa.ForeignKeyConstraint(['category_id'], ['categories.id'], ondelete='CASCADE'),
        sa.UniqueConstraint('category_id', name='uq_budget_category_member_category'),
    )
    op.create_index('ix_budget_category_members_budget_category_id', 'budget_category_members', ['budget_category_id'])
    op.create_index('ix_budget_category_members_category_id', 'budget_category_members', ['category_id'])

    conn = op.get_bind()
    if conn.dialect.has_table(conn, 'category_budgets'):
        # Backfill: one budget category per existing row, named after and
        # 1:1-mapped to the expense category it was set on — a safe,
        # obvious default the user can immediately rename/merge/split
        # afterward. INSERT...SELECT keeps this a single statement rather
        # than a Python row loop.
        conn.execute(sa.text("""
            INSERT INTO budget_categories (user_id, name, icon, color, monthly_limit, created_at, updated_at)
            SELECT cb.user_id, c.name, c.icon, c.color, cb.monthly_limit, cb.created_at, cb.updated_at
            FROM category_budgets cb
            JOIN categories c ON c.id = cb.category_id
        """))
        conn.execute(sa.text("""
            INSERT INTO budget_category_members (budget_category_id, category_id)
            SELECT bc.id, cb.category_id
            FROM category_budgets cb
            JOIN categories c ON c.id = cb.category_id
            JOIN budget_categories bc ON bc.user_id = cb.user_id AND bc.name = c.name
        """))
        op.drop_table('category_budgets')


def downgrade() -> None:
    op.create_table(
        'category_budgets',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('user_id', sa.Integer(), nullable=False),
        sa.Column('category_id', sa.Integer(), nullable=False),
        sa.Column('monthly_limit', sa.Float(), nullable=False),
        sa.Column('created_at', sa.DateTime(), server_default=sa.text('CURRENT_TIMESTAMP')),
        sa.Column('updated_at', sa.DateTime(), server_default=sa.text('CURRENT_TIMESTAMP')),
        sa.ForeignKeyConstraint(['user_id'], ['users.id'], ondelete='CASCADE'),
        sa.ForeignKeyConstraint(['category_id'], ['categories.id'], ondelete='CASCADE'),
        sa.UniqueConstraint('user_id', 'category_id', name='uq_category_budget'),
    )
    op.create_index('ix_category_budgets_user_id', 'category_budgets', ['user_id'])

    conn = op.get_bind()
    # Best-effort backfill the other way: only budget categories with
    # exactly one member category and a real limit round-trip cleanly (a
    # multi-member "Food" budget has no single category_id to collapse
    # onto) — an accepted, documented lossy edge of downgrading past this
    # redesign, not a bug.
    conn.execute(sa.text("""
        INSERT INTO category_budgets (user_id, category_id, monthly_limit, created_at, updated_at)
        SELECT bc.user_id, m.category_id, bc.monthly_limit, bc.created_at, bc.updated_at
        FROM budget_categories bc
        JOIN budget_category_members m ON m.budget_category_id = bc.id
        WHERE bc.monthly_limit IS NOT NULL
          AND (SELECT COUNT(*) FROM budget_category_members m2 WHERE m2.budget_category_id = bc.id) = 1
    """))

    op.drop_table('budget_category_members')
    op.drop_table('budget_categories')
