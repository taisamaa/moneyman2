"""Plaid access-token encryption at rest (core/plaid_crypto.py)."""
import pytest
from cryptography.fernet import Fernet

from core import config, plaid_crypto


def test_encrypt_decrypt_round_trip(monkeypatch):
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())
    ciphertext = plaid_crypto.encrypt_token("access-sandbox-abc123")
    assert ciphertext != "access-sandbox-abc123"
    assert plaid_crypto.decrypt_token(ciphertext) == "access-sandbox-abc123"


def test_missing_key_raises(monkeypatch):
    # conftest.py sets APP_ENCRYPTION_KEY globally (required for auth to work
    # in every other test), so both keys must be cleared here to exercise the
    # "no encryption key configured at all" path.
    monkeypatch.setattr(config, "APP_ENCRYPTION_KEY", "")
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", "")
    with pytest.raises(plaid_crypto.PlaidEncryptionKeyMissing):
        plaid_crypto.encrypt_token("access-sandbox-abc123")


def test_wrong_key_fails_to_decrypt(monkeypatch):
    monkeypatch.setattr(config, "APP_ENCRYPTION_KEY", Fernet.generate_key().decode())
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", "")
    ciphertext = plaid_crypto.encrypt_token("access-sandbox-abc123")

    monkeypatch.setattr(config, "APP_ENCRYPTION_KEY", Fernet.generate_key().decode())
    with pytest.raises(ValueError):
        plaid_crypto.decrypt_token(ciphertext)
