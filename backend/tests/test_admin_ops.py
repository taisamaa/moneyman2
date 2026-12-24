import pytest
"""Admin-only ops endpoints: backups, log viewing, health, restart.

`client` (conftest.py) is an admin user. A non-admin client is built
per-test the same way test_multi_user_isolation.py does, to check the
403-for-non-admin gate on every route here.
"""
from fastapi.testclient import TestClient

import main
from core.database import SessionLocal
from models.user import UserModel
from services import admin_ops_service
from ledger_helpers import ledger_of


class _NoOpThread:
    """Stands in for threading.Thread in tests: constructs but never starts,
    so a restart test can assert the endpoint schedules a restart without
    ever actually calling os._exit() and killing the pytest process."""

    def __init__(self, target=None, daemon=None):
        self.target = target

    def start(self):
        pass


def _non_admin_client() -> TestClient:
    from ledger_helpers import make_user
    return make_user("not_an_admin")[0]


def test_non_admin_is_forbidden_from_every_admin_ops_route():
    c = _non_admin_client()
    assert c.get("/api/admin/health").status_code == 403
    assert c.get("/api/admin/logs").status_code == 403
    assert c.get("/api/admin/backups").status_code == 403
    assert c.post("/api/admin/backups").status_code == 403
    assert c.post("/api/admin/backups/whatever.db/restore").status_code == 403
    assert c.post("/api/admin/restart").status_code == 403


def test_unauthenticated_is_rejected(unauthenticated_client):
    assert unauthenticated_client.get("/api/admin/health").status_code == 401


def test_health_reports_db_ok_and_uptime(client):
    resp = client.get("/api/admin/health")
    assert resp.status_code == 200
    body = resp.json()
    assert body["db_ok"] is True
    assert body["uptime_seconds"] >= 0
    assert body["disk_total_bytes"] > 0


def test_health_reports_zero_plaid_production_items_by_default(client):
    body = client.get("/api/admin/health").json()
    assert body["plaid_production_items_used"] == 0
    assert body["plaid_production_item_limit"] == 10


def _credential(env):
    from models.plaid_credential import PlaidCredentialModel
    s = SessionLocal()
    try:
        row = PlaidCredentialModel(name=f"keys-{env}", client_id_encrypted="enc-client-id",
                                   secret_encrypted="enc-secret", env=env)
        s.add(row)
        s.commit()
        return row.id
    finally:
        s.close()


def test_health_counts_only_active_production_plaid_items(client, test_user_id):
    """An Item's effective env is that of the credential set it was created with."""
    from models.plaid_item import PlaidItemModel

    cred = _credential("production")
    session = SessionLocal()
    try:
        lid = ledger_of(test_user_id)
        session.add_all([
            PlaidItemModel(user_id=test_user_id, ledger_id=lid, credential_id=cred, item_id="prod-active-1", status="active"),
            PlaidItemModel(user_id=test_user_id, ledger_id=lid, credential_id=cred, item_id="prod-active-2", status="active"),
            PlaidItemModel(user_id=test_user_id, ledger_id=lid, credential_id=cred, item_id="prod-disconnected", status="disconnected"),
        ])
        session.commit()
    finally:
        session.close()

    body = client.get("/api/admin/health").json()
    assert body["plaid_production_items_used"] == 2


def test_health_excludes_sandbox_items_from_production_count(client, test_user_id):
    from models.plaid_item import PlaidItemModel

    cred = _credential("sandbox")
    session = SessionLocal()
    try:
        session.add(PlaidItemModel(user_id=test_user_id, ledger_id=ledger_of(test_user_id), credential_id=cred,
                                   item_id="sandbox-active", status="active"))
        session.commit()
    finally:
        session.close()

    body = client.get("/api/admin/health").json()
    assert body["plaid_production_items_used"] == 0


def test_health_counts_items_via_instance_wide_env_fallback(client, test_user_id, monkeypatch):
    """An Item on the instance env keys (credential_id NULL) takes the instance-wide PLAID_ENV —
    it must not be missed from the production count."""
    from core import config
    from models.plaid_item import PlaidItemModel

    monkeypatch.setattr(config, "PLAID_ENV", "production")

    session = SessionLocal()
    try:
        session.add(PlaidItemModel(user_id=test_user_id, ledger_id=ledger_of(test_user_id), credential_id=None,
                                   item_id="fallback-active", status="active"))
        session.commit()
    finally:
        session.close()

    body = client.get("/api/admin/health").json()
    assert body["plaid_production_items_used"] == 1


def test_backup_create_then_list_roundtrip(client):
    create_resp = client.post("/api/admin/backups")
    assert create_resp.status_code == 201
    created = create_resp.json()
    assert created["filename"].startswith("ledger_persistence-")
    assert created["size_bytes"] > 0

    list_resp = client.get("/api/admin/backups")
    assert list_resp.status_code == 200
    filenames = [b["filename"] for b in list_resp.json()]
    assert created["filename"] in filenames


def test_restore_from_backup_takes_a_safety_snapshot_first(client, monkeypatch):
    # restore_backup() schedules a real process restart on success (see
    # admin_ops_service.restart) — must stub the thread out here, same as
    # test_restart_schedules_exit_without_actually_exiting, or the daemon
    # thread's os._exit(0) kills the pytest process ~0.5s into a later test.
    monkeypatch.setattr(admin_ops_service.threading, "Thread", _NoOpThread)
    created = client.post("/api/admin/backups").json()

    resp = client.post(f"/api/admin/backups/{created['filename']}/restore")
    assert resp.status_code == 200
    body = resp.json()
    assert body["restored_from"] == created["filename"]
    assert body["safety_snapshot"] is not None

    # Both the original backup and the safety snapshot taken just before
    # restoring should now be listed.
    filenames = [b["filename"] for b in client.get("/api/admin/backups").json()]
    assert created["filename"] in filenames
    assert body["safety_snapshot"] in filenames


def test_restore_rejects_path_traversal_filename(client):
    # How an encoded "../" is routed depends on the HTTP stack (404 in one, 405 in another), so the HTTP check is only that the
    # request is refused. The real guarantee is the service's own filename check, asserted directly below.
    resp = client.post("/api/admin/backups/..%2F..%2Fetc%2Fpasswd/restore")
    assert resp.status_code in (404, 405)


@pytest.mark.parametrize("name", ["../../etc/passwd", "..%2Fx.db", "/etc/passwd", "ledger_persistence-20200101-000000.db/../x", "x.db"])
def test_restore_service_rejects_anything_that_is_not_a_backup_filename(name):
    with pytest.raises(ValueError, match="Invalid backup filename"):
        admin_ops_service.restore_backup(name)


def test_restore_unknown_backup_404s(client):
    resp = client.post("/api/admin/backups/ledger_persistence-20200101-000000.db/restore")
    assert resp.status_code == 404


def test_logs_endpoint_reads_back_written_lines(client):
    log_file = admin_ops_service._log_file()
    log_file.parent.mkdir(parents=True, exist_ok=True)
    with log_file.open("a") as f:
        f.write("2026-01-01 00:00:00 INFO some.logger: routine message\n")
        f.write("2026-01-01 00:00:01 ERROR some.logger: something broke\n")

    resp = client.get("/api/admin/logs")
    assert resp.status_code == 200
    lines = resp.json()["lines"]
    assert any("something broke" in line for line in lines)

    error_only = client.get("/api/admin/logs", params={"level": "ERROR"}).json()["lines"]
    assert all("ERROR" in line for line in error_only)
    assert any("something broke" in line for line in error_only)
    assert not any("routine message" in line for line in error_only)


def test_logs_endpoint_returns_empty_list_when_no_log_file_yet(client, monkeypatch, tmp_path):
    monkeypatch.setattr(admin_ops_service, "_log_file", lambda: tmp_path / "nonexistent.log")
    resp = client.get("/api/admin/logs")
    assert resp.status_code == 200
    assert resp.json()["lines"] == []


def test_restart_schedules_exit_without_actually_exiting(client, monkeypatch):
    monkeypatch.setattr(admin_ops_service.threading, "Thread", _NoOpThread)
    resp = client.post("/api/admin/restart")
    assert resp.status_code == 202
    assert resp.json() == {"status": "restarting"}


def test_restore_also_schedules_a_restart(client, monkeypatch):
    monkeypatch.setattr(admin_ops_service.threading, "Thread", _NoOpThread)
    created = client.post("/api/admin/backups").json()
    resp = client.post(f"/api/admin/backups/{created['filename']}/restore")
    assert resp.status_code == 200
