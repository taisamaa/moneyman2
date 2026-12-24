"""backfill starter categories/rules onto any user missing them (data migration)

Every user gets their starter expense/income categories + auto-categorize
rules from `services.expense_seed_service.seed_expense_categories` — but
that function is only ever called from `admin_create_user` (an admin adding
a household member) and the invite-acceptance flow. The very FIRST user on
any install — the bootstrap admin, created directly by
`b2c3d4e5f6a7_bootstrap_admin_user.py` via a raw row insert — never goes
through either path, so a brand-new self-hosted install's admin account
starts with zero expense/income categories and zero rules. This slipped by
undetected because a real production instance's bootstrap admin predates
this per-user seeding model (it inherited categories from an even older
global seed-at-startup step this project has since removed — see
expense_seed_service.py's module docstring) — but confirmed reproducible on
a fresh install by exercising the actual bootstrap admin account end to end
(on-device QA, this session): only the later-backfilled "Ignored" category
(a9b8c7d6e5f4) existed; the picker on Add Transaction had exactly one chip.

Targets any user missing "Groceries" (present in every real seed, absent
only for a never-seeded account) — inserts the full starter set, skipping
"Ignored" specifically if that earlier migration already added it, to avoid
a duplicate under the (user_id, name) unique constraint.

Revision ID: f1a2b3c4d5e6
Revises: e0f1a2b3c4d5
Create Date: 2026-09-23 00:00:00.000000

"""
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = 'f1a2b3c4d5e6'
down_revision: Union[str, Sequence[str], None] = 'e0f1a2b3c4d5'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None

# Mirrors services/expense_seed_service.py's STARTER_* constants exactly.
# Duplicated rather than imported — a migration should stay stable even if
# that module's data changes later (same convention as every other data
# migration in this chain, e.g. a9b8c7d6e5f4).
_STARTER_EXPENSE_CATEGORIES = [
    ("Eating Out", "restaurant", "#F59E0B"),
    ("Food Delivery", "moped", "#F97316"),
    ("Groceries", "shopping_cart", "#10B981"),
    ("Gas", "local_gas_station", "#06B6D4"),
    ("Shopping", "shopping_bag", "#EC4899"),
    ("Bills & Utilities", "receipt_long", "#8B5CF6"),
    ("Subscriptions", "autorenew", "#818CF8"),
    ("Entertainment", "movie", "#14B8A6"),
    ("Travel", "flight", "#EF4444"),
    ("Health", "health_and_safety", "#F43F5E"),
    ("Transfers", "swap_horiz", "#94A3B8"),
    ("Other", "category", "#64748B"),
]
_STARTER_INCOME_CATEGORIES = [
    ("Paycheck", "work", "#10B981"),
    ("Bonus", "redeem", "#F59E0B"),
    ("Interest & Dividends", "savings", "#818CF8"),
    ("Reimbursement", "assignment_return", "#06B6D4"),
    ("Side Income", "storefront", "#EC4899"),
    ("Other Income", "attach_money", "#64748B"),
]
_STARTER_EXPENSE_RULES = [
    (r"doordash|uber\s*\*?\s*eats|grubhub|postmates|instacart", "Food Delivery", 10),
    (r"netflix|spotify|hulu|disney\+|apple\.com/bill|prime\s*video|hbo\s*max|youtube\s*premium", "Subscriptions", 10),
    (r"shell|chevron|exxon|mobil|bp\s|conoco|arco|76\s|circle\s*k|speedway", "Gas", 20),
    (r"whole\s*foods|trader\s*joe|kroger|safeway|publix|wegmans|aldi|costco\s*whse", "Groceries", 20),
    (r"chipotle|starbucks|mcdonald|chick-fil-a|panera|subway\s", "Eating Out", 20),
]
_STARTER_INCOME_RULES = [
    (r"payroll|direct\s*dep|gusto|adp\s|paychex", "Paycheck", 10),
    (r"interest\s*paid|dividend", "Interest & Dividends", 10),
]

_categories = sa.table(
    'categories',
    sa.column('id', sa.Integer),
    sa.column('user_id', sa.Integer),
    sa.column('name', sa.String),
    sa.column('kind', sa.String),
    sa.column('icon', sa.String),
    sa.column('color', sa.String),
    sa.column('is_system', sa.Boolean),
    sa.column('is_excluded_from_totals', sa.Boolean),
)
_category_rules = sa.table(
    'category_rules',
    sa.column('id', sa.Integer),
    sa.column('user_id', sa.Integer),
    sa.column('pattern', sa.String),
    sa.column('category_id', sa.Integer),
    sa.column('priority', sa.Integer),
    sa.column('is_user_defined', sa.Boolean),
)
_users = sa.table('users', sa.column('id', sa.Integer))


def upgrade() -> None:
    conn = op.get_bind()
    user_ids = [row[0] for row in conn.execute(sa.select(_users.c.id))]

    already_seeded = {
        row[0]
        for row in conn.execute(
            sa.select(_categories.c.user_id).where(_categories.c.name == 'Groceries')
        )
    }
    has_ignored = {
        row[0]
        for row in conn.execute(
            sa.select(_categories.c.user_id).where(_categories.c.name == 'Ignored')
        )
    }

    for user_id in user_ids:
        if user_id in already_seeded:
            continue

        for name, icon, color in _STARTER_EXPENSE_CATEGORIES:
            conn.execute(
                sa.insert(_categories).values(
                    user_id=user_id, name=name, kind='expense', icon=icon, color=color,
                    is_system=True, is_excluded_from_totals=False,
                )
            )
        for name, icon, color in _STARTER_INCOME_CATEGORIES:
            conn.execute(
                sa.insert(_categories).values(
                    user_id=user_id, name=name, kind='income', icon=icon, color=color,
                    is_system=True, is_excluded_from_totals=False,
                )
            )
        if user_id not in has_ignored:
            conn.execute(
                sa.insert(_categories).values(
                    user_id=user_id, name='Ignored', kind='expense', icon='block', color='#475569',
                    is_system=True, is_excluded_from_totals=True,
                )
            )

        # sa.table()'s lightweight columns carry no primary-key metadata, so
        # insert() results here don't populate inserted_primary_key (unlike
        # a full sa.Table()) — read the generated ids back by name instead.
        by_name = {
            row[1]: row[0]
            for row in conn.execute(
                sa.select(_categories.c.id, _categories.c.name).where(_categories.c.user_id == user_id)
            )
        }
        for pattern, category_name, priority in _STARTER_EXPENSE_RULES + _STARTER_INCOME_RULES:
            conn.execute(
                sa.insert(_category_rules).values(
                    user_id=user_id, pattern=pattern, category_id=by_name[category_name],
                    priority=priority, is_user_defined=False,
                )
            )


def downgrade() -> None:
    # One-directional data backfill — matches this repo's existing convention
    # (e.g. b2c3d4e5f6a7, a9b8c7d6e5f4): later migrations/user data may
    # already reference these rows, so removing them here would risk
    # orphaning references rather than cleanly reversing anything.
    pass
