"""Shared pytest fixtures for the whole backend test suite.

CRITICAL: this file must NEVER point at the real ledger_persistence.db. It
creates a fresh temp SQLite file and sets DATABASE_URL to it *before* any
application module is imported — core.database creates the SQLAlchemy engine
at import time, bound to whatever DATABASE_URL is set at that moment, so this
has to happen first, ahead of every other import in this file.
"""

import os
import shutil
import tempfile
import time

from cryptography.fernet import Fernet

# The server's clock follows TZ (core/clock.py) while many tests build dates with date.today(), which follows the
# process's local zone. Pin both to UTC so a run never depends on the developer's zone or the hour (a US evening is already
# "tomorrow" in UTC, which used to fail date assertions).
os.environ["TZ"] = "UTC"
if hasattr(time, "tzset"):
    time.tzset()

_TMP_DIR = tempfile.mkdtemp(prefix="moneyman-test-")
_DB_PATH = os.path.join(_TMP_DIR, "test.db")
os.environ["DATABASE_URL"] = f"sqlite:///{_DB_PATH}"

# core.config reads these via os.environ.get() at import time, so they must
# be set before `import main` (below) transitively imports core.config.
os.environ.setdefault("JWT_SECRET_KEY", "test-jwt-secret-key-not-for-production")
os.environ.setdefault("APP_ENCRYPTION_KEY", Fernet.generate_key().decode())
# Keep the admin-ops log file and backup directory inside the same throwaway
# temp dir as the test DB — never the real ./logs or ./backups on disk.
os.environ.setdefault("LOG_DIR", os.path.join(_TMP_DIR, "logs"))
os.environ.setdefault("BACKUP_DIR", os.path.join(_TMP_DIR, "backups"))

import atexit  # noqa: E402

atexit.register(lambda: shutil.rmtree(_TMP_DIR, ignore_errors=True))

import pytest  # noqa: E402
from fastapi.testclient import TestClient  # noqa: E402

import main  # noqa: E402  (import AFTER DATABASE_URL is set — this is what
# actually exercises the real Alembic migration chain against a brand-new,
# empty database once per test session: a valuable regression check in its
# own right, proving the app still installs cleanly from scratch.)
from core import security  # noqa: E402
from core.database import Base, SessionLocal, engine  # noqa: E402
from models.user import UserModel  # noqa: E402
from core.scope import Scope  # noqa: E402
from services import ledger_service  # noqa: E402
from services.expense_seed_service import seed_expense_categories  # noqa: E402

TEST_USERNAME = "testuser"
TEST_PASSWORD = "test-password-not-for-production"


@pytest.fixture(autouse=True)
def fresh_rate_limits():
    """The sign-in limiters are process-wide; every test starts with empty ones."""
    from core import rate_limit

    for limiter in rate_limit.ALL_ADDRESS_LIMITERS:
        limiter._hits.clear()
    for failures in (rate_limit.login_failures, rate_limit.mfa_failures):
        failures._fails.clear()
    yield


@pytest.fixture(autouse=True)
def clean_db():
    """Reset to a known, realistic baseline before every test: drop every
    table, recreate the current schema, create one active test user, and
    seed that user's own starter expense/income categories (exactly what a
    fresh install gets for a newly created user). This gives full isolation
    between tests without re-running Alembic on every single one — the
    schema was already built once by main's import-time migration."""
    # FK enforcement is ON for the app's engine; ledgers <-> buckets form a real FK cycle
    # (a bucket belongs to a ledger, a ledger links one bucket), so drop with enforcement off.
    with engine.connect() as conn:
        conn.exec_driver_sql("PRAGMA foreign_keys=OFF")
        Base.metadata.drop_all(bind=conn)
        conn.commit()
        # The pragma lives on the pooled connection: put enforcement back before it is reused,
        # or every later request would run with ON DELETE CASCADE / SET NULL silently disabled.
        conn.exec_driver_sql("PRAGMA foreign_keys=ON")
    Base.metadata.create_all(bind=engine)
    session = SessionLocal()
    try:
        user = UserModel(
            username=TEST_USERNAME,
            email="testuser@example.com",
            hashed_password=security.hash_password(TEST_PASSWORD),
            is_admin=True,
            is_active=True,
        )
        session.add(user)
        session.commit()
        session.refresh(user)
        # A fresh install: the admin plus ONE default ledger (the admin is a member of it, with the
        # starter categories seeded into the ledger, exactly like the real bootstrap).
        ledger = ledger_service.ensure_default_ledger(session)
        ledger_service.join_new_user(session, user)
        seed_expense_categories(session, Scope(user_id=user.id, ledger_id=ledger.id))
        session.commit()
    finally:
        session.close()
    yield


@pytest.fixture
def test_user_id() -> int:
    """The id of the standard test user created by clean_db — for tests that
    need to construct rows directly (via the `db` fixture) with a user_id."""
    session = SessionLocal()
    try:
        user = session.query(UserModel).filter(UserModel.username == TEST_USERNAME).first()
        return user.id
    finally:
        session.close()


@pytest.fixture
def test_ledger_id() -> int:
    """The id of the default ledger created by clean_db (the standard test user is a member)."""
    session = SessionLocal()
    try:
        return ledger_service.get_default_ledger(session).id
    finally:
        session.close()


@pytest.fixture
def test_scope(test_user_id, test_ledger_id) -> Scope:
    """(standard test user, default ledger) — for tests that call services directly."""
    return Scope(user_id=test_user_id, ledger_id=test_ledger_id)


@pytest.fixture
def auth_token(test_user_id) -> str:
    """A valid access token for the standard test user, minted directly
    (no need to hit /api/auth/login from every test)."""
    return security.create_access_token(test_user_id)


@pytest.fixture
def client(auth_token):
    """HTTP client for functional/API-level tests. Every request carries a
    bearer token for the standard test user — every route now requires
    authentication, so a client with no token would 401 on everything."""
    c = TestClient(main.app)
    c.headers.update({"Authorization": f"Bearer {auth_token}"})
    return c


@pytest.fixture
def unauthenticated_client():
    """A client with no bearer token — for tests that specifically verify
    the 401-when-missing-auth behavior."""
    return TestClient(main.app)


@pytest.fixture
def db():
    """Direct DB session for tests that call service functions/query models
    directly rather than going through the HTTP API."""
    session = SessionLocal()
    try:
        yield session
    finally:
        session.close()


class FakePlaidClient:
    """A stand-in for a real plaid_api.PlaidApi instance. Tests set whatever
    methods they need (`fake_plaid_client.item_remove = lambda req: {}`) —
    mirrors how tests used to monkeypatch attributes directly on the old
    module-level `client` singleton, before it became a per-user factory."""


@pytest.fixture
def fake_plaid_client(monkeypatch):
    """Patches the Plaid client factories (core.plaid_client) — both the per-ledger one (new
    links) and the per-item one (existing banks) — so every code path that builds a client gets
    this same fake object instead of a real plaid_api.PlaidApi. Bypasses the "is Plaid configured
    for this ledger" check entirely, which is fine for tests that aren't testing that check."""
    from services import account_sync_service, plaid_health_service, plaid_service, plaid_sync_service

    fake = FakePlaidClient()
    monkeypatch.setattr(plaid_service, "get_plaid_client_for_ledger", lambda db, ledger_id: fake)
    monkeypatch.setattr(plaid_service, "get_plaid_client_for_item", lambda db, item: fake)
    monkeypatch.setattr(plaid_sync_service, "get_plaid_client_for_item", lambda db, item: fake)
    monkeypatch.setattr(plaid_health_service, "get_plaid_client_for_item", lambda db, item: fake)
    monkeypatch.setattr(account_sync_service, "get_plaid_client_for_item", lambda db, item: fake)
    return fake

@pytest.fixture(autouse=True)
def no_recheck_follow_ups_or_cooldown(monkeypatch):
    """"Ask the bank to re-check" schedules delayed syncs on real timer threads and remembers when a bank was last asked. A test must never
    leave a timer that fires later against another test's database, nor inherit another test's cooldown."""
    from services import plaid_service

    monkeypatch.setattr(plaid_service, "RECHECK_FOLLOW_UPS", ())
    monkeypatch.setattr(plaid_service, "_last_asked", {})
