"""Self-service "forgot password" — a short-lived, one-time token emailed to
the account's own address. Same token-hashing primitive as invite_service.py
(only the hash is ever stored; the raw token is emailed exactly once), but a
much shorter expiry — this authorizes taking over an EXISTING account, not
creating a new one.
"""
import logging
from datetime import datetime, timedelta
from typing import Optional

from fastapi import BackgroundTasks, HTTPException, status
from sqlalchemy import func
from sqlalchemy.orm import Session

from urllib.parse import quote

from core import security
from models.password_reset_token import PasswordResetTokenModel
from models.refresh_token import RefreshTokenModel
from models.user import UserModel
from services import auth_service, email_service

logger = logging.getLogger(__name__)

RESET_TOKEN_EXPIRY_HOURS = 2


def request_password_reset(db: Session, email: str, base_url: str, background_tasks: Optional[BackgroundTasks] = None) -> None:
    """Always succeeds from the caller's point of view — the router returns
    200 regardless of whether `email` matches an account (standard anti-
    enumeration practice: a "no such email" response would let an attacker
    probe which addresses are registered). The SMTP send (which can take
    seconds) runs after the response, so a registered address doesn't answer
    measurably slower than an unknown one.

    `base_url` must be the operator's configured PUBLIC_BASE_URL (the router
    refuses to get here without it): this link authorizes taking over the
    account, so it must never be built from a caller-supplied Host header."""
    wanted = (email or "").strip().lower()
    if not wanted:
        return
    user = (
        db.query(UserModel)
        .filter(func.lower(UserModel.email) == wanted, UserModel.is_active.is_(True))
        .first()
    )
    if user is None:
        return
    from services import instance_settings_service
    if not instance_settings_service.is_email_configured(db):
        return
    to = user.email
    raw_token = create_reset_token(db, user)
    # Same "friendly redirect page" pattern as invite links
    # (main.py's GET /invite/{token} -> GET /reset-password/{token}),
    # not a raw moneyman:// link — see that page's own comment for why.
    reset_link = f"{base_url.rstrip('/')}/reset-password/{quote(raw_token, safe='')}"
    if background_tasks is not None:
        background_tasks.add_task(_send_reset_email, to, reset_link)
    else:
        _send_reset_email(to, reset_link)


def _send_reset_email(to: str, reset_link: str) -> None:
    """Own DB session: this runs after the request's session has closed."""
    from core.database import SessionLocal

    db = SessionLocal()
    try:
        email_service.send_password_reset_email(db, to, reset_link)
    except email_service.EmailSendError:
        # Best-effort — the endpoint already returned 200, so a transient SMTP failure
        # reveals nothing about the account.
        pass
    except Exception:
        logger.exception("Sending the password-reset email failed.")
    finally:
        db.close()


def create_reset_token(db: Session, user: UserModel) -> str:
    raw_token = security.create_refresh_token_value()
    db.add(
        PasswordResetTokenModel(
            token_hash=security.hash_refresh_token(raw_token),
            user_id=user.id,
            expires_at=datetime.utcnow() + timedelta(hours=RESET_TOKEN_EXPIRY_HOURS),
        )
    )
    db.commit()
    return raw_token


def _find_by_raw_token(db: Session, raw_token: str) -> Optional[PasswordResetTokenModel]:
    token_hash = security.hash_refresh_token(raw_token)
    return db.query(PasswordResetTokenModel).filter(PasswordResetTokenModel.token_hash == token_hash).first()


def _is_valid(row: Optional[PasswordResetTokenModel], now: datetime) -> bool:
    return row is not None and row.used_at is None and row.expires_at > now


def get_reset_token_status(db: Session, raw_token: str) -> dict:
    row = _find_by_raw_token(db, raw_token)
    now = datetime.utcnow()
    return {"valid": _is_valid(row, now)}


def reset_password(db: Session, raw_token: str, new_password: str) -> None:
    row = _find_by_raw_token(db, raw_token)
    now = datetime.utcnow()
    if not _is_valid(row, now):
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "This reset link is invalid or has expired.")

    user = db.query(UserModel).filter(UserModel.id == row.user_id).first()
    if user is None or not user.is_active:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "This reset link is invalid or has expired.")

    auth_service.require_strong_password(new_password, user.username)   # before the token is spent, so a weak try can be retried

    # Guard against a concurrent redemption of the same token, same pattern
    # as invite_service.accept_invite.
    updated = (
        db.query(PasswordResetTokenModel)
        .filter(PasswordResetTokenModel.id == row.id, PasswordResetTokenModel.used_at.is_(None))
        .update({"used_at": now})
    )
    if updated == 0:
        db.rollback()
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "This reset link has already been used.")

    user.hashed_password = security.hash_password(new_password)
    user.must_change_password = False
    user.password_changed_at = now
    user.password_reminder_sent_at = None
    # Every existing session is now invalid — same as an admin-triggered
    # reset (services/auth_service.py's admin_update_user).
    db.query(RefreshTokenModel).filter(
        RefreshTokenModel.user_id == user.id, RefreshTokenModel.revoked_at.is_(None)
    ).update({"revoked_at": now})
    db.commit()
