"""Encrypt/decrypt Plaid access tokens at rest.

Thin wrapper over core/crypto.py's generic encrypt/decrypt, kept as its own
module (rather than inlining core.crypto everywhere) so existing call sites
and tests naming Plaid tokens specifically don't need to change.
"""
from core.crypto import EncryptionKeyMissing, decrypt, encrypt

# Back-compat alias: existing call sites/tests raise/catch this name.
PlaidEncryptionKeyMissing = EncryptionKeyMissing


def encrypt_token(raw_token: str) -> str:
    return encrypt(raw_token)


def decrypt_token(ciphertext: str) -> str:
    return decrypt(ciphertext)
