import logging
from typing import List, Optional, Union
from urllib.parse import quote

from fastapi import APIRouter, BackgroundTasks, Depends, Header, HTTPException, Request, status
from sqlalchemy.orm import Session

from core.auth_deps import get_current_admin_user, get_current_user, get_current_user_even_if_password_due
from core.database import get_db
from core.public_url import base_url as public_base_url, configured_base_url
from core.plaid_client import ledger_has_plaid_configured
from core.rate_limit import (
    rate_limit_forgot_password_routes,
    rate_limit_invite_routes,
    rate_limit_login_routes,
    rate_limit_reset_status_routes,
    rate_limit_reset_submit_routes,
)
from models.user import UserModel
from schemas.auth_schema import (
    AdminCreateUserRequest,
    AdminTransferRequest,
    AdminCreateUserResponse,
    AdminUpdateUserRequest,
    AdminUpdateUserResponse,
    ChangePasswordRequest,
    ForgotPasswordRequest,
    InviteAcceptRequest,
    InviteCreateRequest,
    InviteCreateResponse,
    InviteListItem,
    InviteStatusResponse,
    LoginRequest,
    LogoutRequest,
    MeResponse,
    MfaConfirmRequest,
    MfaDisableRequest,
    MfaEnrollResponse,
    MfaRequiredResponse,
    MfaVerifyRequest,
    RefreshRequest,
    ResetPasswordRequest,
    ResetPasswordStatusResponse,
    TokenResponse,
)
from services import (
    auth_service, email_service, instance_settings_service, invite_service, ledger_service, password_reset_service,
)

logger = logging.getLogger(__name__)

router = APIRouter(prefix="/api/auth", tags=["Auth"])


def _to_me_response(user: UserModel, plaid_configured: bool = False) -> MeResponse:
    return MeResponse(
        id=user.id,
        username=user.username,
        email=user.email,
        is_admin=user.is_admin,
        is_active=user.is_active,
        mfa_enabled=user.mfa_enabled,
        must_change_password=user.must_change_password,
        plaid_configured=plaid_configured,
        created_at=user.created_at,
    )


@router.post(
    "/login",
    response_model=Union[TokenResponse, MfaRequiredResponse],
    dependencies=[Depends(rate_limit_login_routes)],
)
def login(payload: LoginRequest, db: Session = Depends(get_db)):
    access_token, refresh_token, user = auth_service.login(db, payload.username, payload.password)
    if refresh_token is None:
        return MfaRequiredResponse(challenge_token=access_token)
    return TokenResponse(
        access_token=access_token, refresh_token=refresh_token, must_change_password=user.must_change_password
    )


@router.post("/login/mfa", response_model=TokenResponse, dependencies=[Depends(rate_limit_login_routes)])
def login_mfa(payload: MfaVerifyRequest, db: Session = Depends(get_db)):
    access_token, refresh_token, user = auth_service.verify_mfa_challenge(
        db, payload.challenge_token, payload.totp_code
    )
    return TokenResponse(
        access_token=access_token, refresh_token=refresh_token, must_change_password=user.must_change_password
    )


@router.post("/refresh", response_model=TokenResponse)
def refresh(payload: RefreshRequest, db: Session = Depends(get_db)):
    access_token, refresh_token = auth_service.refresh_access_token(db, payload.refresh_token)
    return TokenResponse(access_token=access_token, refresh_token=refresh_token)


@router.post("/logout", status_code=status.HTTP_204_NO_CONTENT)
def logout(payload: LogoutRequest, db: Session = Depends(get_db)):
    auth_service.logout(db, payload.refresh_token)


@router.get("/me", response_model=MeResponse)
def me(
    x_ledger_id: Optional[int] = Header(None, alias="X-Ledger-Id"),
    user: UserModel = Depends(get_current_user_even_if_password_due),
    db: Session = Depends(get_db),
):
    # plaid_configured is about the ledger the app is currently looking at (a user in no ledger: False).
    try:
        scope = ledger_service.resolve_scope(db, user, x_ledger_id)
        configured = ledger_has_plaid_configured(db, scope.ledger_id)
    except HTTPException:
        configured = False
    return _to_me_response(user, configured)


@router.post("/password", status_code=status.HTTP_204_NO_CONTENT)
def change_password(
    payload: ChangePasswordRequest,
    user: UserModel = Depends(get_current_user_even_if_password_due),
    db: Session = Depends(get_db),
):
    auth_service.change_password(
        db, user, payload.current_password, payload.new_password, keep_refresh_token=payload.keep_refresh_token
    )


@router.post("/mfa/enroll", response_model=MfaEnrollResponse)
def mfa_enroll(user: UserModel = Depends(get_current_user), db: Session = Depends(get_db)):
    provisioning_uri, recovery_codes = auth_service.enroll_mfa(db, user)
    return MfaEnrollResponse(provisioning_uri=provisioning_uri, recovery_codes=recovery_codes)


@router.post("/mfa/confirm", status_code=status.HTTP_204_NO_CONTENT)
def mfa_confirm(
    payload: MfaConfirmRequest,
    user: UserModel = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    auth_service.confirm_mfa(db, user, payload.totp_code)


@router.post("/mfa/disable", status_code=status.HTTP_204_NO_CONTENT)
def mfa_disable(
    payload: MfaDisableRequest,
    user: UserModel = Depends(get_current_user),
    db: Session = Depends(get_db),
):
    auth_service.disable_mfa(db, user, payload.password)


# -------------------------------------------------------------------------
# Admin-only user management — the only way new accounts get created.
# -------------------------------------------------------------------------
@router.post("/admin/users", response_model=AdminCreateUserResponse, status_code=status.HTTP_201_CREATED)
def admin_create_user(
    payload: AdminCreateUserRequest,
    _admin: UserModel = Depends(get_current_admin_user),
    db: Session = Depends(get_db),
):
    user, temp_password = auth_service.admin_create_user(
        db, payload.username, payload.email, payload.password, payload.ledger_ids
    )
    return AdminCreateUserResponse(user=_to_me_response(user), temp_password=temp_password)


@router.get("/admin/users", response_model=List[MeResponse])
def admin_list_users(_admin: UserModel = Depends(get_current_admin_user), db: Session = Depends(get_db)):
    return [_to_me_response(u) for u in db.query(UserModel).order_by(UserModel.id).all()]


@router.patch("/admin/users/{user_id}", response_model=AdminUpdateUserResponse)
def admin_update_user(
    user_id: int,
    payload: AdminUpdateUserRequest,
    admin: UserModel = Depends(get_current_admin_user),
    db: Session = Depends(get_db),
):
    target = db.query(UserModel).filter(UserModel.id == user_id).first()
    if target is None:
        raise HTTPException(status.HTTP_404_NOT_FOUND, "User not found.")
    if target.id == admin.id and payload.is_active is False:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, "Cannot deactivate your own account.")

    updated, temp_password = auth_service.admin_update_user(
        db, target, payload.is_active, bool(payload.reset_password)
    )
    return AdminUpdateUserResponse(user=_to_me_response(updated), temp_password=temp_password)


@router.post("/admin/transfer", response_model=MeResponse)
def admin_transfer(
    payload: AdminTransferRequest,
    admin: UserModel = Depends(get_current_admin_user),
    db: Session = Depends(get_db),
):
    """Hand the admin role to another active user. The caller becomes a regular user."""
    return _to_me_response(auth_service.transfer_admin(db, admin, payload.user_id))


# -------------------------------------------------------------------------
# Invites — self-service account creation via a one-time link/QR an admin
# generates. Create/list/revoke are admin-only; lookup/accept are public
# (rate-limited) since the whole point is that the invitee isn't a user yet.
# -------------------------------------------------------------------------
@router.post("/admin/invites", response_model=InviteCreateResponse, status_code=status.HTTP_201_CREATED)
def admin_create_invite(
    payload: InviteCreateRequest,
    request: Request,
    admin: UserModel = Depends(get_current_admin_user),
    db: Session = Depends(get_db),
):
    invite, raw_token = invite_service.create_invite(db, admin, payload.ledger_ids)
    # Points at the http(s) redirect page (main.py's invite_redirect_page),
    # NOT the raw moneyman:// scheme directly — many QR scanners hand a
    # scanned custom-scheme link straight to the browser without offering
    # it to installed apps at all, showing "no app can open this link" even
    # when the app is installed and correctly registered. A real webpage
    # can reliably redirect into the app; a scanner's own intent can't.
    host = public_base_url(request)
    deep_link = f"{host}/invite/{quote(raw_token, safe='')}"

    emailed = False
    if payload.email and instance_settings_service.is_email_configured(db):
        try:
            email_service.send_invite_email(db, payload.email, deep_link, False)
            emailed = True
        except email_service.EmailSendError:
            # Falls back to the returned link either way — the admin UI
            # shows "copy link" instead of "emailed" when this stays False.
            pass
    return InviteCreateResponse(token=raw_token, deep_link=deep_link, expires_at=invite.expires_at, emailed=emailed)


@router.get("/admin/invites", response_model=List[InviteListItem])
def admin_list_invites(_admin: UserModel = Depends(get_current_admin_user), db: Session = Depends(get_db)):
    return invite_service.list_invites(db)


@router.delete("/admin/invites/{invite_id}", status_code=status.HTTP_204_NO_CONTENT)
def admin_revoke_invite(
    invite_id: int,
    _admin: UserModel = Depends(get_current_admin_user),
    db: Session = Depends(get_db),
):
    invite_service.revoke_invite(db, invite_id)


@router.get(
    "/invites/{token}", response_model=InviteStatusResponse, dependencies=[Depends(rate_limit_invite_routes)]
)
def get_invite_status(token: str, db: Session = Depends(get_db)):
    return invite_service.get_invite_status(db, token)


@router.post(
    "/invites/{token}/accept", response_model=TokenResponse, dependencies=[Depends(rate_limit_invite_routes)]
)
def accept_invite(token: str, payload: InviteAcceptRequest, db: Session = Depends(get_db)):
    user = invite_service.accept_invite(db, token, payload.username, payload.password)
    access_token, refresh_token = invite_service.issue_tokens_for_new_user(db, user)
    return TokenResponse(access_token=access_token, refresh_token=refresh_token)


# -------------------------------------------------------------------------
# Self-service "forgot password" — rate-limited the same as login (both are
# unauthenticated, credential-adjacent actions an attacker could hammer).
# -------------------------------------------------------------------------
@router.post("/forgot-password", status_code=status.HTTP_200_OK, dependencies=[Depends(rate_limit_forgot_password_routes)])
def forgot_password(payload: ForgotPasswordRequest, background_tasks: BackgroundTasks, db: Session = Depends(get_db)):
    # Always 200 regardless of whether the email is registered — see
    # password_reset_service.request_password_reset's own docstring.
    base_url = configured_base_url()
    if base_url is None:
        # The emailed link is a credential: with no PUBLIC_BASE_URL it would be built from the Host header, which the caller
        # controls, and the victim would be sent a genuine token pointing at the caller's server. Send nothing instead.
        logger.error(
            "Password reset requested but PUBLIC_BASE_URL is not set, so no email was sent (the link would otherwise be built "
            "from the request's Host header). Set PUBLIC_BASE_URL to this server's address."
        )
        return {"ok": True}
    password_reset_service.request_password_reset(db, payload.email, base_url, background_tasks)
    return {"ok": True}


@router.get(
    "/reset-password/{token}", response_model=ResetPasswordStatusResponse,
    dependencies=[Depends(rate_limit_reset_status_routes)],
)
def get_reset_password_status(token: str, db: Session = Depends(get_db)):
    return password_reset_service.get_reset_token_status(db, token)


@router.post(
    "/reset-password", status_code=status.HTTP_204_NO_CONTENT,
    dependencies=[Depends(rate_limit_reset_submit_routes)],
)
def reset_password(payload: ResetPasswordRequest, db: Session = Depends(get_db)):
    password_reset_service.reset_password(db, payload.token, payload.new_password)
