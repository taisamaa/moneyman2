"""Plaid keys belong to LEDGERS (v0.10.2): admin-managed credential sets, which keys a ledger's
NEW links use, which keys an EXISTING bank keeps using, the env-key fallback for the default
ledger, and the safeguards around changing/deleting a set. See core/plaid_client.py,
services/plaid_credential_service.py, features/ledgers.md."""
import pytest
from cryptography.fernet import Fernet
from fastapi import HTTPException
from fastapi.testclient import TestClient

import main
from core import config, crypto, plaid_client, security
from core.database import SessionLocal
from models.ledger import LedgerModel
from models.plaid_credential import PlaidCredentialModel
from models.plaid_item import PlaidItemModel
from models.user import UserModel
from services import ledger_service


@pytest.fixture(autouse=True)
def _encryption_key(monkeypatch):
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())
    monkeypatch.setattr(config, "PLAID_CLIENT_ID", "")
    monkeypatch.setattr(config, "PLAID_SECRET", "")


def _set(client, name="Keys A", client_id="cid-a", secret="sec-a", env="sandbox"):
    resp = client.post("/api/admin/plaid-credentials", json={
        "name": name, "client_id": client_id, "secret": secret, "env": env})
    assert resp.status_code == 201, resp.text
    return resp.json()


def _default_ledger_id(client):
    return client.get("/api/ledgers").json()["active_ledger_id"]


def _assign(client, ledger_id, credential_id):
    resp = client.put(f"/api/admin/ledgers/{ledger_id}/plaid-credential", json={"credential_id": credential_id})
    assert resp.status_code == 200, resp.text


def _regular_user_client(username="regular"):
    s = SessionLocal()
    try:
        u = UserModel(username=username, email=f"{username}@x.com", hashed_password=security.hash_password("pw-pw-pw-1"),
                      is_admin=False, is_active=True)
        s.add(u)
        s.flush()
        ledger_service.join_new_user(s, u)
        s.commit()
        uid = u.id
    finally:
        s.close()
    c = TestClient(main.app)
    c.headers.update({"Authorization": f"Bearer {security.create_access_token(uid)}"})
    return c


def _keys(api):
    cfg = api.api_client.configuration
    return cfg.api_key["clientId"], cfg.api_key["secret"]


# ── the status endpoint every member sees ────────────────────────────────────

def test_unconfigured_by_default(client):
    resp = client.get("/api/settings/plaid-credentials")
    assert resp.status_code == 200
    assert resp.json() == {"configured": False, "env": "sandbox", "instance_fallback_available": False, "instance_locked": False}


def test_status_reports_configured_once_the_ledger_has_a_set_and_never_leaks_secrets(client):
    cred = _set(client, env="production")
    _assign(client, _default_ledger_id(client), cred["id"])
    resp = client.get("/api/settings/plaid-credentials")
    assert resp.json()["configured"] is True and resp.json()["env"] == "production"
    assert "cid-a" not in resp.text and "sec-a" not in resp.text


def test_users_can_no_longer_set_their_own_keys(client):
    assert client.put("/api/settings/plaid-credentials", json={"client_id": "x", "secret": "y"}).status_code == 405
    assert client.delete("/api/settings/plaid-credentials").status_code == 405


# ── credential sets (admin only) ─────────────────────────────────────────────

def test_create_list_update_and_secrets_are_never_returned(client):
    cred = _set(client)
    assert "secret" not in cred and "client_id" not in cred
    listed = client.get("/api/admin/plaid-credentials").json()
    assert [c["name"] for c in listed] == ["Keys A"] and listed[0]["ledgers"] == [] and listed[0]["linked_banks"] == 0
    upd = client.patch(f"/api/admin/plaid-credentials/{cred['id']}", json={"name": "Renamed", "env": "production"})
    assert upd.status_code == 200 and upd.json()["name"] == "Renamed" and upd.json()["env"] == "production"


def test_credentials_are_encrypted_at_rest(client, db):
    _set(client, client_id="raw-client-id", secret="raw-secret")
    row = db.query(PlaidCredentialModel).one()
    assert row.client_id_encrypted != "raw-client-id" and row.secret_encrypted != "raw-secret"
    assert crypto.decrypt(row.client_id_encrypted) == "raw-client-id"


def test_validation(client):
    assert client.post("/api/admin/plaid-credentials", json={"name": "x", "client_id": "a", "secret": "b", "env": "mars"}).status_code == 400
    assert client.post("/api/admin/plaid-credentials", json={"name": " ", "client_id": "a", "secret": "b"}).status_code == 400
    _set(client)
    assert client.post("/api/admin/plaid-credentials", json={"name": "Keys A", "client_id": "a", "secret": "b"}).status_code == 400


def test_only_the_admin_can_manage_credentials_and_ledger_assignment(client):
    cred = _set(client)
    regular = _regular_user_client()
    assert regular.get("/api/admin/plaid-credentials").status_code == 403
    assert regular.post("/api/admin/plaid-credentials", json={"name": "n", "client_id": "a", "secret": "b"}).status_code == 403
    assert regular.put(f"/api/admin/ledgers/{_default_ledger_id(client)}/plaid-credential",
                       json={"credential_id": cred["id"]}).status_code == 403


# ── which keys get used ──────────────────────────────────────────────────────

def test_new_links_use_the_ledgers_set(client, db):
    cred = _set(client, client_id="ledger-cid", secret="ledger-sec")
    ledger_id = _default_ledger_id(client)
    _assign(client, ledger_id, cred["id"])
    assert _keys(plaid_client.get_plaid_client_for_ledger(db, ledger_id)) == ("ledger-cid", "ledger-sec")


def test_the_default_ledger_falls_back_to_the_env_keys(client, db, monkeypatch):
    monkeypatch.setattr(config, "PLAID_CLIENT_ID", "env-cid")
    monkeypatch.setattr(config, "PLAID_SECRET", "env-sec")
    ledger_id = _default_ledger_id(client)
    assert plaid_client.ledger_has_plaid_configured(db, ledger_id) is True
    assert _keys(plaid_client.get_plaid_client_for_ledger(db, ledger_id)) == ("env-cid", "env-sec")


def test_a_ledgers_own_set_wins_over_the_env_keys(client, db, monkeypatch):
    monkeypatch.setattr(config, "PLAID_CLIENT_ID", "env-cid")
    monkeypatch.setattr(config, "PLAID_SECRET", "env-sec")
    cred = _set(client, client_id="ledger-cid", secret="ledger-sec")
    ledger_id = _default_ledger_id(client)
    _assign(client, ledger_id, cred["id"])
    assert _keys(plaid_client.get_plaid_client_for_ledger(db, ledger_id)) == ("ledger-cid", "ledger-sec")


def test_another_ledger_never_uses_the_env_keys(client, db, monkeypatch):
    monkeypatch.setattr(config, "PLAID_CLIENT_ID", "env-cid")
    monkeypatch.setattr(config, "PLAID_SECRET", "env-sec")
    other = client.post("/api/admin/ledgers", json={"name": "Parents"}).json()["id"]
    assert plaid_client.ledger_has_plaid_configured(db, other) is False
    with pytest.raises(HTTPException) as exc:
        plaid_client.get_plaid_client_for_ledger(db, other)
    assert exc.value.status_code == 400 and "isn't set up for this ledger" in exc.value.detail


def test_two_ledgers_can_share_one_set_or_use_separate_ones(client, db):
    shared = _set(client, "Shared", "shared-cid", "shared-sec")
    separate = _set(client, "Separate", "sep-cid", "sep-sec")
    a = _default_ledger_id(client)
    b = client.post("/api/admin/ledgers", json={"name": "B"}).json()["id"]
    c = client.post("/api/admin/ledgers", json={"name": "C"}).json()["id"]
    _assign(client, a, shared["id"])
    _assign(client, b, shared["id"])
    _assign(client, c, separate["id"])
    assert _keys(plaid_client.get_plaid_client_for_ledger(db, a)) == _keys(plaid_client.get_plaid_client_for_ledger(db, b))
    assert _keys(plaid_client.get_plaid_client_for_ledger(db, c)) == ("sep-cid", "sep-sec")
    listed = {x["name"]: x for x in client.get("/api/admin/plaid-credentials").json()}
    assert {l["id"] for l in listed["Shared"]["ledgers"]} == {a, b}


def test_an_existing_bank_keeps_the_keys_that_linked_it_when_the_ledger_is_repointed(client, db):
    first = _set(client, "First", "first-cid", "first-sec")
    second = _set(client, "Second", "second-cid", "second-sec")
    ledger_id = _default_ledger_id(client)
    _assign(client, ledger_id, first["id"])
    item = PlaidItemModel(user_id=1, ledger_id=ledger_id, credential_id=first["id"], item_id="i1", status="active")
    db.add(item)
    db.commit()
    _assign(client, ledger_id, second["id"])  # the ledger now uses different keys...
    assert _keys(plaid_client.get_plaid_client_for_ledger(db, ledger_id)) == ("second-cid", "second-sec")  # ...for NEW links
    assert _keys(plaid_client.get_plaid_client_for_item(db, item)) == ("first-cid", "first-sec")  # the old bank still works


def test_an_item_on_the_env_keys_stays_on_them(client, db, monkeypatch):
    monkeypatch.setattr(config, "PLAID_CLIENT_ID", "env-cid")
    monkeypatch.setattr(config, "PLAID_SECRET", "env-sec")
    ledger_id = _default_ledger_id(client)
    item = PlaidItemModel(user_id=1, ledger_id=ledger_id, credential_id=None, item_id="i2", status="active")
    db.add(item)
    db.commit()
    assert _keys(plaid_client.get_plaid_client_for_item(db, item)) == ("env-cid", "env-sec")


def test_new_item_records_the_credential_set_it_was_created_with(client, db, fake_plaid_client):
    cred = _set(client)
    _assign(client, _default_ledger_id(client), cred["id"])
    fake_plaid_client.item_public_token_exchange = lambda req: {"access_token": "tok", "item_id": "new-item"}
    resp = client.post("/api/plaid/exchange_public_token", json={"public_token": "pt"})
    assert resp.status_code == 200, resp.text
    item = db.query(PlaidItemModel).filter_by(item_id="new-item").one()
    assert item.credential_id == cred["id"] and item.ledger_id == _default_ledger_id(client)


# ── deleting / unassigning ───────────────────────────────────────────────────

def test_cannot_delete_a_set_a_ledger_still_uses(client):
    cred = _set(client)
    _assign(client, _default_ledger_id(client), cred["id"])
    assert client.delete(f"/api/admin/plaid-credentials/{cred['id']}").status_code == 409


def test_cannot_delete_a_set_a_linked_bank_still_depends_on(client, db):
    cred = _set(client)
    db.add(PlaidItemModel(user_id=1, ledger_id=_default_ledger_id(client), credential_id=cred["id"], item_id="i3", status="active"))
    db.commit()
    assert client.delete(f"/api/admin/plaid-credentials/{cred['id']}").status_code == 409


def test_can_delete_an_unused_set(client, db):
    cred = _set(client)
    assert client.delete(f"/api/admin/plaid-credentials/{cred['id']}").status_code == 204
    assert db.query(PlaidCredentialModel).count() == 0


def test_assigning_a_missing_set_is_404_and_null_clears_it(client, db):
    ledger_id = _default_ledger_id(client)
    assert client.put(f"/api/admin/ledgers/{ledger_id}/plaid-credential", json={"credential_id": 999}).status_code == 404
    cred = _set(client)
    _assign(client, ledger_id, cred["id"])
    _assign(client, ledger_id, None)
    assert db.query(LedgerModel).filter_by(id=ledger_id).one().plaid_credential_id is None
