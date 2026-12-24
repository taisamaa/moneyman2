"""ledgers own everything (v0.10.2): ledger_id on every root table, multi-ledger
membership, join requests, Plaid credential sets, a single admin

What changes
- accounts, categories, category_rules, ignore_rules, plaid_category_map,
  buckets, trips, plaid_items, recurring_dismissals gain `ledger_id` (NOT NULL
  once backfilled). Name-unique constraints move from (user_id, ...) to
  (ledger_id, ...). Everything else (transactions, holdings, balance history…)
  is reached through its account, which now belongs to exactly one ledger.
- ledgers.expense_mode (was the per-user `expense_mode` setting; the ledger takes the lowest-id user's value).
- ledger_members: a user may be in several ledgers (UNIQUE becomes
  (ledger_id, user_id)). New: ledger_join_requests, plaid_credentials,
  ledgers.is_default / plaid_credential_id, users.last_ledger_id,
  plaid_items.credential_id.
- At most one admin, enforced by a partial unique index.

Data (the upgrade COLLAPSES to one ledger — v0.10.1 had one per user/sharing
group, which was never the plan): the lowest-id existing ledger becomes the
single default ledger ("Default"), every user becomes a member, every row is
attached to it. To make that safe:
  - same-named categories merge into one (transactions, rules, Plaid mappings
    and budget memberships are repointed; an Ignored-style flag survives);
  - same-named accounts / buckets / budget categories are suffixed "(2)", "(3)";
  - another ledger's trip-bucket link is unlinked and its deductions refunded;
  - duplicate Plaid category mappings / recurring dismissals collapse to one;
  - extra admins are demoted (lowest id stays admin).
Each user's own Plaid keys become a named credential set and their Plaid items
point at it (an Item only works with the client_id that created it); the
default ledger uses the env keys when set, else the lowest-id user's set.
`account_access` is left in place, unused. users' legacy plaid_* columns are
left in place, unread.

Revision ID: c5d6e7f8a9b0
Revises: b4c5d6e7f8a9
Create Date: 2026-09-30 00:00:00.000000

"""
import os
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op

revision: str = 'c5d6e7f8a9b0'
down_revision: Union[str, Sequence[str], None] = 'b4c5d6e7f8a9'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None

# table -> (old unique constraint to drop, new unique constraint columns) or None
ROOT_TABLES = {
    'accounts': ('uq_account_user_name', 'uq_account_ledger_name', ['ledger_id', 'name']),
    'categories': ('uq_category_user_name', 'uq_category_ledger_name', ['ledger_id', 'name']),
    'buckets': ('uq_bucket_user_name', 'uq_bucket_ledger_name', ['ledger_id', 'name']),
    'plaid_category_map': ('uq_plaid_category_map', 'uq_plaid_category_map', ['ledger_id', 'kind', 'plaid_key']),
    'recurring_dismissals': ('uq_recurring_dismissal', 'uq_recurring_dismissal',
                             ['ledger_id', 'merchant_normalized', 'kind']),
    'category_rules': None,
    'ignore_rules': None,
    'trips': None,
    'plaid_items': None,
}
OLD_UNIQUE_COLS = {
    'accounts': ['user_id', 'name'], 'categories': ['user_id', 'name'], 'buckets': ['user_id', 'name'],
    'plaid_category_map': ['user_id', 'kind', 'plaid_key'],
    'recurring_dismissals': ['user_id', 'merchant_normalized', 'kind'],
}


def _q(conn, sql, **params):
    return conn.execute(sa.text(sql), params)


def _suffix_duplicates(conn, table: str, ledger_id: int) -> None:
    """Rename same-named rows in `table` ("X" -> "X (2)") so the new
    (ledger_id, name) unique constraint holds. Lowest id keeps the name."""
    rows = _q(conn, f"SELECT id, name FROM {table} ORDER BY id").fetchall()
    taken = {name for _, name in rows}
    seen: set = set()
    for rid, name in rows:
        if name in seen:
            n = 2
            while f"{name} ({n})" in taken:
                n += 1
            new = f"{name} ({n})"
            taken.add(new)
            _q(conn, f"UPDATE {table} SET name = :n WHERE id = :i", n=new, i=rid)
        seen.add(name)


def _merge_categories(conn) -> None:
    names = [r[0] for r in _q(conn, "SELECT name FROM categories GROUP BY name HAVING COUNT(*) > 1").fetchall()]
    for name in names:
        rows = _q(conn, "SELECT id, kind FROM categories WHERE name = :n ORDER BY id", n=name).fetchall()
        survivor_of_kind: dict = {}
        for cid, kind in rows:
            if kind not in survivor_of_kind:
                survivor_of_kind[kind] = cid
        # A name used for BOTH an expense and an income category can't merge
        # across kinds: later kinds get a "(kind)" suffix.
        for i, (kind, cid) in enumerate(survivor_of_kind.items()):
            if i > 0:
                _q(conn, "UPDATE categories SET name = :n WHERE id = :i", n=f"{name} ({kind})", i=cid)
        for cid, kind in rows:
            keep = survivor_of_kind[kind]
            if cid == keep:
                continue
            for tbl in ("transactions", "category_rules", "plaid_category_map", "budget_category_members"):
                _q(conn, f"UPDATE {tbl} SET category_id = :k WHERE category_id = :d", k=keep, d=cid)
            excluded = _q(conn, "SELECT is_excluded_from_totals FROM categories WHERE id = :d", d=cid).scalar()
            if excluded:
                _q(conn, "UPDATE categories SET is_excluded_from_totals = 1 WHERE id = :k", k=keep)
            _q(conn, "DELETE FROM categories WHERE id = :d", d=cid)
    # A category can only be in one budget category per month: if the merge left
    # one in several, keep the budget category of its lowest member row.
    _q(conn, """
        DELETE FROM budget_category_members WHERE id IN (
            SELECT m.id FROM budget_category_members m
            JOIN (SELECT category_id, MIN(id) AS keep_id FROM budget_category_members GROUP BY category_id) k
              ON k.category_id = m.category_id
            WHERE m.budget_category_id != (SELECT budget_category_id FROM budget_category_members WHERE id = k.keep_id)
        )
    """)


def _migrate_data(conn) -> None:
    ledger_ids = [r[0] for r in _q(conn, "SELECT id FROM ledgers ORDER BY id").fetchall()]
    if not ledger_ids:
        _q(conn, "INSERT INTO ledgers (name, budget_year_start_month, is_default) VALUES ('Default', 1, 1)")
        default_id = _q(conn, "SELECT MAX(id) FROM ledgers").scalar()
    else:
        default_id = ledger_ids[0]
        _q(conn, "UPDATE ledgers SET is_default = 1 WHERE id = :i", i=default_id)
        _q(conn, "UPDATE ledgers SET name = 'Default' WHERE id = :i AND name = 'My ledger'", i=default_id)

    # Fold every other (v0.10.1) ledger into the default one.
    for lid in ledger_ids[1:]:
        for bc_id, name in _q(conn, "SELECT id, name FROM budget_categories WHERE ledger_id = :l", l=lid).fetchall():
            new, n = name, 2
            while _q(conn, "SELECT 1 FROM budget_categories WHERE ledger_id = :d AND name = :n", d=default_id, n=new).first():
                new, n = f"{name} ({n})", n + 1
            _q(conn, "UPDATE budget_categories SET ledger_id = :d, name = :n WHERE id = :i", d=default_id, n=new, i=bc_id)
        for bucket_id, amount in _q(
            conn, "SELECT bucket_id, amount FROM trip_bucket_deductions WHERE ledger_id = :l", l=lid
        ).fetchall():
            _q(conn, "UPDATE buckets SET balance = balance + :a WHERE id = :b", a=amount, b=bucket_id)
        _q(conn, "DELETE FROM trip_bucket_deductions WHERE ledger_id = :l", l=lid)
        _q(conn, "DELETE FROM ledger_members WHERE ledger_id = :l", l=lid)
        _q(conn, "DELETE FROM ledgers WHERE id = :l", l=lid)

    # Every user is a member of the default ledger.
    for (uid,) in _q(conn, "SELECT id FROM users ORDER BY id").fetchall():
        if not _q(conn, "SELECT 1 FROM ledger_members WHERE ledger_id = :l AND user_id = :u", l=default_id, u=uid).first():
            _q(conn, "INSERT INTO ledger_members (ledger_id, user_id) VALUES (:l, :u)", l=default_id, u=uid)

    for table in ROOT_TABLES:
        _q(conn, f"UPDATE {table} SET ledger_id = :l", l=default_id)

    _merge_categories(conn)
    _suffix_duplicates(conn, "accounts", default_id)
    _suffix_duplicates(conn, "buckets", default_id)
    _q(conn, "DELETE FROM plaid_category_map WHERE id NOT IN (SELECT MIN(id) FROM plaid_category_map GROUP BY kind, plaid_key)")
    _q(conn, "DELETE FROM recurring_dismissals WHERE id NOT IN "
             "(SELECT MIN(id) FROM recurring_dismissals GROUP BY merchant_normalized, kind)")

    # Per-user Plaid keys -> named credential sets; each user's Items keep using theirs.
    first_cred = None
    for uid, username, cid, secret, env in _q(conn, """
        SELECT id, username, plaid_client_id_encrypted, plaid_secret_encrypted, plaid_env FROM users
        WHERE plaid_client_id_encrypted IS NOT NULL AND plaid_secret_encrypted IS NOT NULL ORDER BY id
    """).fetchall():
        _q(conn, "INSERT INTO plaid_credentials (name, client_id_encrypted, secret_encrypted, env) VALUES (:n, :c, :s, :e)",
           n=f"{username}'s keys", c=cid, s=secret, e=env or 'sandbox')
        cred_id = _q(conn, "SELECT MAX(id) FROM plaid_credentials").scalar()
        first_cred = first_cred or cred_id
        _q(conn, "UPDATE plaid_items SET credential_id = :c WHERE user_id = :u", c=cred_id, u=uid)
    env_keys = bool(os.environ.get("PLAID_CLIENT_ID") and os.environ.get("PLAID_SECRET"))
    if first_cred and not env_keys:
        # No env keys to fall back on: keep new links working with the first user's keys.
        _q(conn, "UPDATE ledgers SET plaid_credential_id = :c WHERE id = :l", c=first_cred, l=default_id)

    # expense_mode was a per-user setting; the ledger takes the lowest-id user's value (manual if none set).
    mode = _q(conn, "SELECT value FROM app_settings WHERE key = 'expense_mode' ORDER BY user_id LIMIT 1").scalar()
    if mode in ('manual', 'plaid'):
        _q(conn, "UPDATE ledgers SET expense_mode = :m WHERE id = :l", m=mode, l=default_id)

    # One admin: the lowest id stays.
    admins = [r[0] for r in _q(conn, "SELECT id FROM users WHERE is_admin = 1 ORDER BY id").fetchall()]
    for extra in admins[1:]:
        _q(conn, "UPDATE users SET is_admin = 0 WHERE id = :i", i=extra)


def upgrade() -> None:
    op.create_table(
        'plaid_credentials',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('name', sa.String(), nullable=False),
        sa.Column('client_id_encrypted', sa.String(), nullable=False),
        sa.Column('secret_encrypted', sa.String(), nullable=False),
        sa.Column('env', sa.String(), nullable=False, server_default='sandbox'),
        sa.Column('created_at', sa.DateTime(), server_default=sa.text('CURRENT_TIMESTAMP')),
        sa.UniqueConstraint('name', name='uq_plaid_credential_name'),
    )
    op.create_index('ix_plaid_credentials_id', 'plaid_credentials', ['id'])
    op.create_table(
        'ledger_join_requests',
        sa.Column('id', sa.Integer(), primary_key=True),
        sa.Column('ledger_id', sa.Integer(), nullable=False),
        sa.Column('user_id', sa.Integer(), nullable=False),
        sa.Column('status', sa.String(), nullable=False, server_default='pending'),
        sa.Column('created_at', sa.DateTime(), server_default=sa.text('CURRENT_TIMESTAMP')),
        sa.Column('resolved_at', sa.DateTime(), nullable=True),
        sa.ForeignKeyConstraint(['ledger_id'], ['ledgers.id'], ondelete='CASCADE'),
        sa.ForeignKeyConstraint(['user_id'], ['users.id'], ondelete='CASCADE'),
    )
    op.create_index('ix_ledger_join_requests_ledger_id', 'ledger_join_requests', ['ledger_id'])
    op.create_index('ix_ledger_join_requests_user_id', 'ledger_join_requests', ['user_id'])

    with op.batch_alter_table('ledgers', schema=None) as b:
        b.add_column(sa.Column('is_default', sa.Boolean(), nullable=False, server_default='0'))
        b.add_column(sa.Column('plaid_credential_id', sa.Integer(), nullable=True))
        b.add_column(sa.Column('expense_mode', sa.String(), nullable=False, server_default='manual'))
        b.create_foreign_key('fk_ledgers_plaid_credential', 'plaid_credentials', ['plaid_credential_id'], ['id'],
                             ondelete='SET NULL')
    with op.batch_alter_table('users', schema=None) as b:
        b.add_column(sa.Column('last_ledger_id', sa.Integer(), nullable=True))
        b.create_foreign_key('fk_users_last_ledger', 'ledgers', ['last_ledger_id'], ['id'], ondelete='SET NULL')
    with op.batch_alter_table('plaid_items', schema=None) as b:
        b.add_column(sa.Column('credential_id', sa.Integer(), nullable=True))
        b.create_foreign_key('fk_plaid_items_credential', 'plaid_credentials', ['credential_id'], ['id'],
                             ondelete='SET NULL')
    with op.batch_alter_table('user_invites', schema=None) as b:
        b.add_column(sa.Column('ledger_ids', sa.String(), nullable=True))
    with op.batch_alter_table('ledger_members', schema=None) as b:
        b.drop_constraint('uq_ledger_member_user', type_='unique')
        b.create_unique_constraint('uq_ledger_member', ['ledger_id', 'user_id'])
    for table in ROOT_TABLES:
        with op.batch_alter_table(table, schema=None) as b:
            b.add_column(sa.Column('ledger_id', sa.Integer(), nullable=True))

    _migrate_data(op.get_bind())

    for table, spec in ROOT_TABLES.items():
        with op.batch_alter_table(table, schema=None) as b:
            b.alter_column('ledger_id', existing_type=sa.Integer(), nullable=False)
            b.create_foreign_key(f'fk_{table}_ledger', 'ledgers', ['ledger_id'], ['id'], ondelete='CASCADE')
            b.create_index(f'ix_{table}_ledger_id', ['ledger_id'])
            if spec:
                old, new, cols = spec
                b.drop_constraint(old, type_='unique')
                b.create_unique_constraint(new, cols)

    op.create_index('uq_single_admin', 'users', ['is_admin'], unique=True, sqlite_where=sa.text('is_admin = 1'))


def downgrade() -> None:
    op.drop_index('uq_single_admin', table_name='users')
    for table, spec in ROOT_TABLES.items():
        with op.batch_alter_table(table, schema=None) as b:
            if spec:
                old, new, cols = spec
                b.drop_constraint(new, type_='unique')
                b.create_unique_constraint(old, OLD_UNIQUE_COLS[table])
            b.drop_index(f'ix_{table}_ledger_id')
            b.drop_constraint(f'fk_{table}_ledger', type_='foreignkey')
            b.drop_column('ledger_id')
    conn = op.get_bind()
    # A user can only be in one ledger again: keep the lowest-id membership.
    _q(conn, "DELETE FROM ledger_members WHERE id NOT IN (SELECT MIN(id) FROM ledger_members GROUP BY user_id)")
    with op.batch_alter_table('ledger_members', schema=None) as b:
        b.drop_constraint('uq_ledger_member', type_='unique')
        b.create_unique_constraint('uq_ledger_member_user', ['user_id'])
    with op.batch_alter_table('user_invites', schema=None) as b:
        b.drop_column('ledger_ids')
    with op.batch_alter_table('plaid_items', schema=None) as b:
        b.drop_constraint('fk_plaid_items_credential', type_='foreignkey')
        b.drop_column('credential_id')
    with op.batch_alter_table('users', schema=None) as b:
        b.drop_constraint('fk_users_last_ledger', type_='foreignkey')
        b.drop_column('last_ledger_id')
    with op.batch_alter_table('ledgers', schema=None) as b:
        b.drop_constraint('fk_ledgers_plaid_credential', type_='foreignkey')
        b.drop_column('plaid_credential_id')
        b.drop_column('expense_mode')
        b.drop_column('is_default')
    op.drop_table('ledger_join_requests')
    op.drop_table('plaid_credentials')
