from sqlalchemy import Column, DateTime, ForeignKey, Integer, String
from sqlalchemy.sql import func

from core.database import Base


class RefreshTokenModel(Base):
    """A server-tracked refresh token. Only the SHA-256 hash of the token is
    stored (never the raw value) — mirrors how access_token_encrypted works
    for Plaid, but hashed rather than reversibly encrypted since nothing
    needs to read a refresh token back out, only compare against it.

    Rotated on every use (services/auth_service.refresh_access_token issues
    a new row and sets revoked_at on this one) so a stolen-and-replayed old
    token is detectable, and revoked_at lets /api/auth/logout invalidate a
    session server-side — something a purely stateless JWT can't do.
    """

    __tablename__ = "refresh_tokens"

    id = Column(Integer, primary_key=True, index=True)
    user_id = Column(Integer, ForeignKey("users.id", ondelete="CASCADE"), nullable=False, index=True)
    token_hash = Column(String, nullable=False, unique=True, index=True)
    expires_at = Column(DateTime, nullable=False)
    revoked_at = Column(DateTime, nullable=True)
    # Set only when this token was used up by a refresh (as opposed to logged out or revoked by a password change). Presenting
    # a rotated token again, after the retry grace, is the sign that a copy of it was stolen.
    rotated_at = Column(DateTime, nullable=True)
    created_at = Column(DateTime, server_default=func.now())
