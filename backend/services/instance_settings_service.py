"""Instance-wide runtime settings (key/value) — currently just SMTP. See
models/instance_setting.py for why this is a separate store from the
per-user AppSettingModel one (services/settings_service.py).
"""
import logging
from typing import Optional

from sqlalchemy.orm import Session

from core import crypto
from models.instance_setting import InstanceSettingModel

logger = logging.getLogger(__name__)

SMTP_HOST = "smtp_host"
SMTP_PORT = "smtp_port"
SMTP_USERNAME = "smtp_username"
SMTP_PASSWORD = "smtp_password"
SMTP_FROM_ADDRESS = "smtp_from_address"
# "none" | "starttls" | "ssl"
SMTP_ENCRYPTION = "smtp_encryption"

# The SMTP password is a live credential for the admin's mail relay, so it is stored encrypted (like Plaid secrets and MFA secrets,
# see core/crypto.py): a leaked SQLite file or backup must not hand it over. The prefix marks a sealed value; a value without it is
# a pre-encryption row, still readable, and sealed by the migration (or the next save).
_SEALED_PREFIX = "enc1:"


def _seal(raw: str) -> str:
    return _SEALED_PREFIX + crypto.encrypt(raw)


def _unseal(stored: str) -> str:
    if not stored.startswith(_SEALED_PREFIX):
        return stored
    try:
        return crypto.decrypt(stored[len(_SEALED_PREFIX):])
    except ValueError:
        logger.warning("The stored SMTP password could not be decrypted (APP_ENCRYPTION_KEY changed?). Re-enter it in Admin > Email.")
        return ""


_SMTP_KEYS = (SMTP_HOST, SMTP_PORT, SMTP_USERNAME, SMTP_PASSWORD, SMTP_FROM_ADDRESS, SMTP_ENCRYPTION)


def get_setting(db: Session, key: str) -> Optional[str]:
    row = db.query(InstanceSettingModel).filter(InstanceSettingModel.key == key).first()
    return row.value if row else None


def set_setting(db: Session, key: str, value: Optional[str]) -> None:
    row = db.query(InstanceSettingModel).filter(InstanceSettingModel.key == key).first()
    if row:
        row.value = value
    else:
        db.add(InstanceSettingModel(key=key, value=value))


class SmtpSettings:
    def __init__(self, host: str, port: int, username: str, password: str, from_address: str, encryption: str):
        self.host = host
        self.port = port
        self.username = username
        self.password = password
        self.from_address = from_address
        self.encryption = encryption


def get_smtp_settings(db: Session) -> Optional[SmtpSettings]:
    """None when SMTP isn't configured at all (host or from_address blank —
    the two fields nothing can be sent without). Individual callers decide
    what "not configured" means for their own flow (see email_service.py)."""
    host = get_setting(db, SMTP_HOST)
    from_address = get_setting(db, SMTP_FROM_ADDRESS)
    if not host or not from_address:
        return None
    port_raw = get_setting(db, SMTP_PORT)
    return SmtpSettings(
        host=host,
        port=int(port_raw) if port_raw else 587,
        username=get_setting(db, SMTP_USERNAME) or "",
        password=_unseal(get_setting(db, SMTP_PASSWORD) or ""),
        from_address=from_address,
        encryption=get_setting(db, SMTP_ENCRYPTION) or "starttls",
    )


def is_email_configured(db: Session) -> bool:
    return get_smtp_settings(db) is not None


def set_smtp_settings(
    db: Session, host: str, port: int, username: str, password: str, from_address: str, encryption: str,
) -> None:
    set_setting(db, SMTP_HOST, host)
    set_setting(db, SMTP_PORT, str(port))
    set_setting(db, SMTP_USERNAME, username)
    # A blank password means "leave the stored one unchanged" rather than
    # "clear it" — GET /admin/email-settings deliberately never echoes the
    # password back (see EmailSettingsResponse), so re-submitting the form
    # after only changing e.g. the host would otherwise silently wipe it.
    if password:
        set_setting(db, SMTP_PASSWORD, _seal(password))
    set_setting(db, SMTP_FROM_ADDRESS, from_address)
    set_setting(db, SMTP_ENCRYPTION, encryption)
    db.commit()
