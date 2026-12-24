from typing import Optional

from fastapi import Depends, Header, HTTPException, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer
from sqlalchemy.orm import Session

from core import security
from core.scope import Scope
from core.database import get_db
from models.user import UserModel

_bearer = HTTPBearer(auto_error=False)


PASSWORD_CHANGE_REQUIRED = "password_change_required"


def get_current_user_even_if_password_due(
    credentials: HTTPAuthorizationCredentials | None = Depends(_bearer),
    db: Session = Depends(get_db),
) -> UserModel:
    """The signed-in user, including one who still has to replace a temporary password. Only /auth/me and /auth/password use
    this (the client needs both to get through the forced change); everything else goes through get_current_user."""
    if credentials is None:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "Missing bearer token.")
    try:
        payload = security.decode_token(credentials.credentials, security.TOKEN_TYPE_ACCESS)
    except security.TokenError as e:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, str(e)) from e

    user = db.query(UserModel).filter(UserModel.id == int(payload["sub"])).first()
    if user is None or not user.is_active:
        raise HTTPException(status.HTTP_401_UNAUTHORIZED, "User not found or inactive.")
    return user


def get_current_user(user: UserModel = Depends(get_current_user_even_if_password_due)) -> UserModel:
    """The signed-in user. An account on a temporary password (new account, or reset by the admin) can do nothing but change it:
    the app enforces that, and so does the server, so a script holding the temporary password can't skip the step."""
    if user.must_change_password:
        raise HTTPException(
            status.HTTP_403_FORBIDDEN,
            {"code": PASSWORD_CHANGE_REQUIRED, "message": "Change your temporary password before continuing."},
        )
    return user


def get_current_admin_user(user: UserModel = Depends(get_current_user)) -> UserModel:
    if not user.is_admin:
        raise HTTPException(status.HTTP_403_FORBIDDEN, "Admin privileges required.")
    return user


def get_scope(
    x_ledger_id: Optional[int] = Header(None, alias="X-Ledger-Id"),
    user: UserModel = Depends(get_current_user),
    db: Session = Depends(get_db),
) -> Scope:
    """The (user, ledger) a request runs in. The ledger is the one the client
    names in X-Ledger-Id — which must be one the user belongs to — else the
    user's last-used / default ledger. Every endpoint that touches financial
    data depends on this instead of get_current_user."""
    from services import ledger_service

    return ledger_service.resolve_scope(db, user, x_ledger_id)
