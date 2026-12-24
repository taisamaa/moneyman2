"""Registration is admin-gated: only admin_create_user creates rows in
UserModel — there is no public self-signup endpoint. See auth_router.py.
"""
from datetime import datetime, timedelta, timezone
from typing import Optional

from fastapi import HTTPException, status
from sqlalchemy.orm import Session

from core import rate_limit, security
from core.config import JWT_REFRESH_TOKEN_DAYS
from models.mfa_recovery_code import MfaRecoveryCodeModel
from models.refresh_token import RefreshTokenModel
from models.user import UserModel
from services import ledger_service


# A refresh token that is presented again within this many seconds of being used is a client retry or a double tap, not a theft:
# it is refused, but the account's other sessions are left alone.
REFRESH_REPLAY_GRACE_SECONDS = 15


def require_strong_password(password: str, username: Optional[str] = None) -> None:
    problem = security.check_password_strength(password, username)
    if problem:
        raise HTTPException(status.HTTP_422_UNPROCESSABLE_ENTITY, problem)


def revoke_refresh_tokens(db: Session, user_id: int, except_raw_token: Optional[str] = None) -> None:
    """Sign a user out everywhere (optionally keeping the one session that is making this request)."""
    query = db.query(RefreshTokenModel).filter(RefreshTokenModel.user_id == user_id, RefreshTokenModel.revoked_at.is_(None))
    if except_raw_token:
        query = query.filter(RefreshTokenModel.token_hash != security.hash_refresh_token(except_raw_token))
    query.update({"revoked_at": datetime.now(timezone.utc)}, synchronize_session=False)


def authenticate_user(db: Session, username: str, password: str) -> UserModel:
    key = (username or "").strip().lower()
    rate_limit.login_failures.check(key)
    user = db.query(UserModel).filter(UserModel.username == username).first()
    if user is None or not user.is_active:
        # Same work as a real check, so the response time doesn't reveal which usernames exist.
        security.burn_password_check(password)
        ok = False
    else:
        ok = security.verify_password(password, user.hashed_password)
    if not ok:
        rate_limit.login_failures.record_failure(key)
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Invalid username or password.")
    rate_limit.login_failures.reset(key)
    return user


def issue_tokens(db: Session, user: UserModel) -> tuple[str, str]:
    access_token = security.create_access_token(user.id)
    raw_refresh = security.create_refresh_token_value()
    db.add(
        RefreshTokenModel(
            user_id=user.id,
            token_hash=security.hash_refresh_token(raw_refresh),
            expires_at=datetime.now(timezone.utc) + timedelta(days=JWT_REFRESH_TOKEN_DAYS),
        )
    )
    db.commit()
    return access_token, raw_refresh


def login(db: Session, username: str, password: str):
    """Returns either (access_token, refresh_token, user) or a challenge_token
    string if the user has MFA enabled — auth_router decides the response shape.
    """
    user = authenticate_user(db, username, password)
    if not user.mfa_enabled:
        access_token, refresh_token = issue_tokens(db, user)
        return access_token, refresh_token, user
    return security.create_mfa_challenge_token(user.id), None, None


def verify_mfa_challenge(db: Session, challenge_token: str, totp_code: str) -> tuple[str, str, UserModel]:
    try:
        payload = security.decode_token(challenge_token, security.TOKEN_TYPE_MFA_CHALLENGE)
    except security.TokenError as e:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, str(e)) from e

    user = db.query(UserModel).filter(UserModel.id == int(payload["sub"])).first()
    if user is None or not user.is_active:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "User not found or inactive.")

    key = f"user:{user.id}"
    rate_limit.mfa_failures.check(key)

    step = security.match_totp_step(_decrypt_mfa_secret(user), totp_code, user.mfa_last_step)
    if step is not None:
        user.mfa_last_step = step   # this code (and any older one) can't be used again
        db.commit()
        rate_limit.mfa_failures.reset(key)
        access_token, refresh_token = issue_tokens(db, user)
        return access_token, refresh_token, user

    if _consume_recovery_code(db, user, totp_code):
        rate_limit.mfa_failures.reset(key)
        access_token, refresh_token = issue_tokens(db, user)
        return access_token, refresh_token, user

    rate_limit.mfa_failures.record_failure(key)
    raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Invalid MFA code.")


def refresh_access_token(db: Session, raw_refresh_token: str) -> tuple[str, str]:
    token_hash = security.hash_refresh_token(raw_refresh_token)
    row = db.query(RefreshTokenModel).filter(RefreshTokenModel.token_hash == token_hash).first()
    now = datetime.now(timezone.utc)
    if row is not None and row.rotated_at is not None:
        # A token that a refresh already used up is being presented again. Right after, that is a retry; later it means a copy
        # of it is in someone else's hands, so every session of that account is ended. (A token that was merely logged out or
        # revoked by a password change is just refused; it says nothing about the sessions that came after.)
        rotated_at = row.rotated_at if row.rotated_at.tzinfo else row.rotated_at.replace(tzinfo=timezone.utc)
        if (now - rotated_at).total_seconds() > REFRESH_REPLAY_GRACE_SECONDS and row.expires_at.replace(tzinfo=timezone.utc) >= now:
            revoke_refresh_tokens(db, row.user_id)
            db.commit()
    if row is None or row.revoked_at is not None or row.expires_at.replace(tzinfo=timezone.utc) < now:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Refresh token is invalid, expired, or revoked.")

    user = db.query(UserModel).filter(UserModel.id == row.user_id).first()
    if user is None or not user.is_active:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "User not found or inactive.")

    # Rotate: revoke the used token and issue a fresh pair. A replay of this
    # same raw token again will find revoked_at set and be rejected — the
    # signal that a refresh token was stolen and used twice.
    row.revoked_at = now
    row.rotated_at = now
    db.commit()
    return issue_tokens(db, user)


def logout(db: Session, raw_refresh_token: str) -> None:
    token_hash = security.hash_refresh_token(raw_refresh_token)
    row = db.query(RefreshTokenModel).filter(RefreshTokenModel.token_hash == token_hash).first()
    if row and row.revoked_at is None:
        row.revoked_at = datetime.now(timezone.utc)
        db.commit()


def change_password(
    db: Session, user: UserModel, current_password: str, new_password: str, keep_refresh_token: Optional[str] = None
) -> None:
    """Every other signed-in device is signed out; `keep_refresh_token` (the caller's own) keeps this one."""
    key = f"pw:{user.id}"
    rate_limit.login_failures.check(key)
    if not security.verify_password(current_password, user.hashed_password):
        rate_limit.login_failures.record_failure(key)
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Current password is incorrect.")
    rate_limit.login_failures.reset(key)
    require_strong_password(new_password, user.username)
    user.hashed_password = security.hash_password(new_password)
    user.must_change_password = False
    user.password_changed_at = datetime.utcnow()
    user.password_reminder_sent_at = None
    revoke_refresh_tokens(db, user.id, except_raw_token=keep_refresh_token)
    db.commit()


# -------------------------------------------------------------------------
# MFA enrollment
# -------------------------------------------------------------------------
def _decrypt_mfa_secret(user: UserModel) -> str:
    from core import crypto

    if not user.mfa_secret_encrypted:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "MFA is not enrolled for this user.")
    return crypto.decrypt(user.mfa_secret_encrypted)


def enroll_mfa(db: Session, user: UserModel) -> tuple[str, list[str]]:
    """Generates a new TOTP secret + recovery codes, stored but NOT yet
    active (mfa_enabled stays False until confirm_mfa verifies a code).
    """
    from core import crypto

    if user.mfa_enabled:
        # Re-enrolling would swap the live secret and delete the recovery codes on an access token alone (no password, no
        # second factor), locking the owner out or handing the second factor to whoever holds a stolen token. Turning MFA off
        # asks for the password; do that first.
        raise HTTPException(status.HTTP_409_CONFLICT, "MFA is already enabled. Disable it first to enroll a new authenticator.")
    secret = security.generate_totp_secret()
    user.mfa_secret_encrypted = crypto.encrypt(secret)
    user.mfa_last_step = None
    db.query(MfaRecoveryCodeModel).filter(MfaRecoveryCodeModel.user_id == user.id).delete()
    codes = security.generate_recovery_codes()
    for code in codes:
        db.add(MfaRecoveryCodeModel(user_id=user.id, code_hash=security.hash_recovery_code(code)))
    db.commit()
    return security.build_provisioning_uri(secret, user.username), codes


def confirm_mfa(db: Session, user: UserModel, totp_code: str) -> None:
    step = security.match_totp_step(_decrypt_mfa_secret(user), totp_code, user.mfa_last_step)
    if step is None:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "Invalid MFA code.")
    user.mfa_enabled = True
    user.mfa_last_step = step
    db.commit()


def disable_mfa(db: Session, user: UserModel, password: str) -> None:
    if not security.verify_password(password, user.hashed_password):
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Password is incorrect.")
    user.mfa_enabled = False
    user.mfa_secret_encrypted = None
    user.mfa_last_step = None
    db.query(MfaRecoveryCodeModel).filter(MfaRecoveryCodeModel.user_id == user.id).delete()
    db.commit()


def _consume_recovery_code(db: Session, user: UserModel, code: str) -> bool:
    rows = (
        db.query(MfaRecoveryCodeModel)
        .filter(MfaRecoveryCodeModel.user_id == user.id, MfaRecoveryCodeModel.used_at.is_(None))
        .all()
    )
    for row in rows:
        if security.verify_recovery_code(code, row.code_hash):
            row.used_at = datetime.now(timezone.utc)
            db.commit()
            return True
    return False


# -------------------------------------------------------------------------
# Admin user management
# -------------------------------------------------------------------------
def admin_create_user(
    db: Session,
    username: str,
    email: Optional[str],
    password: Optional[str],
    ledger_ids: Optional[list] = None,
) -> tuple[UserModel, str]:
    """Create a (non-admin) user and put them in `ledger_ids` — default: the default ledger. There is
    exactly one admin per instance; hand the role over with transfer_admin."""
    if db.query(UserModel).filter(UserModel.username == username).first():
        raise HTTPException(status.HTTP_409_CONFLICT, "Username already taken.")

    if password:
        require_strong_password(password, username)
    temp_password = password or security.generate_temp_password()
    user = UserModel(
        username=username,
        email=email,
        hashed_password=security.hash_password(temp_password),
        is_admin=False,
        must_change_password=True,
        password_changed_at=datetime.utcnow(),
    )
    db.add(user)
    db.flush()  # populate user.id before joining ledgers
    ledger_service.join_new_user(db, user, ledger_ids)
    db.commit()
    db.refresh(user)
    return user, temp_password


def admin_update_user(
    db: Session,
    target: UserModel,
    is_active: Optional[bool],
    reset_password: bool,
) -> tuple[UserModel, Optional[str]]:
    if is_active is not None:
        target.is_active = is_active

    temp_password = None
    if reset_password:
        temp_password = security.generate_temp_password()
        target.hashed_password = security.hash_password(temp_password)
        target.must_change_password = True
        target.password_changed_at = datetime.utcnow()
        target.password_reminder_sent_at = None
        db.query(RefreshTokenModel).filter(
            RefreshTokenModel.user_id == target.id, RefreshTokenModel.revoked_at.is_(None)
        ).update({"revoked_at": datetime.now(timezone.utc)})

    db.commit()
    db.refresh(target)
    return target, temp_password


def transfer_admin(db: Session, admin: UserModel, target_id: int) -> UserModel:
    """Hand the (single) admin role to another active user; the current admin becomes a regular user.
    Demote-then-promote inside one transaction, because the database allows only one admin at a time."""
    if target_id == admin.id:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "You're already the admin.")
    target = db.query(UserModel).filter(UserModel.id == target_id).first()
    if target is None or not target.is_active:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "User not found.")
    admin.is_admin = False
    db.flush()
    target.is_admin = True
    db.commit()
    db.refresh(target)
    return target
