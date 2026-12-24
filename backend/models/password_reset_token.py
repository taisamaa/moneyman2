from sqlalchemy import Column, DateTime, ForeignKey, Integer, String
from sqlalchemy.sql import func

from core.database import Base


class PasswordResetTokenModel(Base):
    """A one-time, short-lived link for self-service "forgot password" —
    same shape as UserInviteModel (only token_hash, via core.security.
    hash_refresh_token, is stored; the raw token is emailed exactly once and
    never persisted), but a much shorter expiry (see services/email_service.
    py's RESET_TOKEN_EXPIRY_HOURS) since this authorizes a live account
    takeover of an EXISTING account, not just new-account creation.
    """

    __tablename__ = "password_reset_tokens"

    id = Column(Integer, primary_key=True, index=True)
    token_hash = Column(String, nullable=False, unique=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False)
    expires_at = Column(DateTime, nullable=False)
    used_at = Column(DateTime, nullable=True)
    created_at = Column(DateTime, server_default=func.now())
