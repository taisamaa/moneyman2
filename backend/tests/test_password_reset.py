"""Self-service "forgot password" (services/password_reset_service.py,
routers/auth_router.py's /forgot-password + /reset-password endpoints).
Mocks smtplib the same way test_email_service.py does — no real network
calls."""
import email as email_lib

from services import instance_settings_service, password_reset_service


def _decoded_text_body(raw_message: str) -> str:
    """The reset email's body contains an em dash, which makes Python's
    email module pick base64 Content-Transfer-Encoding for the plain-text
    part (still valid, renders fine in any mail client) — so asserting on
    raw substrings of the message would break on that encoding choice
    rather than testing anything real. Decode it properly instead."""
    parsed = email_lib.message_from_string(raw_message)
    for part in parsed.walk():
        if part.get_content_type() == "text/plain":
            return part.get_payload(decode=True).decode("utf-8")
    raise AssertionError("no text/plain part found")


class FakeSmtp:
    instances = []

    def __init__(self, host, port, timeout=None):
        self.sent = None
        FakeSmtp.instances.append(self)

    def __enter__(self):
        return self

    def __exit__(self, *exc):
        return False

    def starttls(self):
        pass

    def login(self, username, password):
        pass

    def sendmail(self, from_addr, to_addrs, message):
        self.sent = (from_addr, to_addrs, message)


def _configure_smtp(db):
    instance_settings_service.set_smtp_settings(
        db, "smtp.example.com", 587, "", "", "moneyman@example.com", "none",
    )


def _fake_smtp(monkeypatch):
    FakeSmtp.instances = []
    monkeypatch.setattr("smtplib.SMTP", FakeSmtp)
    monkeypatch.setattr("smtplib.SMTP_SSL", FakeSmtp)


def test_forgot_password_always_returns_200_even_for_unknown_email(unauthenticated_client):
    resp = unauthenticated_client.post("/api/auth/forgot-password", json={"email": "nobody@example.com"})
    assert resp.status_code == 200


def test_forgot_password_is_a_noop_with_no_smtp_configured(unauthenticated_client, db, monkeypatch):
    _fake_smtp(monkeypatch)
    resp = unauthenticated_client.post("/api/auth/forgot-password", json={"email": "testuser@example.com"})
    assert resp.status_code == 200
    assert FakeSmtp.instances == []  # nothing sent — no SMTP configured


def test_forgot_password_emails_a_reset_link_for_a_real_registered_email(unauthenticated_client, db, monkeypatch):
    from core import config
    monkeypatch.setattr(config, "PUBLIC_BASE_URL", "https://money.example.com")
    _fake_smtp(monkeypatch)
    _configure_smtp(db)

    resp = unauthenticated_client.post("/api/auth/forgot-password", json={"email": "testuser@example.com"})
    assert resp.status_code == 200
    assert len(FakeSmtp.instances) == 1
    _, _, message = FakeSmtp.instances[0].sent
    assert "/reset-password/" in _decoded_text_body(message)


def test_reset_password_status_invalid_for_unknown_token(unauthenticated_client):
    resp = unauthenticated_client.get("/api/auth/reset-password/not-a-real-token")
    assert resp.status_code == 200
    assert resp.json()["valid"] is False


def test_full_reset_round_trip_sets_new_password_and_revokes_sessions(
    unauthenticated_client, client, db, test_user_id,
):
    from models.user import UserModel
    from models.refresh_token import RefreshTokenModel
    from core import security

    # An existing session to prove it gets revoked.
    login = unauthenticated_client.post(
        "/api/auth/login", json={"username": "testuser", "password": "test-password-not-for-production"},
    ).json()
    assert login["refresh_token"]

    raw_token = password_reset_service.create_reset_token(
        db, db.query(UserModel).filter(UserModel.id == test_user_id).first(),
    )

    status_resp = unauthenticated_client.get(f"/api/auth/reset-password/{raw_token}")
    assert status_resp.json()["valid"] is True

    reset = unauthenticated_client.post(
        "/api/auth/reset-password", json={"token": raw_token, "new_password": "a-brand-new-password-123"},
    )
    assert reset.status_code == 204, reset.text

    # Old password no longer works; new one does.
    old_login = unauthenticated_client.post(
        "/api/auth/login", json={"username": "testuser", "password": "test-password-not-for-production"},
    )
    assert old_login.status_code == 401
    new_login = unauthenticated_client.post(
        "/api/auth/login", json={"username": "testuser", "password": "a-brand-new-password-123"},
    )
    assert new_login.status_code == 200

    # The pre-reset session's refresh token is now revoked.
    refresh_attempt = unauthenticated_client.post(
        "/api/auth/refresh", json={"refresh_token": login["refresh_token"]},
    )
    assert refresh_attempt.status_code == 401

    # The token itself is single-use.
    replay = unauthenticated_client.post(
        "/api/auth/reset-password", json={"token": raw_token, "new_password": "yet-another-password-456"},
    )
    assert replay.status_code == 400


def test_reset_password_rejects_expired_token(unauthenticated_client, db, test_user_id):
    from datetime import datetime, timedelta
    from models.password_reset_token import PasswordResetTokenModel
    from core import security

    raw_token = security.create_refresh_token_value()
    db.add(PasswordResetTokenModel(
        token_hash=security.hash_refresh_token(raw_token),
        user_id=test_user_id,
        expires_at=datetime.utcnow() - timedelta(hours=1),  # already expired
    ))
    db.commit()

    resp = unauthenticated_client.post(
        "/api/auth/reset-password", json={"token": raw_token, "new_password": "does-not-matter-123"},
    )
    assert resp.status_code == 400
