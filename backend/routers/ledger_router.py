"""Ledgers: what a user sees of their own (list, switch, ask to join) and what
only the instance admin can do (create/rename/delete ledgers, who is in them,
join requests, Plaid key sets and which ledger uses which). Nothing here ever
returns a ledger's financial contents — the admin manages ledgers, not data."""
from typing import List

from fastapi import APIRouter, Depends, status
from sqlalchemy.orm import Session

from core.auth_deps import get_current_admin_user, get_current_user
from core.database import get_db
from models.user import UserModel
from schemas.ledger_schema import (
    LedgerCreate,
    LedgerDelete,
    LedgerMemberAdd,
    LedgerPlaidAssign,
    LedgerRename,
    PlaidCredentialCreate,
    PlaidCredentialUpdate,
    PlaidUnlock,
)
from services import ledger_service, plaid_credential_service

router = APIRouter(prefix="/api/ledgers", tags=["Ledgers"])
admin_router = APIRouter(prefix="/api/admin", tags=["Ledgers (admin)"])


# ── a user's own ledgers ─────────────────────────────────────────────────────

@router.get("")
def my_ledgers(user: UserModel = Depends(get_current_user), db: Session = Depends(get_db)):
    """The ledgers the caller belongs to, which one is active by default, and any join requests
    they have pending. An empty list is the "you're not part of any ledger" state."""
    return ledger_service.my_ledgers(db, user)


@router.get("/requestable")
def requestable(user: UserModel = Depends(get_current_user), db: Session = Depends(get_db)):
    """Ledger NAMES a user can ask to join — only for a user in no ledger at all."""
    return ledger_service.requestable_ledgers(db, user)


@router.post("/{ledger_id}/activate")
def activate(ledger_id: int, user: UserModel = Depends(get_current_user), db: Session = Depends(get_db)):
    """Remember this as the ledger to open next time (requests are still scoped by X-Ledger-Id)."""
    return ledger_service.activate(db, user, ledger_id)


@router.post("/{ledger_id}/join-requests", status_code=status.HTTP_201_CREATED)
def request_join(ledger_id: int, user: UserModel = Depends(get_current_user), db: Session = Depends(get_db)):
    return ledger_service.request_join(db, user, ledger_id)


# ── admin ────────────────────────────────────────────────────────────────────

@admin_router.get("/ledgers")
def admin_list_ledgers(_admin: UserModel = Depends(get_current_admin_user), db: Session = Depends(get_db)):
    return ledger_service.admin_list(db)


@admin_router.post("/ledgers", status_code=status.HTTP_201_CREATED)
def admin_create_ledger(
    payload: LedgerCreate, admin: UserModel = Depends(get_current_admin_user), db: Session = Depends(get_db),
):
    return ledger_service.create_ledger(db, payload.name, admin.id)


@admin_router.patch("/ledgers/{ledger_id}")
def admin_rename_ledger(
    ledger_id: int, payload: LedgerRename, _admin: UserModel = Depends(get_current_admin_user),
    db: Session = Depends(get_db),
):
    return ledger_service.rename_ledger(db, ledger_id, payload.name)


@admin_router.delete("/ledgers/{ledger_id}", status_code=status.HTTP_204_NO_CONTENT)
def admin_delete_ledger(
    ledger_id: int, payload: LedgerDelete, _admin: UserModel = Depends(get_current_admin_user),
    db: Session = Depends(get_db),
):
    """Deletes the ledger AND everything in it. The body must carry the ledger's exact name."""
    ledger_service.delete_ledger(db, ledger_id, payload.confirm_name)


@admin_router.post("/ledgers/{ledger_id}/members", status_code=status.HTTP_201_CREATED)
def admin_add_member(
    ledger_id: int, payload: LedgerMemberAdd, _admin: UserModel = Depends(get_current_admin_user),
    db: Session = Depends(get_db),
):
    return ledger_service.add_member(db, ledger_id, payload.user_id)


@admin_router.delete("/ledgers/{ledger_id}/members/{user_id}", status_code=status.HTTP_204_NO_CONTENT)
def admin_remove_member(
    ledger_id: int, user_id: int, _admin: UserModel = Depends(get_current_admin_user), db: Session = Depends(get_db),
):
    ledger_service.remove_member(db, ledger_id, user_id)


@admin_router.put("/ledgers/{ledger_id}/plaid-credential")
def admin_assign_plaid(
    ledger_id: int, payload: LedgerPlaidAssign, _admin: UserModel = Depends(get_current_admin_user),
    db: Session = Depends(get_db),
):
    """Which Plaid keys NEW bank links in this ledger use (null = the env keys, default ledger only)."""
    return plaid_credential_service.assign_to_ledger(db, ledger_id, payload.credential_id)


@admin_router.get("/join-requests")
def admin_join_requests(_admin: UserModel = Depends(get_current_admin_user), db: Session = Depends(get_db)):
    return ledger_service.pending_requests(db)


@admin_router.post("/join-requests/{request_id}/approve")
def admin_approve_request(
    request_id: int, _admin: UserModel = Depends(get_current_admin_user), db: Session = Depends(get_db),
):
    return ledger_service.resolve_request(db, request_id, approve=True)


@admin_router.post("/join-requests/{request_id}/deny")
def admin_deny_request(
    request_id: int, _admin: UserModel = Depends(get_current_admin_user), db: Session = Depends(get_db),
):
    return ledger_service.resolve_request(db, request_id, approve=False)


@admin_router.get("/plaid-instance")
def admin_plaid_instance(_admin: UserModel = Depends(get_current_admin_user)):
    """Whether the Plaid keys in docker compose are usable, still locked, or absent (never the secret)."""
    return plaid_credential_service.instance_status()


@admin_router.post("/plaid-instance/unlock")
def admin_unlock_plaid_instance(payload: PlaidUnlock, _admin: UserModel = Depends(get_current_admin_user)):
    """Open the passphrase-locked Plaid secret (PLAID_SECRET_ENC) for this run of the server."""
    return plaid_credential_service.unlock_instance(payload.passphrase)


@admin_router.get("/plaid-credentials")
def admin_list_plaid_credentials(_admin: UserModel = Depends(get_current_admin_user), db: Session = Depends(get_db)):
    return plaid_credential_service.list_credentials(db)


@admin_router.post("/plaid-credentials", status_code=status.HTTP_201_CREATED)
def admin_create_plaid_credential(
    payload: PlaidCredentialCreate, _admin: UserModel = Depends(get_current_admin_user), db: Session = Depends(get_db),
):
    return plaid_credential_service.create(db, payload.name, payload.client_id, payload.secret, payload.env)


@admin_router.patch("/plaid-credentials/{credential_id}")
def admin_update_plaid_credential(
    credential_id: int, payload: PlaidCredentialUpdate, _admin: UserModel = Depends(get_current_admin_user),
    db: Session = Depends(get_db),
):
    return plaid_credential_service.update(
        db, credential_id, payload.name, payload.client_id, payload.secret, payload.env)


@admin_router.delete("/plaid-credentials/{credential_id}", status_code=status.HTTP_204_NO_CONTENT)
def admin_delete_plaid_credential(
    credential_id: int, _admin: UserModel = Depends(get_current_admin_user), db: Session = Depends(get_db),
):
    plaid_credential_service.delete(db, credential_id)
