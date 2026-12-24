from typing import Optional

from fastapi import APIRouter, Depends, HTTPException, status
from sqlalchemy.orm import Session

from core.auth_deps import get_current_admin_user
from core.database import get_db
from models.user import UserModel
from schemas.auth_schema import EmailSettingsResponse, EmailSettingsUpdateRequest, EmailTestRequest
from services import admin_ops_service, email_service, instance_settings_service

router = APIRouter(prefix="/api/admin", tags=["Admin Ops"])


@router.get("/health")
def get_health(_admin: UserModel = Depends(get_current_admin_user)):
    return admin_ops_service.health()


@router.get("/logs")
def get_logs(
    lines: int = 200,
    level: Optional[str] = None,
    _admin: UserModel = Depends(get_current_admin_user),
):
    return {"lines": admin_ops_service.read_recent_logs(lines, level)}


@router.get("/backups")
def get_backups(_admin: UserModel = Depends(get_current_admin_user)):
    return admin_ops_service.list_backups()


@router.post("/backups", status_code=status.HTTP_201_CREATED)
def create_backup(_admin: UserModel = Depends(get_current_admin_user)):
    try:
        return admin_ops_service.trigger_backup()
    except admin_ops_service.BackupUnavailableError as e:
        raise HTTPException(status.HTTP_409_CONFLICT, str(e)) from e


@router.post("/backups/{filename}/restore")
def restore_backup(filename: str, _admin: UserModel = Depends(get_current_admin_user)):
    try:
        result = admin_ops_service.restore_backup(filename)
    except ValueError as e:
        raise HTTPException(status.HTTP_404_NOT_FOUND, str(e)) from e
    except admin_ops_service.BackupUnavailableError as e:
        raise HTTPException(status.HTTP_409_CONFLICT, str(e)) from e
    # Restart so the running process re-opens the swapped-in database file —
    # SQLite connections already open against the old file otherwise keep
    # reading/writing it even after this call returns.
    admin_ops_service.restart()
    return result


@router.post("/restart", status_code=status.HTTP_202_ACCEPTED)
def restart_backend(_admin: UserModel = Depends(get_current_admin_user)):
    admin_ops_service.restart()
    return {"status": "restarting"}


# -------------------------------------------------------------------------
# Email (SMTP) settings — instance-wide, admin-only. Powers invite emails,
# self-service password reset, and the annual password-change reminder
# (services/email_service.py).
# -------------------------------------------------------------------------
@router.get("/email-settings", response_model=EmailSettingsResponse)
def get_email_settings(_admin: UserModel = Depends(get_current_admin_user), db: Session = Depends(get_db)):
    smtp = instance_settings_service.get_smtp_settings(db)
    if smtp is None:
        return EmailSettingsResponse(configured=False)
    return EmailSettingsResponse(
        configured=True,
        smtp_host=smtp.host,
        smtp_port=smtp.port,
        smtp_username=smtp.username,
        smtp_from_address=smtp.from_address,
        smtp_encryption=smtp.encryption,
    )


@router.put("/email-settings", response_model=EmailSettingsResponse)
def update_email_settings(
    payload: EmailSettingsUpdateRequest,
    _admin: UserModel = Depends(get_current_admin_user),
    db: Session = Depends(get_db),
):
    instance_settings_service.set_smtp_settings(
        db, payload.smtp_host, payload.smtp_port, payload.smtp_username,
        payload.smtp_password, payload.smtp_from_address, payload.smtp_encryption,
    )
    return get_email_settings(_admin, db)


@router.post("/email-settings/test", status_code=status.HTTP_204_NO_CONTENT)
def test_email_settings(
    payload: EmailTestRequest,
    _admin: UserModel = Depends(get_current_admin_user),
    db: Session = Depends(get_db),
):
    try:
        email_service.send_test_email(db, payload.to)
    except email_service.EmailNotConfiguredError as e:
        raise HTTPException(status.HTTP_400_BAD_REQUEST, str(e)) from e
    except email_service.EmailSendError as e:
        raise HTTPException(status.HTTP_502_BAD_GATEWAY, str(e)) from e
