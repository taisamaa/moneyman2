import html
import logging
import os
import sys
from contextlib import asynccontextmanager
from logging.handlers import RotatingFileHandler
from pathlib import Path
from urllib.parse import quote

from fastapi import Depends, FastAPI, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import HTMLResponse
from routers import plaid_router, auth_router, admin_ops_router, ledger_router  # Adjust import path to match your structure

# Importing models registers every model class on Base's metadata.
import models  # noqa: F401
from api import accounts, buckets, dashboard, home, imports, income_sources, investments, market, moneymap, repayments, spreads, invest, routing, settings as settings_api, expenses, trips, carefree, app_update
from core import clock, config as core_config
from core.public_url import base_url as public_base_url
from core.rate_limit import rate_limit_invite_routes, rate_limit_reset_status_routes

# -------------------------------------------------------------------------
# LOGGING
# -------------------------------------------------------------------------
# Two places: a rotating file, so the in-app Instance screen's log viewer
# (routers/admin_ops_router.py) survives a container restart, and stdout, so
# `docker compose logs` shows the same lines. The stdout copy matters on a fresh
# install: a generated bootstrap admin password is logged once during start-up,
# before anyone can sign in to read the file. Both are attached to the root logger
# so this app's own `logging.getLogger(__name__)` calls and the migrations are
# covered (uvicorn's own loggers keep their own stderr handlers).
# Guarded against duplicate handlers: the test suite imports this module
# fresh per session but FastAPI's TestClient can still trigger re-imports, and
# a second handler would double-write every line.
_log_dir = Path(core_config.LOG_DIR)
_log_dir.mkdir(parents=True, exist_ok=True)
_log_file = _log_dir / "app.log"
_root_logger = logging.getLogger()
if not any(isinstance(h, RotatingFileHandler) and h.baseFilename == str(_log_file.resolve())
           for h in _root_logger.handlers):
    _handler = RotatingFileHandler(_log_file, maxBytes=5 * 1024 * 1024, backupCount=3)
    _handler.setFormatter(logging.Formatter("%(asctime)s %(levelname)s %(name)s: %(message)s"))
    _root_logger.addHandler(_handler)
    _root_logger.setLevel(logging.INFO)
if not any(getattr(h, "_moneyman_stdout", False) for h in _root_logger.handlers):
    _stdout_handler = logging.StreamHandler(sys.stdout)
    _stdout_handler._moneyman_stdout = True
    _stdout_handler.setFormatter(logging.Formatter("%(levelname)s %(name)s: %(message)s"))
    _root_logger.addHandler(_stdout_handler)

# -------------------------------------------------------------------------
# DATABASE INITIALIZATION
# -------------------------------------------------------------------------
# The schema is owned by Alembic migrations (see alembic/versions/). Running
# them on startup brings any database — fresh or existing — up to the latest
# schema WITHOUT dropping user data, replacing the old create_all() + manual
# ALTER approach. (This app runs a single worker, so a startup migration is
# safe; with multiple workers, move this to a deploy step instead.)
def _run_migrations() -> None:
    from alembic import command
    from alembic.config import Config
    from alembic.script import ScriptDirectory
    from sqlalchemy import inspect

    from core.database import engine

    ini_path = os.path.join(os.path.dirname(os.path.abspath(__file__)), "alembic.ini")
    cfg = Config(ini_path)
    cfg.attributes["configure_logger"] = False  # don't clobber app logging

    # Adopt a pre-Alembic database (e.g. the existing prod DB, which has tables
    # but no alembic_version): stamp the baseline as already applied so we don't
    # try to recreate existing tables. A fresh/empty DB skips this and gets the
    # full schema built by upgrade(); an already-tracked DB skips it too.
    tables = set(inspect(engine).get_table_names())
    if "accounts" in tables and "alembic_version" not in tables:
        baseline = ScriptDirectory.from_config(cfg).get_bases()[0]
        command.stamp(cfg, baseline)

    command.upgrade(cfg, "head")


_run_migrations()

# Per-user starter data (accounts, default categories) is no longer seeded
# globally at startup — see the bootstrap-admin migration for existing
# installs, and services.auth_service.admin_create_user (which seeds default
# categories) for every new user going forward.

# -------------------------------------------------------------------------
# API CONTRACT VERSION
# -------------------------------------------------------------------------
# api_version is the *contract* version the frontend negotiates against. The
# frontend is compatible when its major version matches api_version's major.
# Bump the major whenever a breaking request/response change ships.
#
# 4.0.0 (v0.10.2): LEDGERS own everything. Every data endpoint is scoped to a ledger the
# caller belongs to, named by the X-Ledger-Id header (a 403 {code: "no_ledger"} for a user in
# none); per-account sharing (GET/POST/DELETE /api/accounts/{id}/access, GET /api/auth/users)
# is gone — membership is the only access rule; admin create-user/invite take `ledger_ids`
# instead of `is_admin` (one admin per instance, POST /api/auth/admin/transfer); per-user
# Plaid keys (/api/settings/plaid-credentials PUT/DELETE) are replaced by admin-managed
# credential sets (/api/admin/plaid-credentials). See docs/LEDGERS.md.
#
# 3.0.0: GET/PUT /api/plaid/investment-mode removed outright
# (manual and synced investment accounts always coexist now, gated per-
# account — see account_scope_service.py); GET /api/expenses/budgets'
# response shape changed (`categories` -> `budget_categories` +
# `unassigned_categories`, POST/PUT bodies changed to the new budget-
# category grouping shape).
API_VERSION = "4.0.0"
# The product release this server belongs to (docs/releases/). Shown next to the app's own version in Settings so a mismatch is
# visible. Independent of API_VERSION: it moves every release, the contract only on a breaking change.
APP_VERSION = "0.1.0"
# Oldest frontend build this backend still speaks to (informational; the
# frontend enforces compatibility, this lets it show a helpful message).
MIN_FRONTEND = "4.0.0"

# -------------------------------------------------------------------------
# BACKGROUND PLAID SYNC
# -------------------------------------------------------------------------
# Off by default (PLAID_SYNC_ENABLED) — keeps this out of the test suite
# (TestClient re-imports main.app repeatedly; a scheduler starting on every
# import would leak threads) and lets anyone self-hosting without Plaid
# credentials run the app completely untouched by this. BackgroundScheduler
# is thread-based, not asyncio — matches this app's single-worker,
# no-existing-scheduler posture; no new container/process needed.
_scheduler = None


@asynccontextmanager
async def _lifespan(app: FastAPI):
    global _scheduler
    from core import security as _security
    _key_problem = _security.jwt_secret_problem()
    if _key_problem:
        logging.getLogger(__name__).warning("Security: %s", _key_problem)
    jobs = []
    if core_config.PLAID_SYNC_ENABLED:
        from services.plaid_sync_service import run_plaid_sync_all

        jobs.append((run_plaid_sync_all, "interval",
                     {"minutes": core_config.PLAID_SYNC_INTERVAL_MINUTES, "id": "plaid_sync"}))

    # Gated on SMTP actually being configured (an instance_settings DB row,
    # not an env flag — see decisions.md) rather than always registering
    # this job: keeps it out of the test suite exactly like PLAID_SYNC_ENABLED
    # does above (a fresh test DB has no instance_settings rows, so this is
    # never true there), without adding a redundant env var just for that.
    from core.database import SessionLocal
    from services import email_service, instance_settings_service

    db = SessionLocal()
    try:
        email_ready = instance_settings_service.is_email_configured(db)
    finally:
        db.close()
    if email_ready:
        jobs.append((email_service.run_password_reminder_check, "interval",
                     {"hours": 24, "id": "password_reminders"}))

    if jobs:
        from apscheduler.schedulers.background import BackgroundScheduler

        _scheduler = BackgroundScheduler(timezone=clock.zone())  # not tzlocal: a bad TZ must not stop start-up
        for func, trigger, kwargs in jobs:
            _scheduler.add_job(func, trigger, **kwargs)
        _scheduler.start()
    yield
    if _scheduler is not None:
        _scheduler.shutdown(wait=False)


# -------------------------------------------------------------------------
# FASTAPI GATEWAY ENGINE
# -------------------------------------------------------------------------
app = FastAPI(title="Modular Ledger Core API", version=API_VERSION, lifespan=_lifespan)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    # allow_credentials must stay False with a wildcard origin: Starlette's
    # CORS middleware reflects the exact request Origin (instead of "*")
    # whenever allow_credentials=True, which combined with allow_origins=["*"]
    # would let ANY origin make credentialed requests. This app has no
    # cookie/session auth (see app_lock_auth: local PIN only), so there is
    # nothing that needs allow_credentials=True.
    allow_credentials=False,
    allow_methods=["*"],
    allow_headers=["*"],
)

app.include_router(accounts.router)
app.include_router(buckets.router)
app.include_router(income_sources.router)
app.include_router(repayments.router)
app.include_router(spreads.router)
app.include_router(invest.router)
app.include_router(moneymap.router)
app.include_router(routing.router)
app.include_router(dashboard.router)
app.include_router(home.router)
app.include_router(market.router)
app.include_router(imports.router)
app.include_router(investments.router)
app.include_router(settings_api.router)
app.include_router(expenses.router)
app.include_router(trips.router)
app.include_router(carefree.router)
app.include_router(app_update.router)
app.include_router(plaid_router.router)
app.include_router(auth_router.router)
app.include_router(admin_ops_router.router)
app.include_router(ledger_router.router)
app.include_router(ledger_router.admin_router)


@app.get("/api/version", tags=["meta"])
def get_version():
    """Identity + contract version used by the frontend to verify it is
    compatible before switching to this backend. ``env`` lets the frontend
    enforce stricter rules against a production backend than a dev one."""
    return {
        "name": "Modular Ledger Core API",
        "api_version": API_VERSION,
        "app_version": APP_VERSION,
        "min_frontend": MIN_FRONTEND,
        "env": os.getenv("ENV", "development"),
        # The zone the server uses for "today" (the TZ variable) and the date that gives right now, so the app can tell the member
        # when the server's idea of the date is not their phone's.
        "timezone": clock.zone_name(),
        "server_date": clock.today().isoformat(),
    }


# -------------------------------------------------------------------------
# INVITE REDIRECT PAGE
# -------------------------------------------------------------------------
# Plain HTML, not JSON — the QR code/link an admin shares (see
# routers/auth_router.py's admin_create_invite) points here instead of
# directly at the moneyman:// custom scheme. Many QR scanner/camera apps
# hand a scanned link straight to the system browser rather than doing a
# full intent resolution across all installed apps, so a raw custom-scheme
# link often shows "no app can open this link" even when the app IS
# installed and correctly registered — Android just never got a chance to
# offer it. Routing through an actual http(s) page sidesteps that: the page
# itself (running as a real webpage, not a scanner's own intent) redirects
# into the app via JS/an <a> tag, which browsers reliably hand off to
# Android's intent resolution. Same pattern used by Slack/Discord/etc. for
# exactly this reason. Doesn't look up the invite server-side — validity is
# already checked by the existing GET /api/auth/invites/{token} JSON
# endpoint, called by AcceptInviteScreen once the app opens.
@app.get("/invite/{token}", response_class=HTMLResponse, dependencies=[Depends(rate_limit_invite_routes)])
def invite_redirect_page(token: str, request: Request):
    host = public_base_url(request)
    deep_link = f"moneyman://invite?token={quote(token, safe='')}&host={quote(host, safe='')}"
    # The web app is served by this same backend at "/" (see the WEB APP
    # section below) — a browser visitor doesn't need the app installed at
    # all, just this link. Kept alongside the deep link rather than
    # replacing it: a visitor who already has the Android app installed
    # still wants that to open instead of a second, separate web session.
    web_link = f"/?invite_token={quote(token, safe='')}"
    return f"""<!doctype html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Join MoneyMan</title>
<style>
  body {{ background: #0b0b12; color: #fff; font-family: -apple-system, system-ui, sans-serif;
          display: flex; align-items: center; justify-content: center; min-height: 100vh; margin: 0; padding: 24px; }}
  .card {{ max-width: 380px; text-align: center; }}
  h1 {{ font-size: 20px; margin-bottom: 8px; }}
  p {{ color: #a0a0b0; font-size: 14px; line-height: 1.5; }}
  a.button {{ display: inline-block; margin-top: 20px; padding: 14px 28px; background: #635bff;
              color: #fff; text-decoration: none; border-radius: 10px; font-weight: 600; }}
  a.secondary {{ display: block; margin-top: 14px; color: #9d97ff; font-size: 13px;
                 text-decoration: none; }}
  .token {{ margin-top: 24px; padding: 12px; background: #16161f; border-radius: 10px;
            font-family: monospace; font-size: 12px; word-break: break-all; color: #ccc; }}
</style>
</head>
<body>
  <div class="card">
    <h1>Opening MoneyMan&hellip;</h1>
    <p>If nothing happens, make sure the MoneyMan app is installed, then tap below.</p>
    <a class="button" href="{deep_link}">Open MoneyMan</a>
    <a class="secondary" href="{web_link}">Or continue in your browser &rarr;</a>
    <p style="margin-top:28px;">Don't have the app yet? Install it, then come back to this page
    and tap the button — or open the app and use <strong>"Have an invite link?"</strong> on the
    sign-in screen and paste this token:</p>
    <div class="token">{html.escape(token)}</div>
  </div>
  <script>
    // Best-effort automatic attempt; the visible button above is the
    // reliable fallback since some mobile browsers block a bare JS
    // redirect into a custom scheme without a user gesture.
    window.location.replace("{deep_link}");
  </script>
</body>
</html>"""


# Same redirect-page pattern as invite_redirect_page above, for the emailed
# "forgot password" link — moneyman://reset-password (registered in
# AndroidManifest.xml alongside moneyman://invite) rather than reusing the
# invite host, so lib/main.dart can tell the two link types apart.
@app.get("/reset-password/{token}", response_class=HTMLResponse, dependencies=[Depends(rate_limit_reset_status_routes)])
def reset_password_redirect_page(token: str, request: Request):
    host = public_base_url(request)
    deep_link = f"moneyman://reset-password?token={quote(token, safe='')}&host={quote(host, safe='')}"
    web_link = f"/?reset_token={quote(token, safe='')}"
    return f"""<!doctype html>
<html>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Reset your MoneyMan password</title>
<style>
  body {{ background: #0b0b12; color: #fff; font-family: -apple-system, system-ui, sans-serif;
          display: flex; align-items: center; justify-content: center; min-height: 100vh; margin: 0; padding: 24px; }}
  .card {{ max-width: 380px; text-align: center; }}
  h1 {{ font-size: 20px; margin-bottom: 8px; }}
  p {{ color: #a0a0b0; font-size: 14px; line-height: 1.5; }}
  a.button {{ display: inline-block; margin-top: 20px; padding: 14px 28px; background: #635bff;
              color: #fff; text-decoration: none; border-radius: 10px; font-weight: 600; }}
  a.secondary {{ display: block; margin-top: 14px; color: #9d97ff; font-size: 13px;
                 text-decoration: none; }}
</style>
</head>
<body>
  <div class="card">
    <h1>Opening MoneyMan&hellip;</h1>
    <p>If nothing happens, make sure the MoneyMan app is installed, then tap below.</p>
    <a class="button" href="{deep_link}">Open MoneyMan</a>
    <a class="secondary" href="{web_link}">Or continue in your browser &rarr;</a>
  </div>
  <script>
    window.location.replace("{deep_link}");
  </script>
</body>
</html>"""


# -------------------------------------------------------------------------
# WEB APP
# -------------------------------------------------------------------------
# The Flutter-web build of frontend/lib/main.dart — the SAME app the Android
# APK ships (no separate admin build/entry point anymore; admin users just
# see more options in Settings once logged in, see settings_screen.dart's
# "Administration" section). NOT built by backend/Dockerfile itself (see its
# comment: building Flutter inside Docker proved too fragile across
# cirruslabs/flutter image tags). Instead: run
# `flutter build web -t lib/main.dart -o build/web_app` and copy the output
# to backend/web_app/ before `docker build`/`uvicorn main:app` — see
# docs/INSTALLATION.md. Mounted only when present, so skipping this step
# (local dev, tests, or anyone who only wants the API + mobile APK) leaves
# everything else completely unaffected. Registered last, after every other
# route above, so it only ever catches what nothing else matched — see
# INVITE REDIRECT PAGE and every /api/* route above for what takes priority.
# `html=True` serves index.html for a request to / (no browser-level
# routing here — the app swaps screens in place via Flutter's own Navigator
# rather than real browser URL paths, so there are no other deep-linkable
# sub-paths to fall back for; the one exception, an invite link's
# `?invite_token=` query param, is still a request for `/` itself).
_web_app_dir = Path(__file__).resolve().parent / "web_app"
if _web_app_dir.is_dir():
    from fastapi.staticfiles import StaticFiles

    app.mount("/", StaticFiles(directory=str(_web_app_dir), html=True), name="web-app")
