"""ledgers + effective-dated budgets (v0.10.1 budget snapshot)

- `ledgers` / `ledger_members`: a group of users who see the same budgets.
  Backfilled from EXISTING account sharing: users who (transitively) share an
  account land in one ledger, everyone else gets a solo ledger — this mirrors
  who could already see each other's spend, so no one gains or loses
  visibility on upgrade.
- `budget_categories` becomes ledger-owned (`ledger_id`, name unique per
  ledger) and gains `expense_type` (fixed/variable). `monthly_limit` is kept
  as an unused legacy column — nothing is dropped.
- `budget_amounts`: effective-dated amounts. Deliberately NOT backfilled from
  the legacy `monthly_limit` — the owner enters budgets fresh, with real
  start months, once this is live.
- `budget_category_members` gains start_month/end_month (date-ranged
  membership) and loses its category-level UNIQUE — overlap is now enforced
  in the service.

Revision ID: a3b4c5d6e7f8
Revises: a2b3c4d5e6f7
Create Date: 2026-09-28 00:00:00.000000

"""
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = 'a3b4c5d6e7f8'
down_revision: Union[str, Sequence[str], None] = 'a2b3c4d5e6f7'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None


def _components(user_ids, share_pairs):
    """Union-find over users linked by sharing at least one account."""
    parent = {u: u for u in user_ids}

    def find(x):
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    for a, b in share_pairs:
        if a in parent and b in parent:
            parent[find(a)] = find(b)
    groups: dict = {}
    for u in user_ids:
        groups.setdefault(find(u), []).append(u)
    return list(groups.values())


def upgrade() -> None:
    op.create_table(
        'ledgers',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('name', sa.String(), nullable=False, server_default='My ledger'),
        sa.Column('budget_year_start_month', sa.Integer(), nullable=False, server_default='1'),
        sa.Column('created_at', sa.DateTime(), server_default=sa.text('CURRENT_TIMESTAMP')),
    )
    op.create_table(
        'ledger_members',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('ledger_id', sa.Integer(), nullable=False),
        sa.Column('user_id', sa.Integer(), nullable=False),
        sa.Column('created_at', sa.DateTime(), server_default=sa.text('CURRENT_TIMESTAMP')),
        sa.ForeignKeyConstraint(['ledger_id'], ['ledgers.id'], ondelete='CASCADE'),
        sa.ForeignKeyConstraint(['user_id'], ['users.id'], ondelete='CASCADE'),
        sa.UniqueConstraint('user_id', name='uq_ledger_member_user'),
    )
    op.create_index('ix_ledger_members_ledger_id', 'ledger_members', ['ledger_id'])
    op.create_index('ix_ledger_members_user_id', 'ledger_members', ['user_id'])

    op.create_table(
        'budget_amounts',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('budget_category_id', sa.Integer(), nullable=False),
        sa.Column('effective_month', sa.Date(), nullable=False),
        sa.Column('amount', sa.Float(), nullable=True),
        sa.ForeignKeyConstraint(['budget_category_id'], ['budget_categories.id'], ondelete='CASCADE'),
        sa.UniqueConstraint('budget_category_id', 'effective_month', name='uq_budget_amount_month'),
    )
    op.create_index('ix_budget_amounts_budget_category_id', 'budget_amounts', ['budget_category_id'])

    with op.batch_alter_table('budget_categories', schema=None) as batch_op:
        batch_op.add_column(sa.Column('ledger_id', sa.Integer(), nullable=True))
        batch_op.add_column(sa.Column('expense_type', sa.String(), nullable=True))

    with op.batch_alter_table('budget_category_members', schema=None) as batch_op:
        batch_op.add_column(sa.Column('start_month', sa.Date(), nullable=True))
        batch_op.add_column(sa.Column('end_month', sa.Date(), nullable=True))
        batch_op.drop_constraint('uq_budget_category_member_category', type_='unique')

    # Backfill ledgers from existing account sharing.
    conn = op.get_bind()
    user_ids = [r[0] for r in conn.execute(sa.text("SELECT id FROM users ORDER BY id")).fetchall()]
    rows = conn.execute(sa.text("SELECT account_id, user_id FROM account_access")).fetchall()
    by_account: dict = {}
    for account_id, user_id in rows:
        by_account.setdefault(account_id, []).append(user_id)
    pairs = [(us[0], u) for us in by_account.values() for u in us[1:]]
    ledger_of: dict = {}
    for group in _components(user_ids, pairs):
        conn.execute(sa.text("INSERT INTO ledgers (name, budget_year_start_month) VALUES ('My ledger', 1)"))
        ledger_id = conn.execute(sa.text("SELECT MAX(id) FROM ledgers")).scalar()
        for u in group:
            conn.execute(
                sa.text("INSERT INTO ledger_members (ledger_id, user_id) VALUES (:l, :u)"),
                {"l": ledger_id, "u": u},
            )
            ledger_of[u] = ledger_id
    for user_id, ledger_id in ledger_of.items():
        conn.execute(
            sa.text("UPDATE budget_categories SET ledger_id = :l WHERE user_id = :u"),
            {"l": ledger_id, "u": user_id},
        )

    with op.batch_alter_table('budget_categories', schema=None) as batch_op:
        batch_op.alter_column('ledger_id', existing_type=sa.Integer(), nullable=False)
        batch_op.drop_constraint('uq_budget_category_name', type_='unique')
        batch_op.create_unique_constraint('uq_budget_category_ledger_name', ['ledger_id', 'name'])
        batch_op.create_foreign_key(
            'fk_budget_categories_ledger', 'ledgers', ['ledger_id'], ['id'], ondelete='CASCADE'
        )
        batch_op.create_index('ix_budget_categories_ledger_id', ['ledger_id'])


def downgrade() -> None:
    with op.batch_alter_table('budget_categories', schema=None) as batch_op:
        batch_op.drop_index('ix_budget_categories_ledger_id')
        batch_op.drop_constraint('fk_budget_categories_ledger', type_='foreignkey')
        batch_op.drop_constraint('uq_budget_category_ledger_name', type_='unique')
        batch_op.create_unique_constraint('uq_budget_category_name', ['user_id', 'name'])
        batch_op.drop_column('expense_type')
        batch_op.drop_column('ledger_id')

    # Date-ranged membership can't round-trip into one-row-per-category:
    # keep only rows still open-ended (the "current" membership) so the
    # restored UNIQUE holds.
    conn = op.get_bind()
    conn.execute(sa.text("DELETE FROM budget_category_members WHERE end_month IS NOT NULL"))
    conn.execute(sa.text("""
        DELETE FROM budget_category_members WHERE id NOT IN (
            SELECT MIN(id) FROM budget_category_members GROUP BY category_id
        )
    """))
    with op.batch_alter_table('budget_category_members', schema=None) as batch_op:
        batch_op.drop_column('end_month')
        batch_op.drop_column('start_month')
        batch_op.create_unique_constraint('uq_budget_category_member_category', ['category_id'])

    op.drop_table('budget_amounts')
    op.drop_table('ledger_members')
    op.drop_table('ledgers')
