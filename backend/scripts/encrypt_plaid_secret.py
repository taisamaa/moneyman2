#!/usr/bin/env python3
"""Lock your Plaid secret with a passphrase before it goes into docker compose / Portainer.

    docker run --rm -it ghcr.io/<owner>/moneyman2:latest python scripts/encrypt_plaid_secret.py
    (or, from a checkout:  cd backend && python scripts/encrypt_plaid_secret.py)

It asks for the secret and a passphrase (neither is echoed or kept), and prints one line:  PLAID_SECRET_ENC=mm1$...
Put that line in your .env (or the Portainer stack's environment) INSTEAD of PLAID_SECRET. After each start the admin types the
passphrase once in the app (Settings > Administration > Plaid keys) and Plaid works until the next restart.
"""
import getpass
import os
import sys

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), ".."))
from core import secret_box  # noqa: E402


def main() -> int:
    secret = getpass.getpass("Plaid secret (from the Plaid dashboard): ").strip()
    if not secret:
        print("No secret given.", file=sys.stderr)
        return 1
    phrase = getpass.getpass("Choose a passphrase (you type it in the app after every restart): ")
    if len(phrase) < 8:
        print("Use at least 8 characters.", file=sys.stderr)
        return 1
    if getpass.getpass("Passphrase again: ") != phrase:
        print("The two passphrases differ.", file=sys.stderr)
        return 1
    sealed = secret_box.seal(secret, phrase)
    secret_box.unseal(sealed, phrase)  # prove it opens before you rely on it
    print("\nAdd this line to your .env (or the Portainer stack's environment variables), and leave PLAID_SECRET empty:\n")
    print(f"PLAID_SECRET_ENC={sealed}\n")
    print("Keep the passphrase somewhere safe: without it the line cannot be opened (enter the keys in the app instead).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
