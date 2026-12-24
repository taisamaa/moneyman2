from datetime import datetime
from typing import List, Optional

from pydantic import BaseModel, Field


class LoginRequest(BaseModel):
    username: str
    password: str


class TokenResponse(BaseModel):
    access_token: str
    refresh_token: str
    token_type: str = "bearer"
    must_change_password: bool = False


class MfaRequiredResponse(BaseModel):
    mfa_required: bool = True
    challenge_token: str


class MfaVerifyRequest(BaseModel):
    challenge_token: str
    totp_code: str


class RefreshRequest(BaseModel):
    refresh_token: str


class LogoutRequest(BaseModel):
    refresh_token: str


class ChangePasswordRequest(BaseModel):
    current_password: str
    new_password: str = Field(min_length=8)
    # The caller's own refresh token. Every OTHER session is signed out by a password change; this one is kept.
    keep_refresh_token: Optional[str] = None


class MeResponse(BaseModel):
    id: int
    username: str
    email: Optional[str] = None
    is_admin: bool
    is_active: bool
    mfa_enabled: bool
    must_change_password: bool
    plaid_configured: bool
    created_at: datetime

    class Config:
        from_attributes = True


class MfaEnrollResponse(BaseModel):
    provisioning_uri: str
    recovery_codes: list[str]


class MfaConfirmRequest(BaseModel):
    totp_code: str


class MfaDisableRequest(BaseModel):
    password: str


class AdminCreateUserRequest(BaseModel):
    username: str
    email: Optional[str] = None
    password: Optional[str] = None  # if omitted, a random temp password is generated
    # Ledgers the new user joins (default: the default ledger). There is exactly one admin per instance,
    # so a user can't be created as one — the role is handed over with POST /admin/transfer.
    ledger_ids: Optional[List[int]] = None


class AdminTransferRequest(BaseModel):
    user_id: int


class AdminCreateUserResponse(BaseModel):
    user: MeResponse
    temp_password: str


class AdminUpdateUserRequest(BaseModel):
    is_active: Optional[bool] = None
    reset_password: Optional[bool] = None


class AdminUpdateUserResponse(BaseModel):
    user: MeResponse
    temp_password: Optional[str] = None


# -------------------------------------------------------------------------
# Invites — self-service account creation via a one-time link/QR an admin
# generates (see services/invite_service.py, routers/auth_router.py).
# -------------------------------------------------------------------------
class InviteCreateRequest(BaseModel):
    # Ledgers the invitee joins on accepting (default: the default ledger).
    ledger_ids: Optional[List[int]] = None
    # Optional — if given and SMTP is configured, the invite link is emailed
    # directly instead of only being handed back for the admin to share.
    email: Optional[str] = None


class InviteCreateResponse(BaseModel):
    token: str
    deep_link: str
    expires_at: datetime
    emailed: bool = False


class InviteListItem(BaseModel):
    id: int
    ledger_ids: List[int] = []
    status: str  # "pending" | "used" | "expired" | "revoked"
    expires_at: datetime
    used_at: Optional[datetime] = None
    revoked_at: Optional[datetime] = None
    created_at: datetime

    class Config:
        from_attributes = True


class InviteStatusResponse(BaseModel):
    valid: bool
    reason: Optional[str] = None  # "expired" | "revoked" | "used" | "not_found", set only when invalid
    expires_at: Optional[datetime] = None


class InviteAcceptRequest(BaseModel):
    username: str
    password: str = Field(min_length=8)


# -------------------------------------------------------------------------
# Self-service password reset (services/password_reset_service.py).
# -------------------------------------------------------------------------
class ForgotPasswordRequest(BaseModel):
    email: str


class ResetPasswordStatusResponse(BaseModel):
    valid: bool


class ResetPasswordRequest(BaseModel):
    token: str
    new_password: str = Field(min_length=8)


# -------------------------------------------------------------------------
# Instance-wide email (SMTP) settings — admin-only
# (services/instance_settings_service.py, services/email_service.py).
# -------------------------------------------------------------------------
class EmailSettingsResponse(BaseModel):
    configured: bool
    smtp_host: Optional[str] = None
    smtp_port: Optional[int] = None
    smtp_username: Optional[str] = None
    smtp_from_address: Optional[str] = None
    smtp_encryption: Optional[str] = None
    # smtp_password is deliberately never returned once set.


class EmailSettingsUpdateRequest(BaseModel):
    smtp_host: str
    smtp_port: int = 587
    smtp_username: str = ""
    smtp_password: str = ""
    smtp_from_address: str
    smtp_encryption: str = "starttls"  # "none" | "starttls" | "ssl"


class EmailTestRequest(BaseModel):
    to: str
