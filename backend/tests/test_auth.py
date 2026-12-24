"""Auth API (routers/auth_router.py, services/auth_service.py): login, TOTP
MFA enroll/challenge, refresh-token rotation, logout, password change, and
admin-only user management. Registration is intentionally NOT tested as a
public endpoint — there isn't one; admin_create_user is the only path."""
import time

import pyotp
import pytest

from core import security
from models.refresh_token import RefreshTokenModel
from models.user import UserModel
# Bare "conftest", not "tests.conftest" — the dotted form imports it as a
# SEPARATE module object (pytest's own collection already loaded it as bare
# "conftest" under prepend import mode), which re-runs conftest.py's
# module-level setup a second time: a fresh tempfile.mkdtemp() overwrites
# os.environ["DATABASE_URL"] to a dir that was never actually used to build
# the already-cached `core.database.engine`, silently desyncing any code
# that reads DATABASE_URL from the environment directly (e.g.
# services/admin_ops_service.py's backup/restore, which shells out to
# scripts/backup_db.py the same way it would in production).
from conftest import TEST_PASSWORD, TEST_USERNAME


def test_login_with_correct_password_succeeds(client, unauthenticated_client):
    resp = unauthenticated_client.post(
        "/api/auth/login", json={"username": TEST_USERNAME, "password": TEST_PASSWORD}
    )
    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body["access_token"]
    assert body["refresh_token"]
    assert body["token_type"] == "bearer"


def test_login_with_wrong_password_rejected(unauthenticated_client):
    resp = unauthenticated_client.post(
        "/api/auth/login", json={"username": TEST_USERNAME, "password": "wrong-password"}
    )
    assert resp.status_code == 401


def test_login_with_unknown_username_rejected(unauthenticated_client):
    resp = unauthenticated_client.post(
        "/api/auth/login", json={"username": "nobody", "password": "whatever"}
    )
    assert resp.status_code == 401


def test_access_token_from_login_actually_authenticates(unauthenticated_client):
    login = unauthenticated_client.post(
        "/api/auth/login", json={"username": TEST_USERNAME, "password": TEST_PASSWORD}
    ).json()
    unauthenticated_client.headers.update({"Authorization": f"Bearer {login['access_token']}"})
    resp = unauthenticated_client.get("/api/auth/me")
    assert resp.status_code == 200
    assert resp.json()["username"] == TEST_USERNAME


def test_me_requires_auth(unauthenticated_client):
    resp = unauthenticated_client.get("/api/auth/me")
    assert resp.status_code == 401


def test_inactive_user_rejected(client, db, test_user_id):
    user = db.query(UserModel).filter(UserModel.id == test_user_id).first()
    user.is_active = False
    db.commit()

    resp = client.get("/api/auth/me")
    assert resp.status_code == 401


# -------------------------------------------------------------------------
# MFA
# -------------------------------------------------------------------------
def test_mfa_enroll_confirm_and_login_flow(unauthenticated_client, client):
    enroll = client.post("/api/auth/mfa/enroll")
    assert enroll.status_code == 200
    provisioning_uri = enroll.json()["provisioning_uri"]
    recovery_codes = enroll.json()["recovery_codes"]
    assert len(recovery_codes) == 10

    secret = dict(p.split("=") for p in provisioning_uri.split("?")[1].split("&"))["secret"]
    totp = pyotp.TOTP(secret)

    confirm = client.post("/api/auth/mfa/confirm", json={"totp_code": totp.now()})
    assert confirm.status_code == 204

    # Now login requires the second MFA step.
    login = unauthenticated_client.post(
        "/api/auth/login", json={"username": TEST_USERNAME, "password": TEST_PASSWORD}
    )
    assert login.status_code == 200
    body = login.json()
    assert body["mfa_required"] is True
    challenge_token = body["challenge_token"]

    bad_code = unauthenticated_client.post(
        "/api/auth/login/mfa", json={"challenge_token": challenge_token, "totp_code": "000000"}
    )
    assert bad_code.status_code == 401

    # The confirm above spent this 30-second step; the code for the next step is still inside the accepted window.
    good = unauthenticated_client.post(
        "/api/auth/login/mfa", json={"challenge_token": challenge_token, "totp_code": totp.at(time.time() + 30)}
    )
    assert good.status_code == 200
    assert good.json()["access_token"]


def test_mfa_recovery_code_is_single_use(unauthenticated_client, client):
    enroll = client.post("/api/auth/mfa/enroll").json()
    secret = dict(p.split("=") for p in enroll["provisioning_uri"].split("?")[1].split("&"))["secret"]
    client.post("/api/auth/mfa/confirm", json={"totp_code": pyotp.TOTP(secret).now()})
    recovery_code = enroll["recovery_codes"][0]

    login = unauthenticated_client.post(
        "/api/auth/login", json={"username": TEST_USERNAME, "password": TEST_PASSWORD}
    ).json()

    first_use = unauthenticated_client.post(
        "/api/auth/login/mfa",
        json={"challenge_token": login["challenge_token"], "totp_code": recovery_code},
    )
    assert first_use.status_code == 200

    login2 = unauthenticated_client.post(
        "/api/auth/login", json={"username": TEST_USERNAME, "password": TEST_PASSWORD}
    ).json()
    second_use = unauthenticated_client.post(
        "/api/auth/login/mfa",
        json={"challenge_token": login2["challenge_token"], "totp_code": recovery_code},
    )
    assert second_use.status_code == 401  # already redeemed


def test_mfa_disable_requires_correct_password(client):
    enroll = client.post("/api/auth/mfa/enroll").json()
    secret = dict(p.split("=") for p in enroll["provisioning_uri"].split("?")[1].split("&"))["secret"]
    client.post("/api/auth/mfa/confirm", json={"totp_code": pyotp.TOTP(secret).now()})

    wrong = client.post("/api/auth/mfa/disable", json={"password": "wrong"})
    assert wrong.status_code == 401

    right = client.post("/api/auth/mfa/disable", json={"password": TEST_PASSWORD})
    assert right.status_code == 204
    assert client.get("/api/auth/me").json()["mfa_enabled"] is False


# -------------------------------------------------------------------------
# Refresh token rotation
# -------------------------------------------------------------------------
def test_refresh_issues_new_tokens(unauthenticated_client):
    login = unauthenticated_client.post(
        "/api/auth/login", json={"username": TEST_USERNAME, "password": TEST_PASSWORD}
    ).json()

    refreshed = unauthenticated_client.post("/api/auth/refresh", json={"refresh_token": login["refresh_token"]})
    assert refreshed.status_code == 200
    body = refreshed.json()
    # Access tokens minted in the same wall-clock second can be byte-identical
    # (JWT has no per-issuance nonce, just sub/type/iat/exp) — that's harmless,
    # so only the refresh token's uniqueness (server-tracked, rotated) matters.
    assert body["refresh_token"] != login["refresh_token"]
    assert body["access_token"]


def test_refresh_token_rotation_rejects_replay(unauthenticated_client):
    """Using the same refresh token twice must fail the second time — proves
    theft of an already-used token is detectable, not silently accepted."""
    login = unauthenticated_client.post(
        "/api/auth/login", json={"username": TEST_USERNAME, "password": TEST_PASSWORD}
    ).json()

    first = unauthenticated_client.post("/api/auth/refresh", json={"refresh_token": login["refresh_token"]})
    assert first.status_code == 200

    replay = unauthenticated_client.post("/api/auth/refresh", json={"refresh_token": login["refresh_token"]})
    assert replay.status_code == 401


def test_logout_revokes_refresh_token(unauthenticated_client):
    login = unauthenticated_client.post(
        "/api/auth/login", json={"username": TEST_USERNAME, "password": TEST_PASSWORD}
    ).json()

    logout = unauthenticated_client.post("/api/auth/logout", json={"refresh_token": login["refresh_token"]})
    assert logout.status_code == 204

    refresh_after_logout = unauthenticated_client.post(
        "/api/auth/refresh", json={"refresh_token": login["refresh_token"]}
    )
    assert refresh_after_logout.status_code == 401


def test_access_token_cannot_be_used_as_refresh_token(unauthenticated_client):
    """A token minted with type='access' must be rejected by /refresh, which
    only accepts type='refresh' — otherwise an access token leak would also
    grant indefinite session renewal."""
    login = unauthenticated_client.post(
        "/api/auth/login", json={"username": TEST_USERNAME, "password": TEST_PASSWORD}
    ).json()
    resp = unauthenticated_client.post("/api/auth/refresh", json={"refresh_token": login["access_token"]})
    assert resp.status_code == 401


# -------------------------------------------------------------------------
# Password change
# -------------------------------------------------------------------------
def test_change_password_requires_current_password(client):
    wrong = client.post(
        "/api/auth/password", json={"current_password": "wrong", "new_password": "new-password-123"}
    )
    assert wrong.status_code == 401

    right = client.post(
        "/api/auth/password", json={"current_password": TEST_PASSWORD, "new_password": "new-password-123"}
    )
    assert right.status_code == 204

    # Old password no longer works; new one does.
    from fastapi.testclient import TestClient
    import main

    fresh = TestClient(main.app)
    old_login = fresh.post("/api/auth/login", json={"username": TEST_USERNAME, "password": TEST_PASSWORD})
    assert old_login.status_code == 401
    new_login = fresh.post("/api/auth/login", json={"username": TEST_USERNAME, "password": "new-password-123"})
    assert new_login.status_code == 200


# -------------------------------------------------------------------------
# Admin-only user management
# -------------------------------------------------------------------------
def test_admin_can_create_user(client):
    resp = client.post("/api/auth/admin/users", json={"username": "newperson"})
    assert resp.status_code == 201, resp.text
    body = resp.json()
    assert body["user"]["username"] == "newperson"
    assert body["user"]["must_change_password"] is True
    assert body["temp_password"]  # a real generated password is returned once


def test_admin_created_user_can_log_in_with_temp_password(client):
    created = client.post("/api/auth/admin/users", json={"username": "newperson2"}).json()

    from fastapi.testclient import TestClient
    import main

    fresh = TestClient(main.app)
    login = fresh.post(
        "/api/auth/login",
        json={"username": "newperson2", "password": created["temp_password"]},
    )
    assert login.status_code == 200
    assert login.json()["must_change_password"] is True


def test_admin_created_user_lands_in_the_default_ledger_and_shares_its_categories(client, db):
    created = client.post("/api/auth/admin/users", json={"username": "newperson3"}).json()
    from ledger_helpers import ledger_of
    from models.category import CategoryModel

    ledger_id = ledger_of(created["user"]["id"])
    assert ledger_id == ledger_of(1)  # the same (default) ledger as the admin
    # Categories belong to the ledger (seeded once, when it was created) — not copied per user.
    assert db.query(CategoryModel).filter(CategoryModel.ledger_id == ledger_id).count() > 0
    assert db.query(CategoryModel).filter(CategoryModel.user_id == created["user"]["id"]).count() == 0


def test_non_admin_cannot_create_users(client, db, test_user_id):
    user = db.query(UserModel).filter(UserModel.id == test_user_id).first()
    user.is_admin = False
    db.commit()

    resp = client.post("/api/auth/admin/users", json={"username": "sneaky"})
    assert resp.status_code == 403


def test_non_admin_cannot_list_users(client, db, test_user_id):
    user = db.query(UserModel).filter(UserModel.id == test_user_id).first()
    user.is_admin = False
    db.commit()

    resp = client.get("/api/auth/admin/users")
    assert resp.status_code == 403


def test_admin_cannot_remove_own_admin_or_deactivate_self(client, test_user_id):
    # The admin role can no longer be toggled on a user at all (one admin per instance) — it is
    # handed over with POST /admin/transfer, and a PATCH carrying is_admin changes nothing.
    demote = client.patch(f"/api/auth/admin/users/{test_user_id}", json={"is_admin": False})
    assert demote.status_code == 200
    assert client.get("/api/auth/me").json()["is_admin"] is True

    deactivate = client.patch(f"/api/auth/admin/users/{test_user_id}", json={"is_active": False})
    assert deactivate.status_code == 400


def test_admin_reset_password_revokes_existing_sessions(client, db):
    created = client.post("/api/auth/admin/users", json={"username": "resettarget"}).json()
    target_id = created["user"]["id"]

    from fastapi.testclient import TestClient
    import main
    target_client = TestClient(main.app)
    target_login = target_client.post(
        "/api/auth/login", json={"username": "resettarget", "password": created["temp_password"]}
    ).json()

    reset = client.patch(f"/api/auth/admin/users/{target_id}", json={"reset_password": True})
    assert reset.status_code == 200
    assert reset.json()["temp_password"]

    # The old session's refresh token must now be revoked.
    refresh_attempt = target_client.post(
        "/api/auth/refresh", json={"refresh_token": target_login["refresh_token"]}
    )
    assert refresh_attempt.status_code == 401


# Kept last in this file, like test_invites.py's analogous test — it shares
# one in-process rate-limit budget (core/rate_limit.py's _login_limiter) with
# every other /login and /login/mfa call above, keyed by source IP (a fixed
# "testclient" for every TestClient in this process). Running it first would
# burn through that budget and spuriously 429 the legitimate login tests
# above within the same 60s window.
def test_login_routes_are_rate_limited(unauthenticated_client):
    responses = [
        unauthenticated_client.post(
            "/api/auth/login", json={"username": TEST_USERNAME, "password": "wrong-password"}
        )
        for _ in range(25)
    ]
    statuses = [r.status_code for r in responses]
    assert 429 in statuses
