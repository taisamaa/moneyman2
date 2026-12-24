"""Password hashing, JWT issuance/verification, and TOTP helpers.

Centralizes every primitive backend/services/auth_service.py needs so that
routers and services never touch a raw crypto/JWT library directly.
"""
import hashlib
import secrets
from datetime import datetime, timedelta, timezone
from typing import Any, Optional

import jwt
import pyotp
from passlib.context import CryptContext

from core import config

_pwd_context = CryptContext(schemes=["argon2"], deprecated="auto")

# JWT "type" claims — kept distinct so a token minted for one purpose can
# never be replayed as another (e.g. an mfa_challenge token used as an
# access token, or a refresh token used to call a data endpoint directly).
TOKEN_TYPE_ACCESS = "access"
TOKEN_TYPE_REFRESH = "refresh"
TOKEN_TYPE_MFA_CHALLENGE = "mfa_challenge"


class TokenError(ValueError):
    pass


# -------------------------------------------------------------------------
# PASSWORDS
# -------------------------------------------------------------------------
def hash_password(raw_password: str) -> str:
    return _pwd_context.hash(raw_password)


def verify_password(raw_password: str, hashed_password: str) -> bool:
    return _pwd_context.verify(raw_password, hashed_password)


_dummy_hash: Optional[str] = None


def burn_password_check(raw_password: str) -> None:
    """Spend the same time a real password check does. Called when the username doesn't exist (or is switched off), so the
    response time doesn't tell a caller which usernames are real."""
    global _dummy_hash
    if _dummy_hash is None:
        _dummy_hash = _pwd_context.hash("not-a-real-password")
    _pwd_context.verify(raw_password, _dummy_hash)


# A short list of passwords nobody should use. Not a dictionary attack defence, just the ones that are tried first.
_COMMON_PASSWORDS = {
    "password", "password1", "password12", "password123", "password1234", "passw0rd", "p@ssword", "p@ssw0rd",
    "12345678", "123456789", "1234567890", "11111111", "00000000", "87654321", "123123123", "12341234",
    "qwertyui", "qwerty123", "qwertyuiop", "qwerty12345", "1q2w3e4r", "1qaz2wsx", "abcd1234", "abc12345", "abcdefgh",
    "iloveyou", "letmein1", "welcome1", "welcome123", "admin123", "administrator", "changeme", "changeme123",
    "moneyman", "moneyman1", "moneyman123", "monkey123", "dragon123", "football1", "baseball1", "trustno1",
}


def check_password_strength(password: str, username: Optional[str] = None) -> Optional[str]:
    """Why this password isn't acceptable, or None when it is. The length floor is 8 (as before); on top of that it must not
    be a well-known password, the account's own username, or one character repeated."""
    if len(password) < 8:
        return "Password must be at least 8 characters."
    lowered = password.lower()
    if lowered in _COMMON_PASSWORDS:
        return "That password is too common — pick something less guessable."
    if username and lowered == username.strip().lower():
        return "Password can't be the same as your username."
    if len(set(password)) == 1:
        return "Password can't be one character repeated."
    return None


def generate_temp_password() -> str:
    """A random, human-typeable temp password for admin-created users."""
    return secrets.token_urlsafe(12)


# -------------------------------------------------------------------------
# JWT
# -------------------------------------------------------------------------
MIN_JWT_SECRET_CHARS = 32


def jwt_secret_problem() -> Optional[str]:
    """What is wrong with the configured signing key, or None. Checked at start-up (main.py) and logged, not enforced, so an
    upgrade never locks anyone out of a server whose existing key is merely short."""
    key = config.JWT_SECRET_KEY
    if not key:
        return "JWT_SECRET_KEY is not set, so nobody can sign in."
    if len(key) < MIN_JWT_SECRET_CHARS:
        return (f"JWT_SECRET_KEY is only {len(key)} characters; use at least {MIN_JWT_SECRET_CHARS}. "
                "Generate one with: python -c \"import secrets; print(secrets.token_urlsafe(48))\" "
                "(changing it signs everyone out once).")
    return None


def _require_jwt_secret() -> str:
    if not config.JWT_SECRET_KEY:
        raise TokenError(
            "JWT_SECRET_KEY is not set — required for any auth to work. Generate one with: "
            "python -c \"import secrets; print(secrets.token_urlsafe(48))\""
        )
    return config.JWT_SECRET_KEY


def _encode(claims: dict[str, Any], expires_delta: timedelta) -> str:
    now = datetime.now(timezone.utc)
    payload = {**claims, "iat": now, "exp": now + expires_delta}
    return jwt.encode(payload, _require_jwt_secret(), algorithm="HS256")


def create_access_token(user_id: int) -> str:
    return _encode(
        {"sub": str(user_id), "type": TOKEN_TYPE_ACCESS},
        timedelta(minutes=config.JWT_ACCESS_TOKEN_MINUTES),
    )


def create_mfa_challenge_token(user_id: int) -> str:
    return _encode({"sub": str(user_id), "type": TOKEN_TYPE_MFA_CHALLENGE}, timedelta(minutes=5))


def create_refresh_token_value() -> str:
    """The raw refresh token handed to the client. Not a JWT — an opaque
    random value whose hash is stored server-side (models/refresh_token.py)
    so it can be looked up, rotated, and revoked without decoding anything.
    """
    return secrets.token_urlsafe(48)


def hash_refresh_token(raw_token: str) -> str:
    return hashlib.sha256(raw_token.encode()).hexdigest()


def decode_token(token: str, expected_type: str) -> dict[str, Any]:
    try:
        payload = jwt.decode(token, _require_jwt_secret(), algorithms=["HS256"])
    except jwt.PyJWTError as e:
        raise TokenError("Invalid or expired token.") from e
    if payload.get("type") != expected_type:
        raise TokenError(f"Expected a '{expected_type}' token.")
    return payload


# -------------------------------------------------------------------------
# TOTP (MFA)
# -------------------------------------------------------------------------
def generate_totp_secret() -> str:
    return pyotp.random_base32()


def build_provisioning_uri(totp_secret: str, username: str, issuer: str = "MoneyMan") -> str:
    return pyotp.TOTP(totp_secret).provisioning_uri(name=username, issuer_name=issuer)


def verify_totp_code(totp_secret: str, code: str) -> bool:
    return pyotp.TOTP(totp_secret).verify(code, valid_window=1)


def match_totp_step(totp_secret: str, code: str, after_step: Optional[int] = None) -> Optional[int]:
    """The 30-second step `code` belongs to (the current one or one either side), or None when it matches none of them or the
    step is not newer than `after_step`, the last step already used. A code is good once: replaying it inside its window is
    refused, so a code seen over a shoulder or in a log can't be reused."""
    totp = pyotp.TOTP(totp_secret)
    code = (code or "").strip()
    now_step = int(datetime.now(timezone.utc).timestamp() // totp.interval)
    for step in (now_step - 1, now_step, now_step + 1):
        if secrets.compare_digest(totp.at(step * totp.interval), code):
            if after_step is not None and step <= after_step:
                return None
            return step
    return None


def generate_recovery_codes(count: int = 10) -> list[str]:
    return [secrets.token_hex(5) for _ in range(count)]


def hash_recovery_code(code: str) -> str:
    # Recovery codes are short, high-entropy, single-use tokens (not
    # user-chosen passwords), so a fast hash is fine here — argon2 is
    # reserved for user-chosen passwords where slow hashing matters most.
    return hashlib.sha256(code.encode()).hexdigest()


def verify_recovery_code(code: str, code_hash: str) -> bool:
    return secrets.compare_digest(hash_recovery_code(code), code_hash)
