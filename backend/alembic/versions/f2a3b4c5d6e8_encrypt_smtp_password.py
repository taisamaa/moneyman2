"""encrypt the stored SMTP password

instance_settings.smtp_password was stored in plaintext. Seal an existing value with core.crypto (the same Fernet key as Plaid
secrets and MFA secrets). The value is left as it is, and the app still reads it and seals it the next time the SMTP settings are
saved, when there is no APP_ENCRYPTION_KEY, or when the key can't open something already encrypted in this database (a mistyped key
would otherwise lock the password away for good).

Revision ID: f2a3b4c5d6e8
Revises: e8f9a0b1c2d3
"""
import logging

import sqlalchemy as sa
from alembic import op

revision = "f2a3b4c5d6e8"
down_revision = "e8f9a0b1c2d3"
branch_labels = None
depends_on = None

logger = logging.getLogger("alembic.encrypt_smtp_password")
_PREFIX = "enc1:"

_settings = sa.table("instance_settings", sa.column("key", sa.String), sa.column("value", sa.Text))

# Values the same key already protects. If one is present, the configured key must open it.
_PROBES = (
    ("users", "mfa_secret_encrypted"),
    ("plaid_items", "access_token_encrypted"),
    ("plaid_credentials", "secret_encrypted"),
)


def _key_is_wrong(conn, crypto) -> bool:
    for table, column in _PROBES:
        try:
            row = conn.execute(sa.text(f"SELECT {column} FROM {table} WHERE {column} IS NOT NULL LIMIT 1")).first()
        except sa.exc.DBAPIError:
            continue
        if row and row[0]:
            try:
                crypto.decrypt(row[0])
            except ValueError:
                return True
            return False
    return False


def upgrade() -> None:
    from core import crypto

    conn = op.get_bind()
    row = conn.execute(sa.select(_settings.c.value).where(_settings.c.key == "smtp_password")).first()
    if row is None or not row[0] or row[0].startswith(_PREFIX):
        return
    try:
        if _key_is_wrong(conn, crypto):
            logger.warning(
                "APP_ENCRYPTION_KEY does not open the secrets already in this database, so the stored SMTP password was left as it is. "
                "Check the key; the password is sealed when next saved."
            )
            return
        sealed = _PREFIX + crypto.encrypt(row[0])
    except crypto.EncryptionKeyMissing:
        logger.warning("APP_ENCRYPTION_KEY is not set, so the stored SMTP password was left as it is; it is sealed when next saved.")
        return
    conn.execute(sa.update(_settings).where(_settings.c.key == "smtp_password").values(value=sealed))


def downgrade() -> None:
    # One-directional: an older build reads the column as plaintext, so unseal it back.
    from core import crypto

    conn = op.get_bind()
    row = conn.execute(sa.select(_settings.c.value).where(_settings.c.key == "smtp_password")).first()
    if row is None or not row[0] or not row[0].startswith(_PREFIX):
        return
    conn.execute(
        sa.update(_settings).where(_settings.c.key == "smtp_password").values(value=crypto.decrypt(row[0][len(_PREFIX):]))
    )
