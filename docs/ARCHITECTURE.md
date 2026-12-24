# Architecture

MoneyMan is a FastAPI backend on SQLite (through SQLAlchemy) and a Flutter app that talks to it. The same Flutter code builds the Android app and a web app the backend serves at `/`.

```
moneyman2/
├── backend/
│   ├── api/        # route handlers, one module per resource
│   ├── routers/    # auth, ledgers, admin ops and Plaid routes
│   ├── models/     # SQLAlchemy models
│   ├── schemas/    # Pydantic request and response models
│   ├── services/   # business logic: money maths, imports, parsing
│   ├── core/       # DB session, config, ledger scoping, Plaid client, pricing
│   ├── alembic/    # schema migrations
│   ├── scripts/    # backup, restore and other ops scripts
│   └── main.py     # entry point: runs migrations, mounts the web app
├── frontend/lib/
│   ├── screens/    # one widget tree per screen
│   ├── services/   # Dio API client, backend config, PIN lock, active ledger
│   ├── widgets/    # shared widgets
│   └── core/       # theme, formatting, small pure helpers
├── features/       # one page per feature: requirements and the tests that cover them
├── docs/
└── scripts/        # release and test-world scripts
```

## Backend

- **Layers.** Route handlers deal with HTTP and call `services/`, which hold the logic and the transactions, and talk to `models/`. Money maths and multi-step database work belong in services, not in handlers.
- **Database.** SQLite. Alembic owns the schema (`backend/alembic/versions/`), and `main.py` runs `alembic upgrade head` at start-up. That is safe only because the app runs a single worker; with more workers, migrations would have to move to a separate deploy step.
- **Money** is `Decimal`, never `float`.
- **Statement import** lives in `services/statement_parsers/`: one module per institution (Chase, Capital One) and `generic.py` as the fallback, with shared helpers in `common.py`.
- **Contract version.** `GET /api/version` returns `api_version` and `min_frontend`. The app checks them before it treats a backend as usable. `app_version` is the product release and moves independently.

## Frontend

- **Backend switching.** The app can point at any backend. `screens/backend_setup_screen.dart` and `services/backend_config.dart` store the address, and the app checks compatibility against `/api/version` before accepting it.
- **App lock.** A 4-digit PIN on every platform, plus biometric unlock on mobile. The app locks on a cold start and when it has been in the background (`services/lock_service.dart`, `widgets/app_lock.dart`).
- **API client.** `services/api_service.dart` wraps Dio, with one method per backend endpoint. Screens call the backend only through it.
- **Tabs.** Dashboard, Invest, Expenses, MoneyMap and Goals. Income routing sits under Goals, and the Home planner and Trips are in the menu.

## Ledgers and request scoping

Every request that touches financial data runs inside one **ledger** the caller belongs to (see [LEDGERS.md](LEDGERS.md)). The client names it in the `X-Ledger-Id` header. `core/auth_deps.get_scope` checks membership, never trusting the header, and returns a `core.scope.Scope(user_id, ledger_id)`. Handlers pass that to services in place of a bare user id.

`ledger_id` on the root tables (accounts, categories, rules, buckets, trips, Plaid items and the like) decides ownership. Everything else, such as transactions, holdings and balance history, is reached through its account. `user_id` is kept only as the creator.

On the client, `services/ledger_controller.dart` holds the user's ledgers and the active one, `ApiService` sends the header, and `widgets/ledger_gate.dart` sits between sign-in and the app. It shows a "not part of any ledger" screen when there are none, and rebuilds the whole app on a switch.

Plaid keys are resolved per ledger for new links and per linked bank for existing ones (`core/plaid_client.py`).

## Dashboard, routing and the Home planner

The first tab is the **Dashboard**: an Overview of widgets (each member starts from one default layout and keeps their own copy) plus the accounts list. **Routing**, which shows how each income is split between goals, is under the Goals tab. The **Home planner** is in the menu.

The backend support is small and reuses existing queries: `goal_service.py` (pace), `routing_service.py` (income streams, issues, fixes), `dashboard_service.py` (layouts and a few aggregates), and `mortgage_rate_service.py` and `home_service.py` (rates, prefill, scenarios). The mortgage maths runs in the app (`frontend/lib/core/mortgage_math.dart`). Requirement-to-test tables are in `features/`.

## Bank connection health and market benchmarks

A bank link (a Plaid *item*) has a **health** separate from its `status`. `core/plaid_errors.py` sorts every Plaid failure into one of four kinds:

- transient, which the server retries with backoff
- needs the member, repaired in place with Link's update mode
- revoked, so the member connects again and the accounts are re-attached
- configuration, which is the admin's to fix

`services/plaid_health_service.py` records successes and failures and schedules retries. It also probes a bank that is waiting on the member, using the cheap `item/get`, so it heals itself, warns before consent expires, and describes each bank for the app. The scheduler (`run_plaid_sync_all`) hands off to it and never overlaps runs. There are no webhooks, because a self-hosted server usually has no public URL.

Index closes come from FRED (`market_index_service.py`, cached like the mortgage rates), and the deposit-adjusted portfolio return comes from `portfolio_performance_service.py`. The comparison card on the Invest tab draws both. See `features/plaid_connection_health.md` and `features/market_benchmarks.md`.

## Spread expenses and the Invest tab

**Spread** (`spread_service.py`, `recurring_spread_service.py`, table `expense_spreads`): an expense can be shown as equal monthly shares over `months` from `start_month`, in whole cents with the last month taking the odd cents. The transaction and balance are never touched. Budget, MoneyMap and the summary read the shares instead of the charge, and a credit matched as a refund shrinks the net, so past months drop too. "Recurring & spread" adds the recurring charges' monthly cost to this month's shares. The Expenses "Spent" figure uses `frontend/lib/core/spend_total.dart` (`heroTotalFor`), because shares aren't list lines.

**Invest** (`invest_service.py`, `retirement_growth_service.py`, `transfer_service.py`; tables `invest_tags`, `invest_settings`, `retirement_anchors`, `transfer_links`): the member's tag decides which group an account or one position belongs to (HYSA & cash, Investments, Retirement, Hidden), never a per-broker rule. Plaid's own fields only produce suggestions. Retirement growth is `end - start - put in - converted in + converted out`, from Plaid balances and transactions, with typed anchors only where Plaid has no data. Transfers between the member's own accounts are matched by amount and date, never by wording, and only confirmed pairs change what counts as spending. Everything is ledger-scoped. [TEST_WORLD.md](TEST_WORLD.md) describes a simulated household that exercises every screen.

## Key terms

| Term | Meaning |
|---|---|
| Ledger | The unit of ownership and access. It owns accounts (with their transactions, history and holdings), categories and rules, buckets, trips, budgets and Plaid links. A user sees it only as a member. |
| Account | A checking, savings, brokerage, credit card or loan account. Holds a running balance and belongs to exactly one ledger. |
| Bucket (goal) | A virtual envelope that earmarks part of recorded deposits, with an optional cap, target amount and date. The server reports whether it is on pace. Every balance change is kept as history. |
| Income source | A named income arriving in one hand-kept account (say "Sam paycheck"). A goal rule can be tied to one, and a deposit is recorded as an income source. See `features/goals_income_routing.md`. |
| Routing | How each income is split between goals, what that adds up to per month, and what to fix. Worked out in `services/routing_service.py`. |
| Dashboard layout | A member's own set and order of Overview widgets in a ledger. Private to them. |
| Transaction | A categorized line from manual entry, statement import or Plaid. Categories are assigned automatically and can be corrected. |
| Investment lot | A purchase lot for a holding. Drives cost basis, short and long-term gain, and year-to-date performance. |

## Tests and CI

Backend tests are in `backend/tests/` (run `pytest` from `backend/`), and frontend tests are in `frontend/test/`. The repo-root `Jenkinsfile` runs them on a self-hosted Jenkins and runs the release pipeline.
