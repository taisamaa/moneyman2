"""The server offers the app version staged into its image, to signed-in users only (v0.13.1)."""
import hashlib
import json


def _stage(tmp_path, monkeypatch, version="9.9.9", payload=b"APKBYTES", **over):
    (tmp_path / "MoneyMan.apk").write_bytes(payload)
    meta = {"version": version, "notes": "What's new", "sha256": hashlib.sha256(payload).hexdigest(), "size": len(payload)}
    meta.update(over)
    (tmp_path / "update.json").write_text(json.dumps(meta))
    monkeypatch.setenv("APP_UPDATE_DIR", str(tmp_path))


def test_nothing_staged_means_no_update(client, tmp_path, monkeypatch):
    monkeypatch.setenv("APP_UPDATE_DIR", str(tmp_path))
    assert client.get("/api/app-update").json() == {"available": False}
    assert client.get("/api/app-update/apk").status_code == 404


def test_a_staged_update_is_offered_with_its_hash_and_downloadable(client, tmp_path, monkeypatch):
    _stage(tmp_path, monkeypatch)
    d = client.get("/api/app-update").json()
    assert d == {"available": True, "version": "9.9.9", "notes": "What's new", "sha256": hashlib.sha256(b"APKBYTES").hexdigest(), "size": 8}
    r = client.get("/api/app-update/apk")
    assert r.status_code == 200 and r.content == b"APKBYTES"
    assert r.headers["content-type"] == "application/vnd.android.package-archive"


def test_a_damaged_stage_is_treated_as_nothing(client, tmp_path, monkeypatch):
    _stage(tmp_path, monkeypatch, size=999)            # size does not match the file
    assert client.get("/api/app-update").json() == {"available": False}
    (tmp_path / "update.json").write_text("not json")
    assert client.get("/api/app-update").json() == {"available": False}


def test_only_signed_in_users_can_see_or_download_it(unauthenticated_client, tmp_path, monkeypatch):
    _stage(tmp_path, monkeypatch)
    assert unauthenticated_client.get("/api/app-update").status_code in (401, 403)
    assert unauthenticated_client.get("/api/app-update/apk").status_code in (401, 403)
