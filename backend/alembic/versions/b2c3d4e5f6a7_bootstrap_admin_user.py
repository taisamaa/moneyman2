"""bootstrap the first admin user (data migration)

Reads BOOTSTRAP_ADMIN_USERNAME/BOOTSTRAP_ADMIN_PASSWORD if set, else
generates a random password and logs it once. Idempotent — skips if any
user already exists, so re-running `alembic upgrade` after a partial
failure never creates a second bootstrap admin.

Revision ID: b2c3d4e5f6a7
Revises: a1b2c3d4e5f6
Create Date: 2026-08-07 00:05:00.000000

"""
import logging
import os
import secrets
from typing import Sequence, Union

import sqlalchemy as sa
from alembic import op
from passlib.context import CryptContext

revision: str = 'b2c3d4e5f6a7'
down_revision: Union[str, Sequence[str], None] = 'a1b2c3d4e5f6'
branch_labels: Union[str, Sequence[str], None] = None
depends_on: Union[str, Sequence[str], None] = None

logger = logging.getLogger("alembic.bootstrap_admin")

_users = sa.table(
    'users',
    sa.column('id', sa.Integer),
    sa.column('username', sa.String),
    sa.column('hashed_password', sa.String),
    sa.column('is_admin', sa.Boolean),
    sa.column('is_active', sa.Boolean),
    sa.column('must_change_password', sa.Boolean),
    sa.column('mfa_enabled', sa.Boolean),
    sa.column('plaid_env', sa.String),
)


def upgrade() -> None:
    conn = op.get_bind()
    existing = conn.execute(sa.select(sa.func.count()).select_from(_users)).scalar()
    if existing:
        return  # already bootstrapped (fresh install or re-run after a partial failure)

    username = os.environ.get("BOOTSTRAP_ADMIN_USERNAME", "admin")
    password = os.environ.get("BOOTSTRAP_ADMIN_PASSWORD")
    if not password:
        # Never a fixed, publicly known password: the port may be reachable before the operator signs in. A random one is
        # logged once, and the account must change it at first sign-in (must_change_password below).
        password = secrets.token_urlsafe(16)
        logger.warning(
            "No BOOTSTRAP_ADMIN_PASSWORD set — generated a one-time password for the bootstrap admin "
            "account '%s': %s   Sign in with it and choose a new password straight away.",
            username, password,
        )

    hashed = CryptContext(schemes=["argon2"]).hash(password)
    conn.execute(
        sa.insert(_users).values(
            username=username,
            hashed_password=hashed,
            is_admin=True,
            is_active=True,
            must_change_password=True,
            mfa_enabled=False,
            plaid_env="sandbox",
        )
    )


def downgrade() -> None:
    # One-directional: by the time this runs, other tables' rows may already
    # reference this user (via later migrations' backfill). Deleting it here
    # would orphan them. No-op — matches this repo's existing convention for
    # one-directional data migrations.
    pass
