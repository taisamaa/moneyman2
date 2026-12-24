from sqlalchemy import Column, DateTime, ForeignKey, Integer, String
from sqlalchemy.sql import func

from core.database import Base


class MfaRecoveryCodeModel(Base):
    """A one-time TOTP-bypass code, generated in a batch when a user enables
    MFA (services/auth_service.enroll_mfa). Only the hash is stored (same
    hasher as passwords); used_at is set the first time a code is redeemed
    so it can never be replayed.
    """

    __tablename__ = "mfa_recovery_codes"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    code_hash = Column(String, nullable=False)
    used_at = Column(DateTime, nullable=True)
    created_at = Column(DateTime, server_default=func.now())
