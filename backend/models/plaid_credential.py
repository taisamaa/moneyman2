from sqlalchemy import Column, DateTime, Integer, String
from sqlalchemy.sql import func

from core.database import Base


class PlaidCredentialModel(Base):
    """A named set of Plaid developer credentials, managed by the instance
    admin. A ledger points at one (LedgerModel.plaid_credential_id) — two
    ledgers pointing at the same row share keys; separate rows = separate
    keys. The default ledger with no set falls back to the PLAID_* env vars
    (docker compose). client_id/secret are Fernet-encrypted at rest, same as
    the per-user credentials this replaces."""

    __tablename__ = "plaid_credentials"

    id = Column(Integer, primary_key=True, index=True)
    name = Column(String, nullable=False, unique=True)
    client_id_encrypted = Column(String, nullable=False)
    secret_encrypted = Column(String, nullable=False)
    env = Column(String, nullable=False, default="sandbox")
    created_at = Column(DateTime, server_default=func.now())
