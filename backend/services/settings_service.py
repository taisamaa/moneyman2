"""Runtime app settings (key/value), incl. the market-price API credentials.

The price API provider + key are entered in-app (prompted on first use) and
stored here, taking precedence over the ``PRICE_API_*`` environment variables.
This keeps the "ask for it when you're about to use it" UX while still allowing
an env-based default for headless/dev setups.
"""

from typing import Optional

from sqlalchemy.orm import Session

from core import config
from models.app_setting import AppSettingModel

PRICE_PROVIDER_KEY = "price_api_provider"
PRICE_API_KEY = "price_api_key"


def get_setting(db: Session, key: str, user_id: int) -> Optional[str]:
    row = (
        db.query(AppSettingModel)
        .filter(AppSettingModel.key == key, AppSettingModel.user_id == user_id)
        .first()
    )
    return row.value if row else None


def set_setting(db: Session, key: str, value: Optional[str], user_id: int) -> None:
    row = (
        db.query(AppSettingModel)
        .filter(AppSettingModel.key == key, AppSettingModel.user_id == user_id)
        .first()
    )
    if row:
        row.value = value
    else:
        db.add(AppSettingModel(user_id=user_id, key=key, value=value))
    db.commit()


def get_price_credentials(db: Session, user_id: int) -> tuple[str, str]:
    """Return (provider, api_key), preferring DB settings over env defaults."""
    provider = get_setting(db, PRICE_PROVIDER_KEY, user_id) or config.PRICE_API_PROVIDER
    key = get_setting(db, PRICE_API_KEY, user_id)
    if key is None:
        key = config.PRICE_API_KEY
    return (provider or "twelvedata"), (key or "")


def price_api_configured(db: Session, user_id: int) -> bool:
    _, key = get_price_credentials(db, user_id)
    return bool(key)


def set_price_credentials(db: Session, provider: str, api_key: str, user_id: int) -> None:
    set_setting(db, PRICE_PROVIDER_KEY, provider, user_id)
    set_setting(db, PRICE_API_KEY, api_key, user_id)
