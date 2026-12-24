# Project state overview

Last regenerated: 2026-11-25 (by `regenerate.py` in this folder). Read this first, then the layer file for the area you are changing. The
append-only logs one level up say *why* (`decisions.md`, `rejections.md`, `invariants.md`, `feature-log.md`); this folder says *what is
there now*. Feature requirements and their tests are in `features/*.md` at the repo root.

## Tech stack
- **Backend**: FastAPI + SQLAlchemy + SQLite (`DATABASE_URL`), schema owned by Alembic (no `create_all`, no ad-hoc ALTER). The Docker image has
  no compiler (570 MB). Python 3.11.
- **Frontend**: Flutter, one dark theme (`core/theme.dart`), a Dio `ApiService` as the only HTTP boundary. The backend also serves the
  Flutter web build at `/`.
- **CI/release**: self-hosted Jenkins (`Jenkinsfile`). A tag build runs pytest, `flutter analyze`, a Docker build, then publishes the prod APK
  and pushes `ghcr.io/taisamaa/moneyman-backend:<tag>` and `:latest`. Gitflow-lite: `feature/*` -> `dev` -> `main` (tags only).
- **Versions**: product version lives in three places a test keeps equal (`frontend/lib/core/app_version.dart`, `pubspec.yaml`,
  `APP_VERSION` in `backend/main.py`). `API_VERSION` (4.0.0) moves only on a breaking contract change.

## Who owns data: ledgers
A **ledger** owns everything financial; a person sees it as a member. Services take `core.scope.Scope(user_id, ledger_id)` and filter by
`ledger_id`, never by `user_id` (invariants 10-12; `docs/LEDGERS.md`). Layouts and Home-planner scenarios are the exception: private to one
member of one ledger (invariant 14). Plaid keys are per ledger (`plaid_credentials`, assigned by the admin). Every new id-addressed route
must be added to `backend/tests/test_ledger_isolation_matrix.py`.

## Auth
Multi-user, short-lived JWT access tokens + rotated, hashed refresh tokens, argon2, optional TOTP MFA. Registration is admin-gated (create a
user, or a 72-hour invite link). The PIN/biometric app lock is local UI only and does not protect the API.

## Features shipped or in progress (details in `features/` and `docs/releases/`)
- Accounts, net worth, balance history; manual and Plaid-synced accounts; liabilities.
- **Buckets are goals** (v0.11.0): target, date, pace, history, complete/archive; several **income sources** per goal, routed when a deposit
  is recorded; **Routing** tab (splits, Fixes with Undo, Flow). `backend-services.md` -> `goal_service`, `routing_service`, `income_source_service`.
- **Dashboard** with a per-member customizable Overview (v0.11.0); Budget group in the menu; **Home planner** (maths in the app, weekly rate from FRED).
- Expenses and income: manual, CSV/OFX/PDF import, categorization, rename rules, Uncategorized, HYSA/credits kinds, recurring, trips, budgets and snapshot.
- Investments: lots, ST/LT gains, pricing, Fidelity import, Plaid holdings.
- **Bank connection health** (v0.11.1, unreleased): classification, backoff, self-healing probes, repair in place, re-link adoption.
- **Market comparison** (v0.11.1, unreleased): S&P 500 / Dow / Nasdaq Composite from FRED against a deposit-adjusted portfolio return.
- Multi-user, MFA, admin (backups, logs, health, restart), instance settings.

## Traps worth knowing before touching related code
- **Sign conventions differ by source**: the app uses negative = outflow; Plaid's `amount > 0` means money left (flipped in `plaid_sync_service`);
  card statement PDFs print charges positive (flipped in the parsers). Crossing these is a repeat bug class.
- **"Today" is the server's local date** (`date.today()`) everywhere a `Date` is compared; stored *timestamps* are naive UTC. SQLite's
  `date('now')` is UTC, so never use it for a `Date` column (the v0.11.0 migration did and failed on Jenkins; see `rejections.md` 2026-10-06).
- **Two importers**: `services/import_service.py` (legacy, balance only) vs `expense_import_service.py` (current, real transactions).
- **`billpay` kind is saved but hidden** (card payments); not the same as `ignore_rules`.
- **A Plaid failure is never shown raw** and a bank waiting on the member is probed, not synced (invariant 16).
- **A portfolio is compared with an index only on a deposit-adjusted return** (invariant 17).
- **Flutter tests**: load the real Roboto font (`test/helpers/fonts.dart`; the default test font is ~40% wider), pass `ApiService` into screens,
  use `FakeApi` (`throwing[...]` for a specific error), and test a layout at 360 px. API errors go through `core/error_text.dart`, never `$e`.
- **Dev machine**: a backend container named `moneyman_backend_dev` on this laptop is an old (API 3.0.0) image, not the user's real server.


