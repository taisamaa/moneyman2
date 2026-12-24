from sqlalchemy import Column, ForeignKey, Integer, String

from core.database import Base


class AppSettingModel(Base):
    """Generic runtime key/value settings store, scoped per user.

    Used for configuration the user enters *inside the app* rather than via
    environment variables — e.g. the market-price API provider and key, which a
    professional app prompts for in-context on first use rather than requiring a
    .env edit. Values are stored as strings, in plaintext — acceptable for
    these particular secrets (a third-party read-only market-data API key) on
    a self-hosted app where each user's own settings are already isolated by
    user_id. Plaid access tokens are a materially higher stakes credential
    (direct bank access) and are NOT stored here — see
    PlaidItemModel.access_token_encrypted / core/plaid_crypto.py. Primary key
    is (user_id, key) — every user has their own independent key/value space.
    """

    __tablename__ = "app_settings"

    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), primary_key=True)
    key = Column(String, primary_key=True)
    value = Column(String, nullable=True)
