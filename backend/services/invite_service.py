"""Self-service account creation via one-time invite tokens an admin
generates (see models/user_invite.py for the storage model + design notes).
"""
import json
from datetime import datetime, timedelta, timezone
from typing import Optional

from fastapi import HTTPException, status
from sqlalchemy.orm import Session

from core import security
from models.user import UserModel
from models.user_invite import UserInviteModel
from services import auth_service, ledger_service

INVITE_EXPIRY_HOURS = 72


def create_invite(
    db: Session, created_by: UserModel, ledger_ids: Optional[list] = None
) -> tuple[UserInviteModel, str]:
    """One-time invite. `ledger_ids`: the ledgers the invitee joins on accepting (default: the default
    ledger). An invite never creates an admin — there is exactly one per instance."""
    ids = list(dict.fromkeys(ledger_ids or []))
    for lid in ids:
        ledger_service.get_ledger(db, lid)
    raw_token = security.create_refresh_token_value()
    invite = UserInviteModel(
        token_hash=security.hash_refresh_token(raw_token),
        created_by_user_id=created_by.id,
        is_admin=False,
        ledger_ids=json.dumps(ids) if ids else None,
        expires_at=datetime.now(timezone.utc) + timedelta(hours=INVITE_EXPIRY_HOURS),
    )
    db.add(invite)
    db.commit()
    db.refresh(invite)
    return invite, raw_token


def _status_of(invite: UserInviteModel, now: datetime) -> str:
    if invite.used_at is not None:
        return "used"
    if invite.revoked_at is not None:
        return "revoked"
    if invite.expires_at.replace(tzinfo=timezone.utc) < now:
        return "expired"
    return "pending"


def list_invites(db: Session) -> list[dict]:
    now = datetime.now(timezone.utc)
    invites = db.query(UserInviteModel).order_by(UserInviteModel.created_at.desc()).all()
    return [
        {
            "id": inv.id,
            "ledger_ids": json.loads(inv.ledger_ids) if inv.ledger_ids else [],
            "status": _status_of(inv, now),
            "expires_at": inv.expires_at,
            "used_at": inv.used_at,
            "revoked_at": inv.revoked_at,
            "created_at": inv.created_at,
        }
        for inv in invites
    ]


def revoke_invite(db: Session, invite_id: int) -> None:
    invite = db.query(UserInviteModel).filter(UserInviteModel.id == invite_id).first()
    if invite is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Invite not found.")
    if invite.revoked_at is None:
        invite.revoked_at = datetime.now(timezone.utc)
        db.commit()


def _find_by_raw_token(db: Session, raw_token: str) -> Optional[UserInviteModel]:
    token_hash = security.hash_refresh_token(raw_token)
    return db.query(UserInviteModel).filter(UserInviteModel.token_hash == token_hash).first()


def get_invite_status(db: Session, raw_token: str) -> dict:
    invite = _find_by_raw_token(db, raw_token)
    if invite is None:
        return {"valid": False, "reason": "not_found"}

    now = datetime.now(timezone.utc)
    state = _status_of(invite, now)
    if state != "pending":
        return {"valid": False, "reason": state}
    return {"valid": True, "expires_at": invite.expires_at}


def accept_invite(db: Session, raw_token: str, username: str, password: str) -> UserModel:
    invite = _find_by_raw_token(db, raw_token)
    if invite is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Invite not found.")

    now = datetime.now(timezone.utc)
    state = _status_of(invite, now)
    if state != "pending":
        raise HTTPException(status.HTTP_400_BAD_REQUEST, f"This invite is {state}.")

    if db.query(UserModel).filter(UserModel.username == username).first():
        raise HTTPException(status.HTTP_409_CONFLICT, "Username already taken.")
    auth_service.require_strong_password(password, username)

    user = UserModel(
        username=username,
        hashed_password=security.hash_password(password),
        is_admin=False,
        is_active=True,
        must_change_password=False,  # self-chosen password, no forced change needed
        password_changed_at=datetime.now(timezone.utc).replace(tzinfo=None),
    )
    db.add(user)
    db.flush()  # populate user.id before joining ledgers
    ledger_service.join_new_user(db, user, json.loads(invite.ledger_ids) if invite.ledger_ids else None)

    # Guard against a concurrent redemption of the same token: only mark it
    # used if it's still unused at this point (the earlier `state != pending`
    # check above is not itself atomic against a second in-flight request).
    updated = (
        db.query(UserInviteModel)
        .filter(UserInviteModel.id == invite.id, UserInviteModel.used_at.is_(None))
        .update({"used_at": now, "used_by_user_id": user.id})
    )
    if updated == 0:
        db.rollback()
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "This invite has already been used.")

    db.commit()
    db.refresh(user)
    return user


def issue_tokens_for_new_user(db: Session, user: UserModel) -> tuple[str, str]:
    """Auto-login right after accept_invite — reuses auth_service's own
    token-issuing helper so invite-created sessions behave identically to a
    normal login (same refresh-token tracking, rotation, etc.)."""
    return auth_service.issue_tokens(db, user)
