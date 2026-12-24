"""Ledgers — the unit of data ownership and access (v0.10.2, docs/LEDGERS.md).

A ledger owns everything financial; a user sees it only by being a MEMBER.
A user can be in several ledgers and switches between them in the app (the
client names the ledger on every request via X-Ledger-Id), or in none (they
get a "contact your admin" screen and can send a join request). The instance
admin creates/deletes ledgers and manages membership, but gets no access to a
ledger's contents unless added as a member like anyone else.

Exactly one ledger is the default: created with a fresh install, the one new
users join unless told otherwise (while it is the ONLY ledger, that means
every user is in it).
"""
from datetime import datetime
from typing import List, Optional

from fastapi import HTTPException, status
from sqlalchemy.orm import Session

from core.scope import Scope
from models.account import AccountModel
from models.ledger import LedgerJoinRequestModel, LedgerMemberModel, LedgerModel
from models.user import UserModel

DEFAULT_LEDGER_NAME = "Default"


# ── lookup ───────────────────────────────────────────────────────────────────

def get_default_ledger(db: Session) -> Optional[LedgerModel]:
    return db.query(LedgerModel).filter(LedgerModel.is_default.is_(True)).first()


def ensure_default_ledger(db: Session) -> LedgerModel:
    """The default ledger, creating it if none exists (a brand-new database).
    Does not commit — callers own the transaction."""
    ledger = get_default_ledger(db)
    if ledger is None:
        ledger = LedgerModel(name=DEFAULT_LEDGER_NAME, is_default=True, budget_year_start_month=1)
        db.add(ledger)
        db.flush()
    return ledger


def get_ledger(db: Session, ledger_id: int) -> LedgerModel:
    ledger = db.query(LedgerModel).filter(LedgerModel.id == ledger_id).first()
    if ledger is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Ledger not found.")
    return ledger


def member_ledger_ids(db: Session, user_id: int) -> List[int]:
    return [r[0] for r in db.query(LedgerMemberModel.ledger_id).filter(LedgerMemberModel.user_id == user_id).all()]


def member_user_ids(db: Session, ledger_id: int) -> List[int]:
    return [r[0] for r in db.query(LedgerMemberModel.user_id).filter(LedgerMemberModel.ledger_id == ledger_id).all()]


def is_member(db: Session, ledger_id: int, user_id: int) -> bool:
    return db.query(LedgerMemberModel).filter(
        LedgerMemberModel.ledger_id == ledger_id, LedgerMemberModel.user_id == user_id).first() is not None


def list_user_ledgers(db: Session, user_id: int) -> List[LedgerModel]:
    return (
        db.query(LedgerModel)
        .join(LedgerMemberModel, LedgerMemberModel.ledger_id == LedgerModel.id)
        .filter(LedgerMemberModel.user_id == user_id)
        .order_by(LedgerModel.is_default.desc(), LedgerModel.name.asc())
        .all()
    )


# ── resolving the active ledger ──────────────────────────────────────────────

def resolve_scope(db: Session, user: UserModel, requested_ledger_id: Optional[int]) -> Scope:
    """The ledger this request runs in. The client's choice (X-Ledger-Id) must be
    one the user belongs to — never trusted. With no choice: the ledger the
    user last switched to, else the default ledger if they're in it, else their
    first. A user in no ledger gets a 403 the app turns into the "contact your
    admin" screen."""
    mine = member_ledger_ids(db, user.id)
    if not mine:
        raise HTTPException(
            status.HTTP_403_FORBIDDEN,
            detail={"code": "no_ledger", "message": "You're not part of any ledger yet. Contact your admin to be added."},
        )
    if requested_ledger_id is not None:
        if requested_ledger_id not in mine:
            raise HTTPException(
                status.HTTP_403_FORBIDDEN,
                detail={"code": "not_a_member", "message": "You're not a member of that ledger."},
            )
        return Scope(user_id=user.id, ledger_id=requested_ledger_id)
    if user.last_ledger_id in mine:
        return Scope(user_id=user.id, ledger_id=user.last_ledger_id)
    default = get_default_ledger(db)
    if default is not None and default.id in mine:
        return Scope(user_id=user.id, ledger_id=default.id)
    return Scope(user_id=user.id, ledger_id=min(mine))


def scope_for_user(db: Session, user_id: int) -> Scope:
    """The user's default-resolved scope with no client choice — for code that
    runs outside a request (tests, one-off scripts). Requests use get_scope."""
    user = db.query(UserModel).filter(UserModel.id == user_id).first()
    if user is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "User not found.")
    return resolve_scope(db, user, None)


def activate(db: Session, user: UserModel, ledger_id: int) -> dict:
    """Remember `ledger_id` as the user's last-used ledger (the server-side
    fallback for a request that names none). Requests are still scoped by the
    header, so another device's switch never changes what this one writes to."""
    if not is_member(db, ledger_id, user.id):
        raise HTTPException(status.HTTP_403_FORBIDDEN, "You're not a member of that ledger.")
    user.last_ledger_id = ledger_id
    db.commit()
    return my_ledgers(db, user)


def my_ledgers(db: Session, user: UserModel) -> dict:
    ledgers = list_user_ledgers(db, user.id)
    active = None
    if ledgers:
        active = resolve_scope(db, user, None).ledger_id
    return {
        "ledgers": [{"id": l.id, "name": l.name, "is_default": l.is_default} for l in ledgers],
        "active_ledger_id": active,
        "pending_requests": [
            {"id": r.id, "ledger_id": r.ledger_id, "ledger_name": name, "status": r.status}
            for r, name in db.query(LedgerJoinRequestModel, LedgerModel.name)
            .join(LedgerModel, LedgerModel.id == LedgerJoinRequestModel.ledger_id)
            .filter(LedgerJoinRequestModel.user_id == user.id, LedgerJoinRequestModel.status == "pending").all()
        ],
    }


# ── accounts are reached through their ledger ────────────────────────────────

def ledger_account_ids(db: Session, ledger_id: int) -> List[int]:
    return [r[0] for r in db.query(AccountModel.id).filter(AccountModel.ledger_id == ledger_id).all()]


def account_ids(db: Session, scope: Scope) -> List[int]:
    return ledger_account_ids(db, scope.ledger_id)


def has_account(db: Session, account_id: int, scope: Scope) -> bool:
    return db.query(AccountModel.id).filter(
        AccountModel.id == account_id, AccountModel.ledger_id == scope.ledger_id).first() is not None


def require_account(db: Session, account_id: int, scope: Scope) -> AccountModel:
    """404s (not 403) whether the account doesn't exist or lives in another
    ledger — a cross-ledger id probe can't tell the two apart."""
    account = db.query(AccountModel).filter(
        AccountModel.id == account_id, AccountModel.ledger_id == scope.ledger_id).first()
    if account is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Account not found.")
    return account


# ── settings a member can change ─────────────────────────────────────────────

def view(db: Session, scope: Scope) -> dict:
    ledger = get_ledger(db, scope.ledger_id)
    members = (
        db.query(UserModel)
        .join(LedgerMemberModel, LedgerMemberModel.user_id == UserModel.id)
        .filter(LedgerMemberModel.ledger_id == ledger.id)
        .order_by(UserModel.username)
        .all()
    )
    return {
        "id": ledger.id,
        "name": ledger.name,
        "is_default": ledger.is_default,
        "budget_year_start_month": ledger.budget_year_start_month,
        "members": [{"user_id": m.id, "username": m.username, "is_me": m.id == scope.user_id} for m in members],
    }


def update_settings(db: Session, scope: Scope, budget_year_start_month: Optional[int] = None) -> dict:
    ledger = get_ledger(db, scope.ledger_id)
    if budget_year_start_month is not None:
        if not 1 <= budget_year_start_month <= 12:
            raise HTTPException(status.HTTP_400_BAD_REQUEST, "Budget year start month must be 1-12.")
        ledger.budget_year_start_month = budget_year_start_month
    db.commit()
    return view(db, scope)


# ── joining ──────────────────────────────────────────────────────────────────

def join_new_user(db: Session, user: UserModel, ledger_ids: Optional[List[int]] = None) -> None:
    """Put a newly created user into ledgers: the ones named, else the default
    ledger. (While there's only one ledger that is everyone's ledger.) Does not
    commit."""
    ids = list(dict.fromkeys(ledger_ids or []))
    if not ids:
        default = ensure_default_ledger(db)
        ids = [default.id]
    for lid in ids:
        get_ledger(db, lid)
        if not is_member(db, lid, user.id):
            db.add(LedgerMemberModel(ledger_id=lid, user_id=user.id))
    db.flush()


def requestable_ledgers(db: Session, user: UserModel) -> List[dict]:
    """Ledger NAMES a user can ask to join — only offered to a user who is in no
    ledger at all (everyone else is already placed by the admin). Names only,
    never contents."""
    if member_ledger_ids(db, user.id):
        return []
    return [{"id": l.id, "name": l.name} for l in db.query(LedgerModel).order_by(LedgerModel.name.asc()).all()]


def request_join(db: Session, user: UserModel, ledger_id: int) -> dict:
    if member_ledger_ids(db, user.id):
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "You're already part of a ledger. Ask your admin to add you to another.")
    get_ledger(db, ledger_id)
    existing = db.query(LedgerJoinRequestModel).filter(
        LedgerJoinRequestModel.ledger_id == ledger_id, LedgerJoinRequestModel.user_id == user.id,
        LedgerJoinRequestModel.status == "pending").first()
    if existing is None:
        db.add(LedgerJoinRequestModel(ledger_id=ledger_id, user_id=user.id, status="pending"))
        db.commit()
    return my_ledgers(db, user)


# ── admin: ledgers and membership (routers gate these to the admin) ──────────

def _clean_name(name: Optional[str]) -> str:
    name = (name or "").strip()
    if not name:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "Name cannot be empty.")
    return name


def _reject_duplicate_name(db: Session, name: str, exclude_id: Optional[int] = None) -> None:
    q = db.query(LedgerModel).filter(LedgerModel.name.ilike(name))
    if exclude_id is not None:
        q = q.filter(LedgerModel.id != exclude_id)
    if q.first():
        raise HTTPException(status.HTTP_400_BAD_REQUEST, f"A ledger named '{name}' already exists.")


def admin_list(db: Session) -> List[dict]:
    from models.plaid_credential import PlaidCredentialModel

    creds = {c.id: c.name for c in db.query(PlaidCredentialModel).all()}
    pending: dict = {}
    for (lid,) in db.query(LedgerJoinRequestModel.ledger_id).filter(LedgerJoinRequestModel.status == "pending").all():
        pending[lid] = pending.get(lid, 0) + 1
    out = []
    for l in db.query(LedgerModel).order_by(LedgerModel.is_default.desc(), LedgerModel.name.asc()).all():
        members = (
            db.query(UserModel).join(LedgerMemberModel, LedgerMemberModel.user_id == UserModel.id)
            .filter(LedgerMemberModel.ledger_id == l.id).order_by(UserModel.username).all()
        )
        out.append({
            "id": l.id, "name": l.name, "is_default": l.is_default,
            "members": [{"user_id": m.id, "username": m.username} for m in members],
            "plaid_credential_id": l.plaid_credential_id,
            "plaid_keys": creds.get(l.plaid_credential_id) if l.plaid_credential_id else ("Environment keys" if l.is_default else None),
            "pending_requests": pending.get(l.id, 0),
        })
    return out


def create_ledger(db: Session, name: str, created_by_user_id: int) -> dict:
    """A new, EMPTY ledger (the admin adds members afterwards) with its own copy of the
    starter categories and rules."""
    from services import expense_seed_service

    name = _clean_name(name)
    _reject_duplicate_name(db, name)
    ledger = LedgerModel(name=name, is_default=False, budget_year_start_month=1)
    db.add(ledger)
    db.flush()
    expense_seed_service.seed_expense_categories(db, Scope(user_id=created_by_user_id, ledger_id=ledger.id))
    db.commit()
    return {"id": ledger.id, "name": ledger.name}


def rename_ledger(db: Session, ledger_id: int, name: str) -> dict:
    ledger = get_ledger(db, ledger_id)
    name = _clean_name(name)
    _reject_duplicate_name(db, name, exclude_id=ledger_id)
    ledger.name = name
    db.commit()
    return {"id": ledger.id, "name": ledger.name}


def delete_ledger(db: Session, ledger_id: int, confirm_name: str) -> None:
    """Delete a ledger AND ALL ITS DATA. The caller must retype the ledger's
    name; the default ledger can't be deleted."""
    ledger = get_ledger(db, ledger_id)
    if ledger.is_default:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "The default ledger can't be deleted.")
    if (confirm_name or "").strip() != ledger.name:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "Type the ledger's exact name to confirm deleting it and all its data.")
    from models.plaid_item import PlaidItemModel
    from services import plaid_service

    # Free the ledger's Plaid connections at Plaid first (best effort) — they count against its limited quota.
    for item in db.query(PlaidItemModel).filter(PlaidItemModel.ledger_id == ledger_id).all():
        plaid_service.revoke_item_best_effort(db, item)
    db.query(UserModel).filter(UserModel.last_ledger_id == ledger_id).update({UserModel.last_ledger_id: None})
    db.delete(ledger)  # ON DELETE CASCADE removes everything it owns
    db.commit()


def add_member(db: Session, ledger_id: int, user_id: int) -> dict:
    get_ledger(db, ledger_id)
    user = db.query(UserModel).filter(UserModel.id == user_id, UserModel.is_active.is_(True)).first()
    if user is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "User not found.")
    if is_member(db, ledger_id, user_id):
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "That user is already in this ledger.")
    db.add(LedgerMemberModel(ledger_id=ledger_id, user_id=user_id))
    # Any pending request for this ledger is satisfied.
    for r in db.query(LedgerJoinRequestModel).filter(
            LedgerJoinRequestModel.ledger_id == ledger_id, LedgerJoinRequestModel.user_id == user_id,
            LedgerJoinRequestModel.status == "pending"):
        r.status, r.resolved_at = "approved", datetime.utcnow()
    db.commit()
    return {"ledger_id": ledger_id, "user_id": user_id}


def remove_member(db: Session, ledger_id: int, user_id: int) -> None:
    get_ledger(db, ledger_id)
    row = db.query(LedgerMemberModel).filter(
        LedgerMemberModel.ledger_id == ledger_id, LedgerMemberModel.user_id == user_id).first()
    if row is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "That user isn't in this ledger.")
    db.delete(row)
    db.query(UserModel).filter(UserModel.id == user_id, UserModel.last_ledger_id == ledger_id).update(
        {UserModel.last_ledger_id: None})
    db.commit()


def pending_requests(db: Session) -> List[dict]:
    rows = (
        db.query(LedgerJoinRequestModel, LedgerModel.name, UserModel.username)
        .join(LedgerModel, LedgerModel.id == LedgerJoinRequestModel.ledger_id)
        .join(UserModel, UserModel.id == LedgerJoinRequestModel.user_id)
        .filter(LedgerJoinRequestModel.status == "pending")
        .order_by(LedgerJoinRequestModel.created_at.asc()).all()
    )
    return [{"id": r.id, "ledger_id": r.ledger_id, "ledger_name": lname, "user_id": r.user_id, "username": uname,
             "created_at": r.created_at} for r, lname, uname in rows]


def resolve_request(db: Session, request_id: int, approve: bool) -> dict:
    req = db.query(LedgerJoinRequestModel).filter(LedgerJoinRequestModel.id == request_id).first()
    if req is None or req.status != "pending":
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Request not found.")
    if approve:
        if not is_member(db, req.ledger_id, req.user_id):
            db.add(LedgerMemberModel(ledger_id=req.ledger_id, user_id=req.user_id))
        req.status = "approved"
    else:
        req.status = "denied"
    req.resolved_at = datetime.utcnow()
    db.commit()
    return {"id": req.id, "status": req.status}
