from typing import Optional

from pydantic import BaseModel


class LedgerCreate(BaseModel):
    name: str


class LedgerRename(BaseModel):
    name: str


class LedgerDelete(BaseModel):
    confirm_name: str


class LedgerMemberAdd(BaseModel):
    user_id: int


class LedgerPlaidAssign(BaseModel):
    credential_id: Optional[int] = None  # None = the env keys (default ledger) / no Plaid (any other)


class PlaidCredentialCreate(BaseModel):
    name: str
    client_id: str
    secret: str
    env: str = "sandbox"


class PlaidCredentialUpdate(BaseModel):
    name: Optional[str] = None
    client_id: Optional[str] = None
    secret: Optional[str] = None
    env: Optional[str] = None


class PlaidUnlock(BaseModel):
    passphrase: str
