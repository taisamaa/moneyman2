from sqlalchemy import Column, String

from core.database import Base


class InstanceSettingModel(Base):
    """Generic runtime key/value settings store, instance-wide (no user_id) —
    for configuration that belongs to the whole self-hosted server, not any
    one user. First (only, so far) use: SMTP settings (services/email_
    service.py) — one outbound mail relay for the whole instance, unlike the
    per-user AppSettingModel store (Plaid credentials, price API key), where
    each user brings their own. Admin-only to read/write (see
    services/instance_settings_service.py).
    """

    __tablename__ = "instance_settings"

    key = Column(String, primary_key=True)
    value = Column(String, nullable=True)
