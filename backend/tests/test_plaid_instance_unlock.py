"""The Plaid secret in docker compose can be locked with a passphrase (v0.15.0, released in v0.16.0): core/secret_box.py,
scripts/encrypt_plaid_secret.py, the unlock route, and what a locked server does to a bank link."""
import importlib.util
import pathlib

import pytest
from cryptography.fernet import Fernet
from fastapi import HTTPException

from core import config, plaid_client, secret_box
from core.database import SessionLocal
from models.ledger import LedgerModel

PASS = "correct horse battery"


@pytest.fixture(autouse=True)
def _env(monkeypatch):
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())
    monkeypatch.setattr(config, "PLAID_CLIENT_ID", "")
    monkeypatch.setattr(config, "PLAID_SECRET", "")
    monkeypatch.setattr(config, "PLAID_SECRET_ENC", "")
    monkeypatch.setattr(plaid_client, "_unlocked_secret", None)
    monkeypatch.setattr(plaid_client, "_failures", 0)
    monkeypatch.setattr(plaid_client, "_blocked_until", 0.0)


def _locked(monkeypatch, secret="sec-live-123"):
    monkeypatch.setattr(config, "PLAID_CLIENT_ID", "cid-env")
    monkeypatch.setattr(config, "PLAID_SECRET_ENC", secret_box.seal(secret, PASS))


def _default_ledger_id():
    db = SessionLocal()
    try:
        return db.query(LedgerModel).filter(LedgerModel.is_default.is_(True)).first().id
    finally:
        db.close()


# ── the lock itself ──────────────────────────────────────────────────────────

def test_seal_round_trips_and_hides_the_secret():
    sealed = secret_box.seal("sec-live-123", PASS)
    assert sealed.startswith("mm1.") and "sec-live-123" not in sealed
    assert secret_box.unseal(sealed, PASS) == "sec-live-123"


def test_a_sealed_value_survives_a_dotenv_file():
    """Compose expands `$name` in a .env value, so the sealed text must not contain a dollar sign (or a quote or space)."""
    sealed = secret_box.seal("sec-live-123", PASS)
    assert not any(c in sealed for c in "$\"' #\\`")


def test_two_seals_of_the_same_secret_differ():
    assert secret_box.seal("s", PASS) != secret_box.seal("s", PASS)


@pytest.mark.parametrize("sealed,phrase", [
    (None, PASS), ("", PASS), ("not-a-token", PASS), ("mm2.AAAA.AAAA", PASS), ("mm1..", PASS), ("mm1.!!!.???", PASS), ("mm1$AAAA$AAAA", PASS),
])
def test_garbage_is_refused_not_crashed(sealed, phrase):
    with pytest.raises(ValueError):
        secret_box.unseal(sealed, phrase)


def test_wrong_passphrase_and_tampering_are_refused():
    sealed = secret_box.seal("sec", PASS)
    with pytest.raises(ValueError):
        secret_box.unseal(sealed, "something else")
    with pytest.raises(ValueError):
        secret_box.unseal(sealed[:-3] + "AAA", PASS)


def test_the_script_prints_a_line_that_unseals(monkeypatch, capsys):
    path = pathlib.Path(__file__).resolve().parent.parent / "scripts" / "encrypt_plaid_secret.py"
    spec = importlib.util.spec_from_file_location("encrypt_plaid_secret", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    answers = iter(["sec-live-123", PASS, PASS])
    monkeypatch.setattr(mod.getpass, "getpass", lambda prompt="": next(answers))
    assert mod.main() == 0
    line = next(l for l in capsys.readouterr().out.splitlines() if l.startswith("PLAID_SECRET_ENC="))
    assert secret_box.unseal(line.split("=", 1)[1], PASS) == "sec-live-123"


@pytest.mark.parametrize("answers", [["", PASS, PASS], ["sec", "short", "short"], ["sec", PASS, "different-one"]])
def test_the_script_refuses_blank_short_or_mismatched(monkeypatch, answers):
    path = pathlib.Path(__file__).resolve().parent.parent / "scripts" / "encrypt_plaid_secret.py"
    spec = importlib.util.spec_from_file_location("encrypt_plaid_secret2", path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    it = iter(answers)
    monkeypatch.setattr(mod.getpass, "getpass", lambda prompt="": next(it))
    assert mod.main() == 1


# ── the server's state ───────────────────────────────────────────────────────

def test_no_keys_means_none():
    assert plaid_client.instance_state() == "none"


def test_a_plain_secret_still_works_and_wins_over_a_locked_one(monkeypatch):
    monkeypatch.setattr(config, "PLAID_CLIENT_ID", "cid")
    monkeypatch.setattr(config, "PLAID_SECRET", "plain")
    monkeypatch.setattr(config, "PLAID_SECRET_ENC", secret_box.seal("other", PASS))
    assert plaid_client.instance_state() == "ready"
    assert plaid_client._env_credentials()[:2] == ("cid", "plain")


def test_locked_until_unlocked_and_then_the_default_ledger_uses_it(monkeypatch):
    _locked(monkeypatch)
    db = SessionLocal()
    try:
        lid = _default_ledger_id()
        assert plaid_client.instance_state() == "locked"
        assert plaid_client.ledger_has_plaid_configured(db, lid) is False
        with pytest.raises(HTTPException) as e:
            plaid_client.get_plaid_client_for_ledger(db, lid)
        assert e.value.status_code == 400 and "locked" in e.value.detail
        plaid_client.unlock_instance(PASS)
        assert plaid_client.instance_state() == "ready"
        assert plaid_client.ledger_has_plaid_configured(db, lid) is True
        cfg = plaid_client.get_plaid_client_for_ledger(db, lid).api_client.configuration
        assert (cfg.api_key["clientId"], cfg.api_key["secret"]) == ("cid-env", "sec-live-123")
    finally:
        db.close()


def test_a_locked_server_is_reported_as_not_set_up_by_the_sync_classifier(monkeypatch):
    from core import plaid_errors
    _locked(monkeypatch)
    with pytest.raises(HTTPException) as e:
        plaid_client._env_credentials()
    assert plaid_errors.classify(e.value).code == "NOT_CONFIGURED"


def test_five_wrong_passphrases_pause_unlocking_even_for_the_right_one(monkeypatch):
    _locked(monkeypatch)
    for _ in range(5):
        with pytest.raises(ValueError):
            plaid_client.unlock_instance("nope-nope-nope")
    with pytest.raises(RuntimeError):
        plaid_client.unlock_instance(PASS)
    assert plaid_client.instance_state() == "locked"


# ── the routes ───────────────────────────────────────────────────────────────

def test_status_and_unlock_over_http(client, monkeypatch):
    assert client.get("/api/admin/plaid-instance").json() == {"state": "none", "env": "sandbox", "passphrase_locked": False}
    _locked(monkeypatch)
    assert client.get("/api/admin/plaid-instance").json()["state"] == "locked"
    mine = client.get("/api/settings/plaid-credentials").json()
    assert mine["instance_locked"] is True and mine["configured"] is False
    bad = client.post("/api/admin/plaid-instance/unlock", json={"passphrase": "wrong-wrong"})
    assert bad.status_code == 400 and "passphrase" in bad.json()["detail"]
    ok = client.post("/api/admin/plaid-instance/unlock", json={"passphrase": PASS})
    assert ok.status_code == 200 and ok.json()["state"] == "ready"
    assert "sec-live-123" not in ok.text
    mine = client.get("/api/settings/plaid-credentials").json()
    assert mine["configured"] is True and mine["instance_locked"] is False


def test_unlock_with_nothing_locked_is_a_404(client):
    assert client.post("/api/admin/plaid-instance/unlock", json={"passphrase": PASS}).status_code == 404


def test_the_throttle_answers_429(client, monkeypatch):
    _locked(monkeypatch)
    for _ in range(5):
        assert client.post("/api/admin/plaid-instance/unlock", json={"passphrase": "wrong-wrong"}).status_code == 400
    assert client.post("/api/admin/plaid-instance/unlock", json={"passphrase": PASS}).status_code == 429


def test_only_the_admin_may_look_or_unlock(client, monkeypatch):
    from tests.test_plaid_credentials_settings import _regular_user_client
    _locked(monkeypatch)
    member = _regular_user_client("not_admin")
    assert member.get("/api/admin/plaid-instance").status_code == 403
    assert member.post("/api/admin/plaid-instance/unlock", json={"passphrase": PASS}).status_code == 403
    assert plaid_client.instance_state() == "locked"
