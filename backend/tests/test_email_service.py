"""services/email_service.py: SMTP settings, the raw send path (mocked
smtplib — no real network calls in tests), and the annual password-change
reminder job. The admin email-settings HTTP endpoints
(routers/admin_ops_router.py) are covered here too rather than a separate
file, since they're thin wrappers around instance_settings_service."""
from datetime import datetime, timedelta

import pytest

from services import email_service, instance_settings_service


class FakeSmtp:
    """Captures what would have been sent instead of opening a real
    connection — smtplib.SMTP/SMTP_SSL are monkeypatched to this class."""
    instances = []

    def __init__(self, host, port, timeout=None):
        self.host = host
        self.port = port
        self.started_tls = False
        self.logged_in = None
        self.sent = None
        FakeSmtp.instances.append(self)

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def starttls(self):
        self.started_tls = True

    def login(self, username, password):
        self.logged_in = (username, password)

    def sendmail(self, from_addr, to_addrs, message):
        self.sent = (from_addr, to_addrs, message)


@pytest.fixture(autouse=True)
def _fake_smtp(monkeypatch):
    FakeSmtp.instances = []
    monkeypatch.setattr("smtplib.SMTP", FakeSmtp)
    monkeypatch.setattr("smtplib.SMTP_SSL", FakeSmtp)
    yield


def _configure_smtp(db):
    instance_settings_service.set_smtp_settings(
        db, "smtp.example.com", 587, "bot", "secret", "moneyman@example.com", "starttls",
    )


def test_send_email_fails_clearly_when_smtp_not_configured(db):
    with pytest.raises(email_service.EmailNotConfiguredError):
        email_service.send_email(db, "someone@example.com", "Subject", "Body")
    assert FakeSmtp.instances == []


def test_send_email_uses_configured_smtp_settings(db):
    _configure_smtp(db)
    email_service.send_email(db, "someone@example.com", "Hello", "Body text")

    assert len(FakeSmtp.instances) == 1
    smtp = FakeSmtp.instances[0]
    assert smtp.host == "smtp.example.com"
    assert smtp.port == 587
    assert smtp.started_tls is True
    assert smtp.logged_in == ("bot", "secret")
    from_addr, to_addrs, message = smtp.sent
    assert from_addr == "moneyman@example.com"
    assert to_addrs == ["someone@example.com"]
    assert "Body text" in message


def test_send_email_ssl_encryption_skips_starttls(db):
    instance_settings_service.set_smtp_settings(
        db, "smtp.example.com", 465, "", "", "moneyman@example.com", "ssl",
    )
    email_service.send_email(db, "someone@example.com", "Hello", "Body")
    assert FakeSmtp.instances[0].started_tls is False


def test_admin_email_settings_round_trip(client):
    resp = client.get("/api/admin/email-settings")
    assert resp.status_code == 200
    assert resp.json()["configured"] is False

    put = client.put("/api/admin/email-settings", json={
        "smtp_host": "smtp.example.com", "smtp_port": 587, "smtp_username": "bot",
        "smtp_password": "secret", "smtp_from_address": "moneyman@example.com",
        "smtp_encryption": "starttls",
    })
    assert put.status_code == 200, put.text
    body = put.json()
    assert body["configured"] is True
    assert body["smtp_host"] == "smtp.example.com"
    assert "smtp_password" not in body  # never echoed back

    test_resp = client.post("/api/admin/email-settings/test", json={"to": "me@example.com"})
    assert test_resp.status_code == 204
    assert len(FakeSmtp.instances) == 1


def test_admin_email_settings_update_with_blank_password_keeps_existing_one(client, db):
    # GET never echoes the password back, so the settings form necessarily
    # re-submits a blank password field whenever the admin only changes some
    # OTHER setting — that must not silently wipe out the stored password.
    client.put("/api/admin/email-settings", json={
        "smtp_host": "smtp.example.com", "smtp_port": 587, "smtp_username": "bot",
        "smtp_password": "secret", "smtp_from_address": "moneyman@example.com",
        "smtp_encryption": "starttls",
    })
    put = client.put("/api/admin/email-settings", json={
        "smtp_host": "smtp.example.com", "smtp_port": 2525, "smtp_username": "bot",
        "smtp_password": "", "smtp_from_address": "moneyman@example.com",
        "smtp_encryption": "starttls",
    })
    assert put.status_code == 200, put.text
    assert put.json()["smtp_port"] == 2525

    email_service.send_email(db, "someone@example.com", "Hello", "Body")
    assert FakeSmtp.instances[-1].logged_in == ("bot", "secret")


def test_admin_email_settings_requires_admin(client, db):
    from core import security
    from models.user import UserModel
    from fastapi.testclient import TestClient
    import main

    non_admin = UserModel(username="notadmin", email="na@example.com",
                           hashed_password=security.hash_password("x" * 12), is_admin=False, is_active=True)
    db.add(non_admin); db.commit()
    c = TestClient(main.app)
    c.headers.update({"Authorization": f"Bearer {security.create_access_token(non_admin.id)}"})
    assert c.get("/api/admin/email-settings").status_code == 403


def test_annual_reminder_sends_once_past_a_year_and_not_again(db, test_user_id):
    from models.user import UserModel

    _configure_smtp(db)
    user = db.query(UserModel).filter(UserModel.id == test_user_id).first()
    user.password_changed_at = datetime.utcnow() - timedelta(days=400)
    db.commit()

    sent = email_service.send_annual_password_reminders(db)
    assert sent == 1
    assert len(FakeSmtp.instances) == 1
    db.refresh(user)
    assert user.password_reminder_sent_at is not None

    # Running it again the same day must NOT re-send — already reminded
    # this cycle (password_reminder_sent_at >= password_changed_at).
    FakeSmtp.instances = []
    sent_again = email_service.send_annual_password_reminders(db)
    assert sent_again == 0
    assert FakeSmtp.instances == []


def test_annual_reminder_skips_users_under_a_year(db, test_user_id):
    from models.user import UserModel

    _configure_smtp(db)
    user = db.query(UserModel).filter(UserModel.id == test_user_id).first()
    user.password_changed_at = datetime.utcnow() - timedelta(days=10)
    db.commit()

    assert email_service.send_annual_password_reminders(db) == 0


def test_annual_reminder_is_a_noop_when_smtp_not_configured(db, test_user_id):
    from models.user import UserModel

    user = db.query(UserModel).filter(UserModel.id == test_user_id).first()
    user.password_changed_at = datetime.utcnow() - timedelta(days=400)
    db.commit()

    assert email_service.send_annual_password_reminders(db) == 0
    assert FakeSmtp.instances == []


# --- failure handling, plaintext/no-auth relays, message shape, scheduler ---

@pytest.mark.parametrize("exc", [__import__("smtplib").SMTPException("boom"), OSError("connection refused")])
def test_send_email_wraps_transport_errors_in_email_send_error(db, monkeypatch, exc):
    _configure_smtp(db)

    def _raise(self, *a, **k):
        raise exc
    monkeypatch.setattr(FakeSmtp, "sendmail", _raise)

    with pytest.raises(email_service.EmailSendError, match="Could not send email"):
        email_service.send_email(db, "someone@example.com", "Hello", "Body")


def test_send_email_wraps_login_failure(db, monkeypatch):
    import smtplib
    _configure_smtp(db)

    def _bad_login(self, *a):
        raise smtplib.SMTPAuthenticationError(535, b"bad credentials")
    monkeypatch.setattr(FakeSmtp, "login", _bad_login)

    with pytest.raises(email_service.EmailSendError):
        email_service.send_email(db, "someone@example.com", "Hello", "Body")


def test_send_email_unencrypted_relay_without_credentials(db):
    # A local/internal relay: no TLS, no auth. Must neither STARTTLS nor login.
    instance_settings_service.set_smtp_settings(
        db, "relay.internal", 25, "", "", "moneyman@example.com", "none",
    )
    email_service.send_email(db, "someone@example.com", "Hello", "Body")

    smtp = FakeSmtp.instances[0]
    assert (smtp.host, smtp.port) == ("relay.internal", 25)
    assert smtp.started_tls is False
    assert smtp.logged_in is None
    assert smtp.sent is not None


def test_send_email_ssl_with_credentials_logs_in(db):
    instance_settings_service.set_smtp_settings(
        db, "smtp.example.com", 465, "bot", "secret", "moneyman@example.com", "ssl",
    )
    email_service.send_email(db, "someone@example.com", "Hello", "Body")
    assert FakeSmtp.instances[0].logged_in == ("bot", "secret")


def test_send_email_builds_multipart_with_html_alternative(db):
    import email as email_lib
    _configure_smtp(db)
    email_service.send_email(db, "someone@example.com", "Subj", "plain body", html="<p>html body</p>")

    msg = email_lib.message_from_string(FakeSmtp.instances[0].sent[2])
    assert msg["Subject"] == "Subj"
    assert msg["From"] == "moneyman@example.com"
    assert msg["To"] == "someone@example.com"
    types = [p.get_content_type() for p in msg.get_payload()]
    assert types == ["text/plain", "text/html"]


def test_send_email_without_html_is_plain_text_only(db):
    import email as email_lib
    _configure_smtp(db)
    email_service.send_email(db, "someone@example.com", "Subj", "plain body")
    msg = email_lib.message_from_string(FakeSmtp.instances[0].sent[2])
    assert [p.get_content_type() for p in msg.get_payload()] == ["text/plain"]


def _decoded_parts(raw):
    """Plain+html bodies of a sent message, transfer-decoded (bodies with
    non-ASCII characters such as an em dash go out base64-encoded)."""
    import email as email_lib
    msg = email_lib.message_from_string(raw)
    return [p.get_payload(decode=True).decode(p.get_content_charset() or "utf-8")
            for p in msg.get_payload()]


def test_invite_email_contains_link_and_role(db):
    _configure_smtp(db)
    email_service.send_invite_email(db, "new@example.com", "https://m.example/invite/abc", is_admin=True)
    message = "\n".join(_decoded_parts(FakeSmtp.instances[0].sent[2]))
    assert "https://m.example/invite/abc" in message
    assert "an admin user" in message
    assert FakeSmtp.instances[0].sent[1] == ["new@example.com"]

    email_service.send_invite_email(db, "new2@example.com", "https://m.example/invite/def", is_admin=False)
    assert "a user" in "\n".join(_decoded_parts(FakeSmtp.instances[1].sent[2]))


def test_password_reset_email_contains_link(db):
    _configure_smtp(db)
    email_service.send_password_reset_email(db, "me@example.com", "https://m.example/reset/xyz")
    plain, html = _decoded_parts(FakeSmtp.instances[0].sent[2])
    for body in (plain, html):
        assert "https://m.example/reset/xyz" in body
        assert "expires in 2 hours" in body


def test_email_settings_test_endpoint_reports_not_configured_and_send_failure(client, monkeypatch):
    not_configured = client.post("/api/admin/email-settings/test", json={"to": "me@example.com"})
    assert not_configured.status_code >= 400
    assert FakeSmtp.instances == []

    client.put("/api/admin/email-settings", json={
        "smtp_host": "smtp.example.com", "smtp_port": 587, "smtp_username": "bot",
        "smtp_password": "secret", "smtp_from_address": "moneyman@example.com",
        "smtp_encryption": "starttls",
    })

    def _raise(self, *a, **k):
        raise OSError("unreachable")
    monkeypatch.setattr(FakeSmtp, "sendmail", _raise)
    failed = client.post("/api/admin/email-settings/test", json={"to": "me@example.com"})
    assert failed.status_code >= 400
    assert "unreachable" in failed.text


def test_annual_reminder_failure_does_not_mark_sent_and_does_not_abort_others(db, test_user_id, monkeypatch):
    from core import security
    from models.user import UserModel

    _configure_smtp(db)
    old = datetime.utcnow() - timedelta(days=400)
    u1 = db.query(UserModel).filter(UserModel.id == test_user_id).first()
    u1.password_changed_at = old
    u2 = UserModel(username="second", email="second@example.com",
                   hashed_password=security.hash_password("x" * 12), is_active=True,
                   password_changed_at=old)
    db.add(u2); db.commit()

    real = email_service.send_password_reminder_email

    def _flaky(db_, to):
        if to == u1.email:
            raise email_service.EmailSendError("down")
        real(db_, to)
    monkeypatch.setattr(email_service, "send_password_reminder_email", _flaky)

    assert email_service.send_annual_password_reminders(db) == 1
    db.refresh(u1); db.refresh(u2)
    assert u1.password_reminder_sent_at is None   # retried on the next daily run
    assert u2.password_reminder_sent_at is not None


def test_annual_reminder_skips_inactive_and_emailless_users(db, test_user_id):
    from core import security
    from models.user import UserModel

    _configure_smtp(db)
    old = datetime.utcnow() - timedelta(days=400)
    db.query(UserModel).filter(UserModel.id == test_user_id).update(
        {"is_active": False, "password_changed_at": old})
    db.add(UserModel(username="noemail", email=None,
                     hashed_password=security.hash_password("x" * 12), is_active=True,
                     password_changed_at=old))
    db.commit()

    assert email_service.send_annual_password_reminders(db) == 0
    assert FakeSmtp.instances == []


def test_run_password_reminder_check_opens_and_closes_its_own_session(monkeypatch):
    import core.database

    calls = {}

    class _Db:
        def close(self):
            calls["closed"] = True
    monkeypatch.setattr(core.database, "SessionLocal", lambda: _Db())
    monkeypatch.setattr(email_service, "send_annual_password_reminders",
                        lambda db: calls.setdefault("ran", True))
    email_service.run_password_reminder_check()
    assert calls == {"ran": True, "closed": True}


def test_run_password_reminder_check_closes_session_even_when_job_raises(monkeypatch):
    import core.database

    calls = {}

    class _Db:
        def close(self):
            calls["closed"] = True
    monkeypatch.setattr(core.database, "SessionLocal", lambda: _Db())

    def _boom(db):
        raise RuntimeError("x")
    monkeypatch.setattr(email_service, "send_annual_password_reminders", _boom)
    with pytest.raises(RuntimeError):
        email_service.run_password_reminder_check()
    assert calls["closed"] is True
