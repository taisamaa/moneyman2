"""Regressions for the security review: invite-page XSS, the bootstrap password, MFA re-enroll, emailed-link trust, per-route rate
limits, the SMTP password at rest, backup errors, and the Jenkins tag check."""
import os
import sqlite3
import time

import pyotp
import pytest
from fastapi.testclient import TestClient

import main
from core import config, rate_limit
from services import admin_ops_service, email_service, instance_settings_service


def _fresh():
    return TestClient(main.app)


# ── invite / reset pages ──────────────────────────────────────────────────────────────────────────────────────────────

def test_the_invite_page_escapes_the_token():
    r = _fresh().get("/invite/%3Cimg%20src=x%20onerror=alert(1)%3E")
    assert r.status_code == 200
    assert "<img" not in r.text
    assert "&lt;img" in r.text


def test_the_redirect_pages_hand_the_app_the_public_url_not_the_request_host(monkeypatch):
    monkeypatch.setattr(config, "PUBLIC_BASE_URL", "https://money.example.com")
    for path in ("/invite/abc", "/reset-password/abc"):
        r = _fresh().get(path, headers={"Host": "evil.example.net"})
        assert "money.example.com" in r.text.replace("%3A", ":").replace("%2F", "/")
        assert "evil.example.net" not in r.text


# ── reset links are never built from the Host header ──────────────────────────────────────────────────────────────────

def test_no_reset_email_is_sent_without_a_public_url(db, monkeypatch):
    sent = []
    monkeypatch.setattr("services.email_service.send_password_reset_email", lambda db, to, link: sent.append(link))
    instance_settings_service.set_smtp_settings(db, "smtp.example.com", 587, "", "", "moneyman@example.com", "none")
    monkeypatch.setattr(config, "PUBLIC_BASE_URL", "")
    r = _fresh().post("/api/auth/forgot-password", json={"email": "testuser@example.com"}, headers={"Host": "evil.example.net"})
    assert r.status_code == 200
    assert sent == []


def test_reset_lookup_ignores_the_case_of_the_email(db, monkeypatch):
    sent = []
    monkeypatch.setattr("services.email_service.send_password_reset_email", lambda db, to, link: sent.append(to))
    instance_settings_service.set_smtp_settings(db, "smtp.example.com", 587, "", "", "moneyman@example.com", "none")
    monkeypatch.setattr(config, "PUBLIC_BASE_URL", "https://money.example.com")
    assert _fresh().post("/api/auth/forgot-password", json={"email": "TestUser@Example.com"}).status_code == 200
    assert sent == ["testuser@example.com"]


def test_links_in_emails_are_html_escaped(db, monkeypatch):
    captured = {}
    monkeypatch.setattr(email_service, "send_email", lambda db, to, subject, text, html=None: captured.update(html=html))
    email_service.send_password_reset_email(db, "a@b.c", 'https://x.example/"><script>alert(1)</script>')
    assert "<script>" not in captured["html"]


# ── MFA ───────────────────────────────────────────────────────────────────────────────────────────────────────────────

def test_enrolling_again_while_mfa_is_on_is_refused_and_changes_nothing(client):
    enroll = client.post("/api/auth/mfa/enroll").json()
    secret = dict(p.split("=") for p in enroll["provisioning_uri"].split("?")[1].split("&"))["secret"]
    assert client.post("/api/auth/mfa/confirm", json={"totp_code": pyotp.TOTP(secret).at(time.time() - 30)}).status_code == 204
    assert client.post("/api/auth/mfa/enroll").status_code == 409
    # the original authenticator still signs in
    c = _fresh()
    ch = c.post("/api/auth/login", json={"username": "testuser", "password": "test-password-not-for-production"}).json()
    assert "challenge_token" in ch
    ok = c.post("/api/auth/login/mfa", json={"challenge_token": ch["challenge_token"], "totp_code": pyotp.TOTP(secret).at(time.time() + 30)})
    assert ok.status_code == 200


# ── rate limits ───────────────────────────────────────────────────────────────────────────────────────────────────────

def test_hammering_the_reset_status_route_does_not_lock_sign_in():
    c = _fresh()
    codes = [c.get("/api/auth/reset-password/x").status_code for _ in range(rate_limit._reset_status_limiter.max_requests + 3)]
    assert 429 in codes
    r = c.post("/api/auth/login", json={"username": "testuser", "password": "test-password-not-for-production"})
    assert r.status_code == 200


# ── SMTP password at rest ─────────────────────────────────────────────────────────────────────────────────────────────

def test_the_smtp_password_is_stored_encrypted_and_read_back(db):
    instance_settings_service.set_smtp_settings(db, "smtp.example.com", 587, "u", "hunter2-relay", "m@example.com", "none")
    assert "hunter2-relay" not in instance_settings_service.get_setting(db, instance_settings_service.SMTP_PASSWORD)
    assert instance_settings_service.get_smtp_settings(db).password == "hunter2-relay"


def test_a_pre_encryption_smtp_password_still_reads(db):
    instance_settings_service.set_setting(db, instance_settings_service.SMTP_HOST, "smtp.example.com")
    instance_settings_service.set_setting(db, instance_settings_service.SMTP_FROM_ADDRESS, "m@example.com")
    instance_settings_service.set_setting(db, instance_settings_service.SMTP_PASSWORD, "legacy-plain")
    db.commit()
    assert instance_settings_service.get_smtp_settings(db).password == "legacy-plain"


# ── admin backups ─────────────────────────────────────────────────────────────────────────────────────────────────────

def test_backups_on_a_non_sqlite_database_are_a_409_not_a_crash(client, monkeypatch):
    monkeypatch.setenv("DATABASE_URL", "postgresql://u:p@h/db")
    r = client.post("/api/admin/backups")
    assert r.status_code == 409
    assert client.get("/api/admin/health").status_code == 200


def test_a_restore_never_overwrites_a_backup_with_its_safety_snapshot(tmp_path, monkeypatch):
    live = tmp_path / "live.db"
    sqlite3.connect(live).executescript("create table t(x); insert into t values (1);")
    backups = tmp_path / "backups"
    backups.mkdir()
    monkeypatch.setenv("DATABASE_URL", f"sqlite:///{live}")
    monkeypatch.setenv("BACKUP_DIR", str(backups))
    made = admin_ops_service.trigger_backup()["filename"]      # named for this second
    before = (backups / made).read_bytes()
    sqlite3.connect(live).executescript("insert into t values (2);")
    result = admin_ops_service.restore_backup(made)
    assert result["safety_snapshot"] != made
    assert (backups / made).read_bytes() == before


# ── CI ────────────────────────────────────────────────────────────────────────────────────────────────────────────────

def test_the_jenkinsfile_never_interpolates_the_tag_into_a_shell_script():
    text = open(os.path.join(os.path.dirname(__file__), "..", "..", "Jenkinsfile")).read()
    assert "${TAG_NAME}" not in text.split("stage('Build and push backend image')")[1].split("stage('Release APKs')")[0]


# ── migrations ────────────────────────────────────────────────────────────────────────────────────────────────────────

def _migrate(tmp_path, monkeypatch, revision):
    from alembic import command
    from alembic.config import Config

    url = f"sqlite:///{tmp_path / 'fresh.db'}"
    monkeypatch.setattr(config, "DATABASE_URL", url)
    cfg = Config("alembic.ini")
    cfg.attributes["configure_logger"] = False
    command.upgrade(cfg, revision)
    return url


def test_a_fresh_install_with_no_bootstrap_password_does_not_get_admin_admin(tmp_path, monkeypatch):
    from sqlalchemy import create_engine, text
    from core import security

    monkeypatch.delenv("BOOTSTRAP_ADMIN_PASSWORD", raising=False)
    url = _migrate(tmp_path, monkeypatch, "b2c3d4e5f6a7")
    with create_engine(url).connect() as conn:
        hashed, must_change = conn.execute(text("select hashed_password, must_change_password from users")).one()
    assert not security.verify_password("admin", hashed)
    assert must_change


def test_the_migration_seals_an_existing_plaintext_smtp_password(tmp_path, monkeypatch):
    from alembic import command
    from alembic.config import Config
    from sqlalchemy import create_engine, text

    url = _migrate(tmp_path, monkeypatch, "e8f9a0b1c2d3")
    engine = create_engine(url)
    with engine.begin() as conn:
        conn.execute(text("insert into instance_settings (key, value) values ('smtp_password', 'plain-relay-pw')"))
    cfg = Config("alembic.ini")
    cfg.attributes["configure_logger"] = False
    command.upgrade(cfg, "head")
    with engine.connect() as conn:
        stored = conn.execute(text("select value from instance_settings where key='smtp_password'")).scalar()
    assert stored.startswith("enc1:") and "plain-relay-pw" not in stored


def _upgrade_with_probe(tmp_path, monkeypatch, probe_key):
    """A pre-upgrade database with a plaintext SMTP password and a two-factor secret encrypted with `probe_key`."""
    from alembic import command
    from alembic.config import Config
    from cryptography.fernet import Fernet
    from sqlalchemy import create_engine, text

    url = _migrate(tmp_path, monkeypatch, "e8f9a0b1c2d3")
    engine = create_engine(url)
    with engine.begin() as conn:
        conn.execute(text("insert into instance_settings (key, value) values ('smtp_password', 'plain-relay-pw')"))
        conn.execute(text("update users set mfa_secret_encrypted = :v where id = (select min(id) from users)"),
                     {"v": Fernet(probe_key).encrypt(b"totp-secret").decode()})
    cfg = Config("alembic.ini")
    cfg.attributes["configure_logger"] = False
    command.upgrade(cfg, "head")
    with engine.connect() as conn:
        return conn.execute(text("select value from instance_settings where key='smtp_password'")).scalar()


def test_the_migration_does_not_seal_with_a_key_that_cannot_open_existing_secrets(tmp_path, monkeypatch):
    """A mistyped APP_ENCRYPTION_KEY must not lock the SMTP password away for good."""
    from cryptography.fernet import Fernet

    stored = _upgrade_with_probe(tmp_path, monkeypatch, Fernet.generate_key())  # some other key
    assert stored == "plain-relay-pw"


def test_the_migration_seals_when_the_key_opens_existing_secrets(tmp_path, monkeypatch):
    from core import config

    stored = _upgrade_with_probe(tmp_path, monkeypatch, config.APP_ENCRYPTION_KEY.encode())
    assert stored.startswith("enc1:")


# --- PLAID_ENV: only "sandbox" or "production", never a silent guess ---------------------------------

def test_plaid_client_refuses_an_unknown_environment_instead_of_guessing():
    import pytest
    from fastapi import HTTPException
    from core import plaid_client

    with pytest.raises(HTTPException) as exc:
        plaid_client._build_client(("client", "secret", "prod"))
    assert exc.value.status_code == 400
    assert "'prod'" in exc.value.detail and "sandbox" in exc.value.detail

    # the two real values still work
    plaid_client._build_client(("client", "secret", "sandbox"))
    plaid_client._build_client(("client", "secret", "production"))


def test_plaid_env_setting_forgives_case_and_spaces(monkeypatch):
    import importlib
    from core import config

    monkeypatch.setenv("PLAID_ENV", "  Production ")
    try:
        importlib.reload(config)
        assert config.PLAID_ENV == "production"
        monkeypatch.setenv("PLAID_ENV", "")
        importlib.reload(config)
        assert config.PLAID_ENV == "sandbox"
    finally:
        monkeypatch.undo()
        importlib.reload(config)


def test_log_lines_also_go_to_stdout_so_docker_logs_shows_the_bootstrap_password():
    """A fresh install logs a generated admin password once, before anyone can sign in to read the log file."""
    import logging
    import sys
    import main  # noqa: F401  (attaches the handlers)

    handlers = logging.getLogger().handlers
    assert any(getattr(h, "_moneyman_stdout", False) for h in handlers)
    assert sum(1 for h in handlers if getattr(h, "_moneyman_stdout", False)) == 1
