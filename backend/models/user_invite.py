from sqlalchemy import Boolean, Column, DateTime, ForeignKey, Integer, String
from sqlalchemy.sql import func

from core.database import Base


class UserInviteModel(Base):
    """A one-time link an admin generates so someone can create their own
    account (self-chosen username/password) instead of an admin creating it
    for them. Only `token_hash` (SHA-256, via core.security.hash_refresh_token
    — same primitive as RefreshTokenModel) is stored; the raw token is
    returned to the admin exactly once, at creation time, and embedded in the
    QR code / deep link shown in Settings → Administration → Manage users.

    `used_at`/`used_by_user_id` are set atomically with the new user's
    creation (services/invite_service.py's accept_invite), guarded by a
    `WHERE used_at IS NULL` conditional update, so two concurrent redemptions
    of the same token can't both succeed.
    """

    __tablename__ = "user_invites"

    id = Column(Integer, primary_key=True, index=True)
    token_hash = Column(String, nullable=False, unique=True, index=True)
    created_by_user_id = Column(Integer, ForeignKey("users.id", ondelete="SET NULL"), nullable=True)
    is_admin = Column(Boolean, nullable=False, default=False)  # legacy: always False since v0.10.2 (one admin per instance)
    # JSON list of ledger ids the invitee joins on accepting; NULL = the default ledger.
    ledger_ids = Column(String, nullable=True)
    expires_at = Column(DateTime, nullable=False)
    revoked_at = Column(DateTime, nullable=True)
    used_at = Column(DateTime, nullable=True)
    used_by_user_id = Column(Integer, ForeignKey("users.id", ondelete="SET NULL"), nullable=True)
    created_at = Column(DateTime, server_default=func.now())
