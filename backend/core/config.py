# -------------------------------------------------------------------------
# APPLICATION CONFIGURATION
# -------------------------------------------------------------------------
import os

from dotenv import load_dotenv

# Loads backend/.env for local/dev runs (uvicorn main:app directly). In
# Docker, real environment variables set via docker-compose's `environment:`
# take precedence regardless — load_dotenv() never overwrites an already-set
# os.environ value. This used to live only in core/plaid_client.py, which
# meant every OTHER setting below silently depended on plaid_client.py having
# been imported first; centralized here since config.py is the one place all
# settings should be read.
load_dotenv()

# Allow the database location to be overridden via environment variable so the
# SQLite file can live on a mounted Docker volume (persists across rebuilds).
DATABASE_URL = os.environ.get(
    "DATABASE_URL", "sqlite:///./ledger_persistence.db"
)

# -------------------------------------------------------------------------
# INVESTMENT PRICE API
# -------------------------------------------------------------------------
# Free market-data provider used to quote holdings (current + historical
# closes). Finnhub (60 req/min) is the default; Alpha Vantage (~25/day)
# is a fallback. Both require a free API key. Without a key the app still works
# — holdings fall back to their manually entered price / last cached quote.
PRICE_API_PROVIDER = os.environ.get("PRICE_API_PROVIDER", "finnhub")
PRICE_API_KEY = os.environ.get("PRICE_API_KEY", "")
PRICE_API_KEY_FALLBACK = os.environ.get("PRICE_API_KEY_FALLBACK", "")

# -------------------------------------------------------------------------
# PLAID
# -------------------------------------------------------------------------
# Instance-wide fallback used when a user hasn't configured their own Plaid
# credentials via the app — see core/plaid_client.py's per-user factory,
# which prefers per-user credentials but falls back to these.
PLAID_CLIENT_ID = os.environ.get("PLAID_CLIENT_ID", "")
PLAID_SECRET = os.environ.get("PLAID_SECRET", "")
# The same secret locked with a passphrase (scripts/encrypt_plaid_secret.py, core/secret_box.py). Used only when PLAID_SECRET is empty;
# Plaid stays locked after each start until the admin types the passphrase in the app.
PLAID_SECRET_ENC = os.environ.get("PLAID_SECRET_ENC", "").strip()
# "sandbox" or "production", matching the keys. Case and stray spaces are forgiven; anything else is refused when Plaid is used (core/plaid_client.py).
PLAID_ENV = os.environ.get("PLAID_ENV", "sandbox").strip().lower() or "sandbox"
# Master switch: background sync only runs when this is true — lets anyone
# self-hosting without Plaid credentials run the app untouched, and keeps the
# scheduler out of tests.
PLAID_SYNC_ENABLED = os.environ.get("PLAID_SYNC_ENABLED", "false").lower() == "true"
PLAID_SYNC_INTERVAL_MINUTES = int(os.environ.get("PLAID_SYNC_INTERVAL_MINUTES", "30"))

# -------------------------------------------------------------------------
# SECRETS AT REST / AUTH
# -------------------------------------------------------------------------
# Fernet key encrypting Plaid access tokens, per-user Plaid credentials, and
# TOTP MFA secrets at rest (core/crypto.py). core.crypto falls back to
# PLAID_TOKEN_ENCRYPTION_KEY (read live, not baked in here) so upgrading
# deployments — and tests that monkeypatch that name — keep working.
APP_ENCRYPTION_KEY = os.environ.get("APP_ENCRYPTION_KEY", "")
PLAID_TOKEN_ENCRYPTION_KEY = os.environ.get("PLAID_TOKEN_ENCRYPTION_KEY", "")

# HS256 signing key for JWT access/refresh tokens. Required for any auth to
# work; there's no safe default, so an empty value will fail loudly the first
# time a token is issued/verified rather than silently signing with "".
JWT_SECRET_KEY = os.environ.get("JWT_SECRET_KEY", "")
JWT_ACCESS_TOKEN_MINUTES = int(os.environ.get("JWT_ACCESS_TOKEN_MINUTES", "30"))
JWT_REFRESH_TOKEN_DAYS = int(os.environ.get("JWT_REFRESH_TOKEN_DAYS", "30"))

# Bootstrap admin account created by the first-run Alembic migration if no
# users exist yet. If unset, a random password is generated and logged once.
BOOTSTRAP_ADMIN_USERNAME = os.environ.get("BOOTSTRAP_ADMIN_USERNAME", "admin")
BOOTSTRAP_ADMIN_PASSWORD = os.environ.get("BOOTSTRAP_ADMIN_PASSWORD", "")

# -------------------------------------------------------------------------
# ADMIN OPERATIONS (backend/routers/admin_ops_router.py)
# -------------------------------------------------------------------------
# Where the rotating app log file lives — a real file (not just stdout) so the
# in-app Instance screen's log viewer survives a container restart. Mounted on
# the same kind of persistent volume as BACKUP_DIR in docker-compose.prod.yml.
LOG_DIR = os.environ.get("LOG_DIR", "./logs")

# -------------------------------------------------------------------------
# HARDENING (v0.13.5)
# -------------------------------------------------------------------------
# The address people reach this server at (e.g. https://money.example.com). Every link the server emails (invite, password
# reset) is built from it. Left empty, links fall back to the Host header of the request that asked for them, which a caller
# can forge, so set it on any server reachable from outside your own network. No trailing path.
PUBLIC_BASE_URL = os.environ.get("PUBLIC_BASE_URL", "").strip().rstrip("/")

# Largest file the import endpoints will accept, in megabytes. A statement is a few hundred KB; this is a memory-exhaustion guard.
MAX_UPLOAD_MB = int(os.environ.get("MAX_UPLOAD_MB", "10") or 10)
