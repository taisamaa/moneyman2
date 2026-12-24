"""v0.13.5 security hardening: sessions ended by a password change, forced password change enforced by the server, refresh-token
theft detection, per-account lockout, TOTP replay, constant-time unknown-user login, password strength, emailed-link host,
upload size cap, limiter housekeeping, signing-key check."""
import time
from datetime import datetime, timedelta, timezone

import pyotp
import pytest
from fastapi.testclient import TestClient

import main
from core import config, rate_limit, security
from models.refresh_token import RefreshTokenModel
from models.user import UserModel

USER = "testuser"
PW = "test-password-not-for-production"


def _fresh():
    return TestClient(main.app)


def _login(c=None, username=USER, password=PW):
    c = c or _fresh()
    r = c.post("/api/auth/login", json={"username": username, "password": password})
    assert r.status_code == 200, r.text
    return r.json()


def _bearer(tokens):
    return {"Authorization": f"Bearer {tokens['access_token']}"}


# ── a password change ends the other sessions ─────────────────────────────────────────────────────────────────────────

def test_changing_password_signs_out_other_sessions_but_keeps_the_callers(db):
    phone, laptop = _login(), _login()
    c = _fresh()
    r = c.post("/api/auth/password", headers=_bearer(phone), json={
        "current_password": PW, "new_password": "a-brand-new-passphrase", "keep_refresh_token": phone["refresh_token"]})
    assert r.status_code == 204, r.text
    assert c.post("/api/auth/refresh", json={"refresh_token": laptop["refresh_token"]}).status_code == 401
    assert c.post("/api/auth/refresh", json={"refresh_token": phone["refresh_token"]}).status_code == 200


def test_changing_password_without_naming_a_session_signs_everything_out():
    phone = _login()
    c = _fresh()
    assert c.post("/api/auth/password", headers=_bearer(phone),
                  json={"current_password": PW, "new_password": "a-brand-new-passphrase"}).status_code == 204
    assert c.post("/api/auth/refresh", json={"refresh_token": phone["refresh_token"]}).status_code == 401


# ── password strength ─────────────────────────────────────────────────────────────────────────────────────────────────

@pytest.mark.parametrize("weak", ["password123", "12345678", "TESTUSER", "aaaaaaaaaa", "Welcome123"])
def test_weak_passwords_are_refused_on_change(weak):
    r = _fresh().post("/api/auth/password", headers=_bearer(_login()), json={"current_password": PW, "new_password": weak})
    assert r.status_code == 422, (weak, r.text)


def test_strength_rules():
    assert security.check_password_strength("short") is not None
    assert security.check_password_strength("correct horse battery") is None
    assert security.check_password_strength("MoneyMan", "x") is not None
    assert security.check_password_strength("Sam-the-user", "sam-the-user") is not None


def test_a_weak_password_is_refused_on_reset_and_the_link_stays_usable(db):
    from services import password_reset_service
    user = db.query(UserModel).filter(UserModel.username == USER).first()
    raw = password_reset_service.create_reset_token(db, user)
    c = _fresh()
    assert c.post("/api/auth/reset-password", json={"token": raw, "new_password": "password123"}).status_code == 422
    assert c.get(f"/api/auth/reset-password/{raw}").json()["valid"] is True
    assert c.post("/api/auth/reset-password", json={"token": raw, "new_password": "a-good-long-one-1"}).status_code == 204


# ── the server enforces the forced password change ────────────────────────────────────────────────────────────────────

def test_a_temporary_password_can_only_be_used_to_change_it(client):
    temp = client.post("/api/auth/admin/users", json={"username": "newbie"}).json()["temp_password"]
    c = _fresh()
    tokens = _login(c, "newbie", temp)
    assert tokens["must_change_password"] is True
    headers = _bearer(tokens)

    blocked = c.get("/api/accounts", headers=headers)
    assert blocked.status_code == 403
    assert blocked.json()["detail"]["code"] == "password_change_required"
    assert c.get("/api/auth/me", headers=headers).status_code == 200            # needed to get through the change

    assert c.post("/api/auth/password", headers=headers,
                  json={"current_password": temp, "new_password": "my-own-new-passphrase"}).status_code == 204
    assert c.get("/api/accounts", headers=headers).status_code == 200            # same access token, now allowed


# ── refresh-token theft detection ─────────────────────────────────────────────────────────────────────────────────────

def _age_rotation(db, raw_token, seconds):
    row = db.query(RefreshTokenModel).filter(RefreshTokenModel.token_hash == security.hash_refresh_token(raw_token)).first()
    row.rotated_at = datetime.now(timezone.utc) - timedelta(seconds=seconds)
    db.commit()


def test_replaying_a_used_refresh_token_later_ends_every_session(db):
    c = _fresh()
    first = _login(c)
    second = _login(c)                                        # another device
    rotated = c.post("/api/auth/refresh", json={"refresh_token": first["refresh_token"]}).json()
    _age_rotation(db, first["refresh_token"], 120)

    assert c.post("/api/auth/refresh", json={"refresh_token": first["refresh_token"]}).status_code == 401   # the thief
    assert c.post("/api/auth/refresh", json={"refresh_token": rotated["refresh_token"]}).status_code == 401  # and everyone else
    assert c.post("/api/auth/refresh", json={"refresh_token": second["refresh_token"]}).status_code == 401


def test_an_immediate_retry_of_a_refresh_is_refused_without_ending_other_sessions(db):
    c = _fresh()
    first = _login(c)
    second = _login(c)
    c.post("/api/auth/refresh", json={"refresh_token": first["refresh_token"]})
    assert c.post("/api/auth/refresh", json={"refresh_token": first["refresh_token"]}).status_code == 401
    assert c.post("/api/auth/refresh", json={"refresh_token": second["refresh_token"]}).status_code == 200


def test_a_logged_out_token_being_presented_again_does_not_end_other_sessions(db):
    c = _fresh()
    old, other = _login(c), _login(c)
    c.post("/api/auth/logout", json={"refresh_token": old["refresh_token"]})
    assert c.post("/api/auth/refresh", json={"refresh_token": old["refresh_token"]}).status_code == 401
    assert c.post("/api/auth/refresh", json={"refresh_token": other["refresh_token"]}).status_code == 200


# ── per-account lockout, timing ───────────────────────────────────────────────────────────────────────────────────────

def test_ten_wrong_passwords_lock_that_account_even_for_the_right_one():
    c = _fresh()
    for _ in range(10):
        assert c.post("/api/auth/login", json={"username": USER, "password": "wrong-wrong"}).status_code == 401
    locked = c.post("/api/auth/login", json={"username": USER, "password": PW})
    assert locked.status_code == 429
    assert "Retry-After" in locked.headers


def test_a_correct_sign_in_clears_the_failure_count():
    c = _fresh()
    for _ in range(9):
        c.post("/api/auth/login", json={"username": USER, "password": "wrong-wrong"})
    _login(c)
    for _ in range(9):
        assert c.post("/api/auth/login", json={"username": USER, "password": "wrong-wrong"}).status_code == 401
    assert c.post("/api/auth/login", json={"username": USER, "password": PW}).status_code == 200


def test_unknown_and_known_usernames_get_the_same_answer_and_both_pay_for_a_hash(monkeypatch):
    spent = []
    real = security.burn_password_check
    monkeypatch.setattr(security, "burn_password_check", lambda p: (spent.append(p), real(p))[1])
    c = _fresh()
    ghost = c.post("/api/auth/login", json={"username": "no-such-person", "password": "whatever-1"})
    real_user = c.post("/api/auth/login", json={"username": USER, "password": "whatever-1"})
    assert ghost.status_code == real_user.status_code == 401
    assert ghost.json() == real_user.json()
    assert spent == ["whatever-1"]            # only the unknown name takes the stand-in path; the real one verified its hash


# ── authenticator codes ───────────────────────────────────────────────────────────────────────────────────────────────

def _enrol(client):
    enroll = client.post("/api/auth/mfa/enroll").json()
    secret = dict(p.split("=") for p in enroll["provisioning_uri"].split("?")[1].split("&"))["secret"]
    return pyotp.TOTP(secret)


def test_a_totp_code_works_once(client):
    totp = _enrol(client)
    assert client.post("/api/auth/mfa/confirm", json={"totp_code": totp.at(time.time() - 30)}).status_code == 204
    c = _fresh()
    code = totp.now()
    challenge = c.post("/api/auth/login", json={"username": USER, "password": PW}).json()["challenge_token"]
    assert c.post("/api/auth/login/mfa", json={"challenge_token": challenge, "totp_code": code}).status_code == 200
    again = c.post("/api/auth/login", json={"username": USER, "password": PW}).json()["challenge_token"]
    assert c.post("/api/auth/login/mfa", json={"challenge_token": again, "totp_code": code}).status_code == 401
    # an older code from the same window is dead too, a newer one is fine
    assert c.post("/api/auth/login/mfa", json={"challenge_token": again, "totp_code": totp.at(time.time() - 30)}).status_code == 401
    assert c.post("/api/auth/login/mfa", json={"challenge_token": again, "totp_code": totp.at(time.time() + 30)}).status_code == 200


def test_ten_wrong_second_step_codes_lock_that_account(client):
    totp = _enrol(client)
    client.post("/api/auth/mfa/confirm", json={"totp_code": totp.at(time.time() - 30)})
    c = _fresh()
    challenge = c.post("/api/auth/login", json={"username": USER, "password": PW}).json()["challenge_token"]
    for _ in range(10):
        assert c.post("/api/auth/login/mfa", json={"challenge_token": challenge, "totp_code": "000000"}).status_code == 401
    assert c.post("/api/auth/login/mfa", json={"challenge_token": challenge, "totp_code": totp.at(time.time() + 30)}).status_code == 429


# ── emailed links ─────────────────────────────────────────────────────────────────────────────────────────────────────

def test_reset_link_uses_the_configured_public_url_not_the_host_header(db, monkeypatch):
    from services import instance_settings_service
    sent = []
    monkeypatch.setattr("services.email_service.send_password_reset_email", lambda db, to, link: sent.append(link))
    instance_settings_service.set_smtp_settings(db, "smtp.example.com", 587, "", "", "moneyman@example.com", "none")
    monkeypatch.setattr(config, "PUBLIC_BASE_URL", "https://money.example.com")
    r = _fresh().post("/api/auth/forgot-password", json={"email": "testuser@example.com"}, headers={"Host": "evil.example.net"})
    assert r.status_code == 200
    assert sent and sent[0].startswith("https://money.example.com/reset-password/")
    assert "evil" not in sent[0]


def test_invite_link_uses_the_configured_public_url(client, monkeypatch):
    monkeypatch.setattr(config, "PUBLIC_BASE_URL", "https://money.example.com")
    r = client.post("/api/auth/admin/invites", json={}, headers={"Host": "evil.example.net"})
    assert r.status_code == 201, r.text
    assert r.json()["deep_link"].startswith("https://money.example.com/invite/")


# ── uploads ───────────────────────────────────────────────────────────────────────────────────────────────────────────

def test_an_oversized_upload_is_refused_with_413(client, monkeypatch):
    monkeypatch.setattr(config, "MAX_UPLOAD_MB", 0)
    r = client.post("/api/import/statement", data={"account_id": "1"}, files={"file": ("s.csv", b"date,amount\n2026-01-01,5\n")})
    assert r.status_code == 413


def test_an_upload_under_the_cap_is_still_read(client):
    r = client.post("/api/import/statement", data={"account_id": "999"}, files={"file": ("s.csv", b"date,amount\n")})
    assert r.status_code != 413


# ── housekeeping ──────────────────────────────────────────────────────────────────────────────────────────────────────

def test_the_limiter_forgets_callers_whose_hits_have_aged_out():
    lim = rate_limit.SlidingWindowLimiter(max_requests=5, window_seconds=0.01)
    for i in range(50):
        lim.check(f"ip-{i}")
    time.sleep(0.05)
    lim._last_sweep = 0
    lim.check("someone-new")
    assert len(lim._hits) == 1


def test_signing_key_check(monkeypatch):
    monkeypatch.setattr(config, "JWT_SECRET_KEY", "")
    assert "not set" in security.jwt_secret_problem()
    monkeypatch.setattr(config, "JWT_SECRET_KEY", "short")
    assert "only 5 characters" in security.jwt_secret_problem()
    monkeypatch.setattr(config, "JWT_SECRET_KEY", "x" * 48)
    assert security.jwt_secret_problem() is None
