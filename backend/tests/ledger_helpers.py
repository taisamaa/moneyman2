"""Test helpers for seeding rows directly (bypassing the API): every root row now belongs to a
ledger, so a test that builds an AccountModel/PlaidItemModel/... by hand has to name one."""
from core.database import SessionLocal
from services import ledger_service


def ledger_of(user_id: int) -> int:
    """The ledger a request from `user_id` (no X-Ledger-Id) would run in — i.e. their default-resolved one."""
    db = SessionLocal()
    try:
        return ledger_service.scope_for_user(db, user_id).ledger_id
    finally:
        db.close()


# ---- creating other users / ledgers for isolation and membership tests ----------------------------

def make_user(username: str, ledger_ids=None):
    """A non-admin user + an authenticated client for them. `ledger_ids`: the ledgers they join
    (default: the default ledger, like any newly created user)."""
    from fastapi.testclient import TestClient

    import main
    from core import security
    from models.user import UserModel

    db = SessionLocal()
    try:
        user = UserModel(
            username=username, email=f"{username}@example.com",
            hashed_password=security.hash_password("irrelevant-password"), is_admin=False, is_active=True,
        )
        db.add(user)
        db.flush()
        ledger_service.join_new_user(db, user, ledger_ids)
        db.commit()
        uid = user.id
    finally:
        db.close()
    client = TestClient(main.app)
    client.headers.update({"Authorization": f"Bearer {security.create_access_token(uid)}"})
    return client, uid


def make_ledger(name: str, admin_id: int = 1) -> int:
    """A new empty ledger with its own starter categories, as the admin would create it."""
    db = SessionLocal()
    try:
        return ledger_service.create_ledger(db, name, admin_id)["id"]
    finally:
        db.close()


def user_in_new_ledger(username: str, ledger_name: str = None):
    """(client, user_id, ledger_id): a user who is the ONLY member of a brand-new ledger — i.e. someone
    who must never see the default ledger's data (and vice versa)."""
    lid = make_ledger(ledger_name or f"{username}'s ledger")
    client, uid = make_user(username, [lid])
    return client, uid, lid
