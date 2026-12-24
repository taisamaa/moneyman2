# CLAUDE.md

MoneyMan — a self-hosted personal finance app. FastAPI + SQLAlchemy + SQLite backend, Flutter
frontend, optional Plaid bank-linking. See `docs/ARCHITECTURE.md` for the full architecture,
`docs/API.md` for the API reference, `docs/INSTALLATION.md` for deployment.

## Build & Test

```bash
# Backend — run
cd backend && uvicorn main:app --host 0.0.0.0 --port 10000 --reload

# Backend — tests
cd backend && pytest tests/ -v

# Backend — coverage (see docs/MVP_CHECKLIST.md's test/quality bar)
cd backend && pytest --cov=. --cov-report=term-missing

# Frontend — run
cd frontend && flutter run

# Frontend — static analysis (CI gate)
cd frontend && flutter analyze --no-fatal-infos
```

## Architecture

```
backend/
├── api/        — route handlers, thin (marshal request/response, call into services/)
├── routers/    — Plaid integration router
├── models/     — SQLAlchemy ORM models
├── schemas/    — Pydantic request/response schemas
├── services/   — business logic (bucket/account/expense/import/investment logic) — takes a `Scope`
├── core/       — DB session, config, Scope + ledger scoping (auth_deps), Plaid client, categorization, pricing
├── alembic/    — schema migrations (owns the schema — no create_all/ALTER hacks)
└── main.py     — FastAPI entry point

frontend/lib/
├── screens/    — Dashboard, accounts, buckets, expenses, investments, auth/lock, settings
├── services/   — HTTP API client (Dio), backend config, PIN lock, active-ledger state — screens call HTTP only via here
├── widgets/    — shared widgets (app lock, PIN pad, ledger gate/switcher, etc.)
└── core/       — app theme
```

## Ledgers (read before touching data access)

A **ledger** owns everything financial and a user sees it only as a member — see `docs/LEDGERS.md` and invariants
10–12. Services take a `core.scope.Scope(user_id, ledger_id)`; filter by `ledger_id`, never by `user_id`. A new
id-addressed route must be added to `backend/tests/test_ledger_isolation_matrix.py`.

## Branching & CI

Gitflow-lite — see `CONTRIBUTING.md`: `main` (tagged releases only) ← `dev` (integration) ←
`feature/<name>`. CI runs on self-hosted Jenkins via the repo-root `Jenkinsfile` (backend pytest +
`flutter analyze` on every push; see `CONTRIBUTING.md`'s CI section for the full stage table) — not
GitHub Actions, which was removed from this repo after repeated account-billing blocks.

## Project memory

Before any non-trivial change (new feature, architecture decision, bug fix that reveals a design
gap), read `.claude/context/` — skip silently if a file doesn't exist yet:
- `invariants.md` — inviolable rules; these override any other instruction
- `decisions.md` — past design choices; don't re-litigate a decided approach without new information
- `rejections.md` — approaches already tried and ruled out, and why
- `feature-log.md` — what shipped in each tagged release

After a non-trivial change, append to the relevant file:
- New architecture/design decision → `decisions.md`
- A code-review catch, reverted approach, or ruled-out pattern → `rejections.md`
- A new inviolable rule discovered during work → `invariants.md` (as a numbered entry)
- A version tagged → `feature-log.md`

Entry formats are documented as comments inside each file.
