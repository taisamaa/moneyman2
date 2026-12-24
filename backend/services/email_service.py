"""Outbound email — invite/reset links and the annual password-change
reminder. Plain stdlib smtplib against whatever SMTP relay the admin
configures (services/instance_settings_service.py) — no third-party email
API/SDK, matching this app's bring-your-own-credentials pattern for Plaid
and the market-price API. Never silently no-ops: every caller either checks
is_email_configured() itself first (so it can fall back to "here's the raw
link, share it yourself") or gets a clear EmailNotConfiguredError.
"""
import smtplib
from datetime import datetime, timedelta
from html import escape as html_escape
from email.mime.multipart import MIMEMultipart
from email.mime.text import MIMEText

from sqlalchemy.orm import Session

from services import instance_settings_service

REMINDER_INTERVAL_DAYS = 365


class EmailNotConfiguredError(Exception):
    pass


class EmailSendError(Exception):
    pass


def send_email(db: Session, to: str, subject: str, text: str, html: str | None = None) -> None:
    smtp = instance_settings_service.get_smtp_settings(db)
    if smtp is None:
        raise EmailNotConfiguredError("SMTP is not configured for this instance.")

    msg = MIMEMultipart("alternative")
    msg["Subject"] = subject
    msg["From"] = smtp.from_address
    msg["To"] = to
    msg.attach(MIMEText(text, "plain"))
    if html:
        msg.attach(MIMEText(html, "html"))

    try:
        if smtp.encryption == "ssl":
            server = smtplib.SMTP_SSL(smtp.host, smtp.port, timeout=10)
        else:
            server = smtplib.SMTP(smtp.host, smtp.port, timeout=10)
        with server:
            if smtp.encryption == "starttls":
                server.starttls()
            if smtp.username:
                server.login(smtp.username, smtp.password)
            server.sendmail(smtp.from_address, [to], msg.as_string())
    except (smtplib.SMTPException, OSError) as e:
        raise EmailSendError(f"Could not send email: {e}") from e


def send_test_email(db: Session, to: str) -> None:
    send_email(
        db, to, "MoneyMan — test email",
        "This is a test email from your MoneyMan instance. If you received this, "
        "your SMTP settings are working.",
    )


def send_invite_email(db: Session, to: str, invite_link: str, is_admin: bool) -> None:
    role = "an admin" if is_admin else "a"
    send_email(
        db, to, "You've been invited to MoneyMan",
        f"You've been invited to join a MoneyMan household as {role} user.\n\n"
        f"Open this link to create your account:\n{invite_link}\n\n"
        "This link expires in 72 hours.",
        html=(
            f"<p>You've been invited to join a MoneyMan household as {role} user.</p>"
            f'<p><a href="{html_escape(invite_link)}">Create your account</a></p>'
            "<p>This link expires in 72 hours.</p>"
        ),
    )


def send_password_reset_email(db: Session, to: str, reset_link: str) -> None:
    send_email(
        db, to, "Reset your MoneyMan password",
        f"Someone (hopefully you) requested a password reset for your MoneyMan account.\n\n"
        f"Open this link to set a new password:\n{reset_link}\n\n"
        "This link expires in 2 hours. If you didn't request this, you can ignore this email — "
        "your password won't change.",
        html=(
            "<p>Someone (hopefully you) requested a password reset for your MoneyMan account.</p>"
            f'<p><a href="{html_escape(reset_link)}">Set a new password</a></p>'
            "<p>This link expires in 2 hours. If you didn't request this, you can ignore this "
            "email — your password won't change.</p>"
        ),
    )


def send_password_reminder_email(db: Session, to: str) -> None:
    send_email(
        db, to, "MoneyMan — time for a password check-in",
        "It's been about a year since you last changed your MoneyMan password. "
        "Consider updating it, especially if you use it anywhere else.\n\n"
        "This is just a friendly reminder — nothing on your account has changed "
        "and you don't have to do anything.",
    )


def run_password_reminder_check() -> None:
    """Background-scheduler entry point (see main.py) — opens its own DB
    session since this runs on APScheduler's own thread, same pattern as
    services/plaid_sync_service.py's run_plaid_sync_all."""
    from core.database import SessionLocal

    db = SessionLocal()
    try:
        send_annual_password_reminders(db)
    finally:
        db.close()


def send_annual_password_reminders(db: Session) -> int:
    """Run daily (see main.py's scheduler setup). Only ever does anything
    when SMTP is configured — otherwise there's nowhere to send the
    reminder, so it's a no-op rather than an error (unlike send_email,
    which is called interactively and should fail loudly). Returns how many
    reminders were sent, for logging."""
    if not instance_settings_service.is_email_configured(db):
        return 0

    from models.user import UserModel

    # Naive UTC, matching this codebase's dominant datetime.utcnow() convention
    # (see e.g. account_service.py, investment_service.py) rather than the
    # timezone-aware minority pattern in invite_service.py — keeps the SQL
    # comparison below naive-to-naive with no tzinfo stripping/reattaching.
    cutoff = datetime.utcnow() - timedelta(days=REMINDER_INTERVAL_DAYS)
    due = (
        db.query(UserModel)
        .filter(
            UserModel.is_active.is_(True),
            UserModel.email.isnot(None),
            UserModel.password_changed_at.isnot(None),
            UserModel.password_changed_at <= cutoff,
        )
        .all()
    )
    sent = 0
    for user in due:
        # Already reminded for THIS anniversary — password_changed_at hasn't
        # moved since, so don't send again every day past the threshold.
        if user.password_reminder_sent_at is not None and user.password_reminder_sent_at >= user.password_changed_at:
            continue
        try:
            send_password_reminder_email(db, user.email)
        except (EmailNotConfiguredError, EmailSendError):
            continue
        user.password_reminder_sent_at = datetime.utcnow()
        sent += 1
    db.commit()
    return sent
