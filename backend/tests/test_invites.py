"""Invite flow (routers/auth_router.py's /admin/invites + public /invites
routes, services/invite_service.py): admin create/list/revoke, public
lookup/accept, and the double-redemption race guard."""
from datetime import datetime, timedelta, timezone

import pytest

from core import security
from core.rate_limit import _invite_limiter
from models.user import UserModel
from models.user_invite import UserInviteModel


@pytest.fixture(autouse=True)
def _reset_rate_limiter():
    """The limiter is a module-level singleton shared across tests — clear
    its state before each test so one test's requests never count against
    another's budget."""
    _invite_limiter._hits.clear()
    yield


def _non_admin_client(db_session_factory=None):
    from ledger_helpers import make_user
    return make_user("not_an_admin")[0]


def test_non_admin_cannot_create_list_or_revoke_invites():
    c = _non_admin_client()
    assert c.post("/api/auth/admin/invites", json={}).status_code == 403
    assert c.get("/api/auth/admin/invites").status_code == 403
    assert c.delete("/api/auth/admin/invites/1").status_code == 403


def test_admin_create_invite_returns_token_and_web_redirect_link(client):
    resp = client.post("/api/auth/admin/invites", json={})
    assert resp.status_code == 201, resp.text
    body = resp.json()
    assert body["token"]
    # Points at the http(s) redirect page, not the raw custom scheme
    # directly — QR scanners often can't hand a custom scheme to an
    # installed app, but a real webpage can reliably redirect into one.
    assert body["deep_link"].endswith(f"/invite/{body['token']}")
    assert body["deep_link"].startswith("http")
    assert body["expires_at"]


def test_invite_redirect_page_embeds_deep_link_and_token(client, unauthenticated_client):
    token = client.post("/api/auth/admin/invites", json={}).json()["token"]
    resp = unauthenticated_client.get(f"/invite/{token}")
    assert resp.status_code == 200
    assert resp.headers["content-type"].startswith("text/html")
    assert f"moneyman://invite?token={token}" in resp.text
    assert "host=" in resp.text
    assert token in resp.text


def test_admin_create_invite_with_email_but_no_smtp_returns_emailed_false(client):
    resp = client.post("/api/auth/admin/invites", json={"is_admin": False, "email": "new@example.com"})
    assert resp.status_code == 201, resp.text
    # No SMTP configured — the link is still returned either way, but the
    # admin UI needs to know to show "copy link" rather than "emailed".
    assert resp.json()["emailed"] is False


def test_admin_create_invite_with_email_and_smtp_configured_sends_it(client, db, monkeypatch):
    from services import instance_settings_service

    sent = []

    class FakeSmtp:
        def __init__(self, host, port, timeout=None):
            pass

        def __enter__(self):
            return self

        def __exit__(self, *exc):
            return False

        def starttls(self):
            pass

        def login(self, u, p):
            pass

        def sendmail(self, from_addr, to_addrs, message):
            sent.append((to_addrs, message))

    monkeypatch.setattr("smtplib.SMTP", FakeSmtp)
    instance_settings_service.set_smtp_settings(
        db, "smtp.example.com", 587, "", "", "moneyman@example.com", "none",
    )

    resp = client.post("/api/auth/admin/invites", json={"is_admin": False, "email": "new@example.com"})
    assert resp.status_code == 201, resp.text
    assert resp.json()["emailed"] is True
    assert len(sent) == 1
    to_addrs, message = sent[0]
    assert to_addrs == ["new@example.com"]
    assert "/invite/" in message


def test_admin_list_invites_shows_pending_status(client):
    client.post("/api/auth/admin/invites", json={})
    resp = client.get("/api/auth/admin/invites")
    assert resp.status_code == 200
    invites = resp.json()
    assert len(invites) == 1
    assert invites[0]["status"] == "pending"
    assert invites[0]["used_at"] is None
    assert invites[0]["revoked_at"] is None


def test_admin_revoke_invite_marks_it_revoked_and_blocks_accept(client, unauthenticated_client):
    create_resp = client.post("/api/auth/admin/invites", json={})
    token = create_resp.json()["token"]
    invite_id = client.get("/api/auth/admin/invites").json()[0]["id"]

    revoke_resp = client.delete(f"/api/auth/admin/invites/{invite_id}")
    assert revoke_resp.status_code == 204

    status_after = client.get("/api/auth/admin/invites").json()[0]
    assert status_after["status"] == "revoked"

    accept_resp = unauthenticated_client.post(
        f"/api/auth/invites/{token}/accept", json={"username": "newbie", "password": "a-long-password"}
    )
    assert accept_resp.status_code == 400


def test_lookup_unknown_token_reports_not_found(unauthenticated_client):
    resp = unauthenticated_client.get("/api/auth/invites/not-a-real-token")
    assert resp.status_code == 200
    body = resp.json()
    assert body["valid"] is False
    assert body["reason"] == "not_found"
    # Public lookup must never leak who created it.
    assert "created_by_user_id" not in body


def test_lookup_valid_token_reports_valid_and_metadata(client, unauthenticated_client):
    token = client.post("/api/auth/admin/invites", json={}).json()["token"]
    resp = unauthenticated_client.get(f"/api/auth/invites/{token}")
    body = resp.json()
    assert body["valid"] is True
    assert "is_admin" not in body  # an invite never creates an admin (one per instance)
    assert body["expires_at"]


def test_lookup_expired_token_reports_expired(client, unauthenticated_client, db):
    token = client.post("/api/auth/admin/invites", json={}).json()["token"]
    invite = db.query(UserInviteModel).order_by(UserInviteModel.id.desc()).first()
    invite.expires_at = datetime.now(timezone.utc) - timedelta(hours=1)
    db.commit()

    resp = unauthenticated_client.get(f"/api/auth/invites/{token}")
    body = resp.json()
    assert body["valid"] is False
    assert body["reason"] == "expired"


def test_accept_invite_creates_active_user_with_no_forced_password_change(
    client, unauthenticated_client, db
):
    token = client.post("/api/auth/admin/invites", json={}).json()["token"]

    resp = unauthenticated_client.post(
        f"/api/auth/invites/{token}/accept",
        json={"username": "newbie", "password": "a-long-enough-password"},
    )
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body["access_token"]
    assert body["refresh_token"]
    assert body["must_change_password"] is False

    new_user = db.query(UserModel).filter(UserModel.username == "newbie").first()
    assert new_user is not None
    assert new_user.is_active is True
    assert new_user.is_admin is False

    # Auto-login token actually authenticates.
    unauthenticated_client.headers.update({"Authorization": f"Bearer {body['access_token']}"})
    me = unauthenticated_client.get("/api/auth/me")
    assert me.json()["username"] == "newbie"

    # Categories (including "Ignored") were seeded for the new account.
    cats = unauthenticated_client.get("/api/expenses/categories", params={"kind": "expense"}).json()
    assert any(c["name"] == "Ignored" for c in cats)


def test_an_invite_can_never_create_an_admin(client, unauthenticated_client, db):
    """There is exactly one admin per instance — an is_admin flag on the request is ignored."""
    token = client.post("/api/auth/admin/invites", json={"is_admin": True}).json()["token"]
    unauthenticated_client.post(
        f"/api/auth/invites/{token}/accept", json={"username": "newadmin", "password": "a-long-enough-password"}
    )
    new_user = db.query(UserModel).filter(UserModel.username == "newadmin").first()
    assert new_user.is_admin is False


def test_new_account_appears_in_admin_user_list(client, unauthenticated_client):
    token = client.post("/api/auth/admin/invites", json={}).json()["token"]
    unauthenticated_client.post(
        f"/api/auth/invites/{token}/accept", json={"username": "visible-newbie", "password": "a-long-enough-password"}
    )
    users = client.get("/api/auth/admin/users").json()
    assert any(u["username"] == "visible-newbie" for u in users)


def test_accept_invite_rejects_duplicate_username(client, unauthenticated_client):
    token = client.post("/api/auth/admin/invites", json={}).json()["token"]
    resp = unauthenticated_client.post(
        f"/api/auth/invites/{token}/accept", json={"username": "testuser", "password": "a-long-enough-password"}
    )
    assert resp.status_code == 409


def test_accept_invite_rejects_short_password(client, unauthenticated_client):
    token = client.post("/api/auth/admin/invites", json={}).json()["token"]
    resp = unauthenticated_client.post(
        f"/api/auth/invites/{token}/accept", json={"username": "shortpw", "password": "short"}
    )
    assert resp.status_code == 422


def test_accept_invite_twice_rejects_second_attempt(client, unauthenticated_client):
    token = client.post("/api/auth/admin/invites", json={}).json()["token"]
    first = unauthenticated_client.post(
        f"/api/auth/invites/{token}/accept", json={"username": "first-taker", "password": "a-long-enough-password"}
    )
    assert first.status_code == 200

    second = unauthenticated_client.post(
        f"/api/auth/invites/{token}/accept", json={"username": "second-taker", "password": "a-long-enough-password"}
    )
    assert second.status_code == 400


def test_accept_unknown_token_rejected(unauthenticated_client):
    resp = unauthenticated_client.post(
        "/api/auth/invites/not-a-real-token/accept",
        json={"username": "ghost", "password": "a-long-enough-password"},
    )
    assert resp.status_code == 404


def test_invite_routes_are_rate_limited(client, unauthenticated_client):
    token = client.post("/api/auth/admin/invites", json={}).json()["token"]
    responses = [unauthenticated_client.get(f"/api/auth/invites/{token}") for _ in range(15)]
    statuses = [r.status_code for r in responses]
    assert 429 in statuses
