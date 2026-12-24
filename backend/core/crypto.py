"""Generic encrypt/decrypt for secrets at rest.

Backs Plaid access tokens, per-user Plaid client_id/secret, and TOTP MFA
secrets — anything durable enough that leaking the SQLite file (backup,
stolen disk) shouldn't hand over a live credential. Symmetric Fernet key
from APP_ENCRYPTION_KEY (core/config.py).
"""
from cryptography.fernet import Fernet, InvalidToken

from core import config


class EncryptionKeyMissing(RuntimeError):
    pass


def _fernet() -> Fernet:
    key = config.APP_ENCRYPTION_KEY or config.PLAID_TOKEN_ENCRYPTION_KEY
    if not key:
        raise EncryptionKeyMissing(
            "APP_ENCRYPTION_KEY is not set — required whenever Plaid sync or "
            "user accounts are in use. Generate one with: "
            "python -c \"from cryptography.fernet import Fernet; print(Fernet.generate_key().decode())\""
        )
    return Fernet(key.encode())


def encrypt(raw: str) -> str:
    return _fernet().encrypt(raw.encode()).decode()


def decrypt(ciphertext: str) -> str:
    try:
        return _fernet().decrypt(ciphertext.encode()).decode()
    except InvalidToken as e:
        raise ValueError("Value could not be decrypted — wrong or rotated encryption key.") from e
