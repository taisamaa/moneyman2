"""Admin-managed Plaid credential sets (v0.10.2). A ledger points at one; two
ledgers on the same set share Plaid keys, separate sets are separate keys.
Secrets are Fernet-encrypted at rest and NEVER returned by the API.
Deleting a set that a ledger or a linked bank still uses is refused — a Plaid
Item only works with the keys that created it, so dropping them would orphan it."""
from typing import Optional

from fastapi import HTTPException, status
from sqlalchemy.orm import Session

from core import config, crypto, plaid_client
from models.ledger import LedgerModel
from models.plaid_credential import PlaidCredentialModel
from models.plaid_item import PlaidItemModel

_ENVS = ("sandbox", "production")


def _get(db: Session, credential_id: int) -> PlaidCredentialModel:
    row = db.query(PlaidCredentialModel).filter(PlaidCredentialModel.id == credential_id).first()
    if row is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Plaid credential set not found.")
    return row


def _check(name: Optional[str] = None, client_id: Optional[str] = None, secret: Optional[str] = None,
           env: Optional[str] = None) -> None:
    if name is not None and not name.strip():
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "Name cannot be empty.")
    if client_id is not None and not client_id.strip():
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "Client ID cannot be empty.")
    if secret is not None and not secret.strip():
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "Secret cannot be empty.")
    if env is not None and env not in _ENVS:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "env must be 'sandbox' or 'production'.")


def _dup_name(db: Session, name: str, exclude_id: Optional[int] = None) -> None:
    q = db.query(PlaidCredentialModel).filter(PlaidCredentialModel.name == name)
    if exclude_id is not None:
        q = q.filter(PlaidCredentialModel.id != exclude_id)
    if q.first():
        raise HTTPException(status.HTTP_400_BAD_REQUEST, f"A credential set named '{name}' already exists.")


def _view(db: Session, row: PlaidCredentialModel) -> dict:
    ledgers = db.query(LedgerModel.id, LedgerModel.name).filter(LedgerModel.plaid_credential_id == row.id).all()
    return {
        "id": row.id, "name": row.name, "env": row.env,
        "ledgers": [{"id": i, "name": n} for i, n in ledgers],
        "linked_banks": db.query(PlaidItemModel).filter(PlaidItemModel.credential_id == row.id).count(),
    }


def list_credentials(db: Session) -> list:
    return [_view(db, r) for r in db.query(PlaidCredentialModel).order_by(PlaidCredentialModel.name).all()]


def create(db: Session, name: str, client_id: str, secret: str, env: str = "sandbox") -> dict:
    _check(name, client_id, secret, env)
    name = name.strip()
    _dup_name(db, name)
    row = PlaidCredentialModel(
        name=name, client_id_encrypted=crypto.encrypt(client_id.strip()),
        secret_encrypted=crypto.encrypt(secret.strip()), env=env,
    )
    db.add(row)
    db.commit()
    return _view(db, row)


def update(db: Session, credential_id: int, name: Optional[str] = None, client_id: Optional[str] = None,
           secret: Optional[str] = None, env: Optional[str] = None) -> dict:
    row = _get(db, credential_id)
    _check(name, client_id, secret, env)
    if name is not None:
        _dup_name(db, name.strip(), exclude_id=credential_id)
        row.name = name.strip()
    if client_id is not None:
        row.client_id_encrypted = crypto.encrypt(client_id.strip())
    if secret is not None:
        row.secret_encrypted = crypto.encrypt(secret.strip())
    if env is not None:
        row.env = env
    db.commit()
    return _view(db, row)


def delete(db: Session, credential_id: int) -> None:
    row = _get(db, credential_id)
    view = _view(db, row)
    if view["ledgers"]:
        raise HTTPException(status.HTTP_409_CONFLICT,
                            "A ledger still uses these keys — point it at other keys first.")
    if view["linked_banks"]:
        raise HTTPException(status.HTTP_409_CONFLICT,
                            "Banks linked with these keys still depend on them — disconnect those banks first.")
    db.delete(row)
    db.commit()


def assign_to_ledger(db: Session, ledger_id: int, credential_id: Optional[int]) -> dict:
    """Set the keys NEW bank links in `ledger_id` use. None = the instance env keys (docker compose),
    which only the default ledger can use; for any other ledger None means "no Plaid". Banks already
    linked keep working with the keys they were created with."""
    ledger = db.query(LedgerModel).filter(LedgerModel.id == ledger_id).first()
    if ledger is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "Ledger not found.")
    if credential_id is not None:
        _get(db, credential_id)
    ledger.plaid_credential_id = credential_id
    db.commit()
    return {"ledger_id": ledger.id, "plaid_credential_id": ledger.plaid_credential_id}


# --- the keys in docker compose (PLAID_CLIENT_ID + PLAID_SECRET, or PLAID_SECRET_ENC locked with a passphrase) ---

def instance_status() -> dict:
    """What the admin's screen shows about the compose keys. Never the secret."""
    return {
        "state": plaid_client.instance_state(),  # none | locked | ready
        "env": config.PLAID_ENV,
        "passphrase_locked": bool(config.PLAID_SECRET_ENC and not config.PLAID_SECRET),
    }


def unlock_instance(passphrase: str) -> dict:
    try:
        plaid_client.unlock_instance(passphrase)
    except LookupError as e:
        raise HTTPException(status.HTTP_404_NOT_FOUND, str(e))
    except RuntimeError as e:
        raise HTTPException(status.HTTP_429_TOO_MANY_REQUESTS, str(e))
    except ValueError as e:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, str(e))
    return instance_status()
