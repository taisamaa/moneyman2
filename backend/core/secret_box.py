"""A secret locked with a passphrase (v0.15.0, released in v0.16.0), for the instance Plaid key kept in docker compose.

`APP_ENCRYPTION_KEY` lives in the same environment as whatever it encrypts, so it cannot keep a secret from someone who can read the
compose file or the Portainer stack. A passphrase can: it is typed into the app after each start and is never written down by the server.

Format: ``mm1.<salt>.<token>`` (dots, never `$`: Docker Compose expands `$name` inside a .env value) — scrypt turns the passphrase and a random salt into a Fernet key; the token is the Fernet-encrypted
secret. Wrong passphrase and tampering look the same (`ValueError`). Standard library plus `cryptography`, nothing from the app, so
`scripts/encrypt_plaid_secret.py` can use it alone.
"""
import base64
import hashlib
import os

from cryptography.fernet import Fernet, InvalidToken

PREFIX = "mm1"
_N, _R, _P = 2 ** 15, 8, 1  # ~32 MB and a tenth of a second: nothing for the owner, costly for someone guessing


def _key(passphrase: str, salt: bytes) -> bytes:
    raw = hashlib.scrypt(passphrase.encode(), salt=salt, n=_N, r=_R, p=_P, maxmem=96 * 1024 * 1024, dklen=32)
    return base64.urlsafe_b64encode(raw)


def seal(secret: str, passphrase: str) -> str:
    if not secret or not passphrase:
        raise ValueError("Both the secret and the passphrase are needed.")
    salt = os.urandom(16)
    token = Fernet(_key(passphrase, salt)).encrypt(secret.encode()).decode()
    return f"{PREFIX}.{base64.urlsafe_b64encode(salt).decode()}.{token}"


def unseal(sealed: str, passphrase: str) -> str:
    try:
        prefix, salt_b64, token = (sealed or "").strip().split(".", 2)
        if prefix != PREFIX:
            raise ValueError("unknown format")
        salt = base64.urlsafe_b64decode(salt_b64.encode())
        return Fernet(_key(passphrase, salt)).decrypt(token.encode()).decode()
    except (ValueError, InvalidToken, TypeError) as e:
        raise ValueError("That passphrase did not unlock the saved key.") from e
