# Feature Log

<!-- Append one entry per tagged release (see CONTRIBUTING.md's release process: PR dev->main,
     then `git tag vX.Y.Z`). Never edit past entries. -->
<!-- Format:
## vX.Y.Z — YYYY-MM-DD
**Features added:** <bullet list>
**Key files changed:** <comma-separated key files or layers>
**Key architectural decisions:** <brief note or "none">
-->

<!-- Only one tag exists so far (v0.0.1, 2026-08-06), predating this file. Not backfilled —
     the shipped-feature history for everything before this context system existed lives in
     git log / commit messages / the user's own ~/.claude memory notes, not here. Start
     recording from the next tagged release forward. -->

## v0.1.0 — 2026-09-13
**Features added:** Multi-user auth (JWT + argon2 + TOTP MFA + recovery codes, admin-gated user
creation + invite links, per-user data isolation); Plaid bank-linking (Link SDK, transaction sync,
background sync scheduler, per-user credentials); Trips (auto-detect from a flight/rental-car/
hotel booking, manual creation, location-based auto-tagging of expenses, manual add/remove); web
app (the same Flutter app served at `/` by the backend — no separate desktop/iOS build); admin
panel retired (no separate `/admin` build — an admin's Settings screen gets an extra
"Administration" section instead, same account, mobile or web); rate limiting added to
`/api/auth/login`/`/api/auth/login/mfa`; test/quality bar defined (pytest-cov baseline, 87%
backend coverage, 303 tests).
**Key files changed:** `backend/services/auth_service.py`, `core/security.py`,
`services/plaid_service.py`/`plaid_sync_service.py`, `services/trip_service.py`,
`core/trip_detection.py`, `backend/main.py` (web app mount), `frontend/lib/screens/
settings_screen.dart` (Administration section), deleted `frontend/lib/main_admin.dart`/
`admin_home_screen.dart`, `core/rate_limit.py`, `.coveragerc`.
**Key architectural decisions:** No separate admin build — admin screens reached only via
Settings, same JWT/`is_admin` gate as everything else (see `decisions.md`, 2026-09-13 entry).
Trip location matching is text-heuristic, not geocoded (see `decisions.md`, 2026-09-12 entry).

## v0.1.1 — 2026-09-13
**Features added:** None — patch release. Fixed two bugs found during a follow-up on-device
native APK QA pass: (1) `add_account_screen.dart` never sent `is_investment`/`is_liability` when
creating an account, silently breaking the Investments feature and net-worth liability accounting
for accounts created with an investment (401k/Roth IRA/Stocks/HSA) or liability (Credit Card)
type; (2) the "Connect live prices" bottom sheet (`price_key_prompt.dart`) overflowed under the
keyboard. Also: `docker-compose.prod.yml` now sets `pull_policy: always` on both services so
`docker compose up -d` alone always fetches the current `:latest` image, instead of silently
reusing whatever was cached locally until someone remembered a separate `pull` first.
**Key files changed:** `frontend/lib/screens/add_account_screen.dart`,
`frontend/lib/widgets/price_key_prompt.dart`, `docker-compose.prod.yml`, `docs/INSTALLATION.md`.
**Key architectural decisions:** none.

## v0.1.2 — 2026-09-14
**Features added:** None — critical patch release, reported directly from the real production
deployment right after v0.1.1 shipped. PIN setup was completely broken on the web build, blocking
first login entirely: (1) `lock_service.dart` used `FlutterSecureStorage` unconditionally, which
silently fails on web outside a secure context (HTTPS or `localhost`) — a real LAN-IP deployment
over plain HTTP hit this on every PIN save; fixed with the same `kIsWeb` → `SharedPreferences`
fallback `auth_token_storage.dart` already used for login tokens. (2) The PIN keypad had no
physical-keyboard support anywhere — a tap-only widget built only for touchscreens; centralized
keyboard handling into the shared `PinKeypad` widget so all three screens that use it (lock,
change-PIN, verify-PIN) got fixed from one place instead of three separate patches.
**Key files changed:** `frontend/lib/services/lock_service.dart`,
`frontend/lib/widgets/pin_pad.dart`, `frontend/lib/screens/lock_screen.dart`.
**Key architectural decisions:** none — see `.claude/context/rejections.md`'s 2026-09-14 entry for
the root-cause writeup of why the prior on-device QA pass missed both bugs (the `adb reverse`
test setup accidentally used `localhost`, a browser-exempted secure context; web testing was
touch-only, which structurally can't catch a keyboard-input gap) and the resulting change to how
this kind of bug gets tested for going forward.

## v0.2.0 — 2026-09-14
**Features added:** (1) Self-service "change password" in Settings → Security, for any user —
the backend endpoint (`POST /api/auth/password`) already existed with zero frontend callers
before this. (2) A forced "set a new password" gate on login when the backend reports
`must_change_password: true` — already set for admin-created accounts, admin password resets,
and every fresh install's bootstrap admin, but never enforced anywhere in the frontend before
this; the screen can't be backed out of. (3) Web login skips the PIN step entirely (`kIsWeb`-
gated in `AppLock`; native Android/iOS unchanged) — a password at sign-in is now the only lock
on web, matching Immich/Nextcloud. (4) A persistent top bar with an account-avatar menu on web,
replacing the mobile-shaped "gear icon → Settings → Administration tiles" path with direct
Settings/Manage users/Instance/Log out entries (additive — Settings' own tiles are unchanged).
(5) A "+ Add transaction" picker on Trip Detail: a new `GET /api/trips/{id}/candidate-
transactions` endpoint (account-scope + date-range + untagged filter, mirroring the existing
auto-backfill query) feeds a checkbox list; confirming bulk-tags the selection by looping the
existing per-transaction `PATCH /api/expenses/transactions/{id}` endpoint.
**Bugs found and fixed during on-device QA, before they ever shipped:** the app's Dio 401-retry
interceptor treated every 401 on a non-auth route as "stale access token, refresh and retry" —
but a wrong *current* password on the new change-password screen also 401s, for a reason no
token refresh can fix, and retrying re-enters the same interceptor for the retried request too.
With no bound on retries this looped forever (confirmed via the QA backend's log repeating
`password→401, refresh→200` without end) instead of surfacing the real error. Fixed by bounding
each original request to one retry. Also: the Trips picker's AppBar title was being squeezed out
entirely by its own "Add (N)" action button inheriting the app's global full-width button theme
(`Size.fromHeight(54)` → `Size(double.infinity, 54)`) meant for standalone Column buttons, not an
AppBar actions Row — given an explicit compact style.
**Key files changed:** `frontend/lib/screens/change_password_screen.dart` (new),
`frontend/lib/screens/trip_add_transactions_screen.dart` (new), `frontend/lib/screens/
login_screen.dart`, `frontend/lib/widgets/app_lock.dart`, `frontend/lib/screens/
navigation_shell.dart`, `frontend/lib/services/api_service.dart`, `backend/api/trips.py`,
`backend/services/trip_service.py`.
**Key architectural decisions:** Bulk-tag-on-confirm loops the existing single-transaction PATCH
endpoint rather than adding a new bulk endpoint — see `decisions.md`'s 2026-09-14 entry. Shipped
as one PR (#31) with 6 separated commits instead of the originally-planned 5 separate PRs, since
the features shared files closely enough in practice that splitting them further would have been
artificial — see `decisions.md`'s other 2026-09-14 entry. Verified end-to-end on a connected
Android device against an isolated QA backend/database (not the user's real data): the forced
password-change gate (including confirming the system back button can't bypass it), the
self-service change-password error path, native PIN regression-checked as unchanged, and the
full Trips picker round-trip. The web-only features (skip-PIN, top bar) were verified via a
successful `flutter build web` only — no interactive browser testing was available in this
environment; flagged as a real gap, not claimed as covered.

## v0.2.1 — 2026-09-15
**Features added:** None — patch release. Investigated a real production report: a linked Chase
Item showed "Connected" in Settings, "Show Plaid in Expenses" was on, yet Expenses stayed in
manual mode and "Sync now" returned 0 added/0 modified/0 removed. Traced the entire linkage chain
(`exchange_public_token` → `list_available_accounts` → `commit_accounts` → `sync_item`) end to
end and found no code bug — every failure path already raised and surfaced an error to the user.
The actual gap was visibility into the *successful*-looking paths: a Plaid Item's "Connected"
status only proves the login succeeded, not that any account was ever committed (a separate step,
the in-app account-picker screen after Link closes) — and a zero-local-accounts sync legitimately
returns a clean `{0,0,0}` with no exception and no `item.last_error`, indistinguishable from a
real "nothing new" sync unless you already know to check whether accounts exist. Added
`logger.info`/`logger.warning` at each of these previously-silent points (item created, accounts
offered by the picker, accounts committed, manual sync result, and the zero-local-accounts case
specifically), queryable via the existing Settings → Administration → Instance → Logs viewer.
**Key files changed:** `backend/services/plaid_service.py`, `backend/services/
plaid_sync_service.py`.
**Key architectural decisions:** none. Two screenshots from the reporting user (Settings →
Connected accounts showing a "Connected" Chase item alongside an older "Disconnected" one, and
Expenses stuck in manual mode with the display toggle already on) were the deciding evidence that
ruled out a display-toggle bug and pointed at the account-commit step specifically — most likely
the "Choose accounts" screen after Plaid Link not being completed on either linking attempt,
rather than a bug in this app's own account-selection code (read end-to-end, found correct).

## v0.3.0 — 2026-09-15
**Features added:** A master `expense_mode` toggle ("manual"/"plaid") replacing the old
`plaid_display_enabled` display preference — one authoritative mode per user, enforced by the
backend at every relevant write path rather than just filtered in the UI: `POST /api/accounts`
rejects creating a non-investment-type account while in Plaid mode (investment types unaffected in
either mode), manual transaction entry and statement import are rejected outright in Plaid mode,
and a trip's accounts must all match the current mode. A new `GET /api/plaid/connection-status`
does a live `create_link_token` check so the app can show the real reason Plaid isn't reachable
before the user ever attempts to link a bank, rather than only after a failed attempt. Settings
gained a promoted "Expense tracking mode" section (segmented Manual/Automated control) showing
this check inline; "Connect a bank" only renders once mode is Automated and Plaid credentials are
configured. Expenses now reads the mode directly (no more softening by whether a Plaid account
happens to exist) and shows an explicit "No bank connected yet" empty state in Plaid mode with no
accounts linked; its mode indicator's "Change in Settings" is now a real link, not dead text. Add
Account disables the 4 non-investment account types while in Plaid mode. Trips' account picker
matches the current mode instead of permanently excluding Plaid accounts (closing a gap where
Plaid-only users couldn't use Trips at all).
**Key files changed:** `backend/services/plaid_service.py`, `backend/services/account_service.py`,
`backend/services/trip_service.py`, `backend/services/expense_service.py`, `backend/services/
import_service.py`, `backend/services/expense_import_service.py`, `backend/routers/
plaid_router.py`, `backend/schemas/plaid_schema.py`, a new Alembic migration backfilling
`expense_mode` from the old setting, `frontend/lib/screens/settings_screen.dart`, `frontend/lib/
screens/expenses_screen.dart`, `frontend/lib/screens/add_account_screen.dart`, `frontend/lib/
screens/add_trip_screen.dart`, `frontend/lib/services/api_service.dart`.
**Key architectural decisions:** Renamed/replaced the old setting key outright rather than adding
a second toggle layered on top — see `decisions.md`'s 2026-09-14 "Master expense_mode toggle"
entry for the full rationale and the scope calls made without a round-trip to the user (non-
investment gating applies broadly, not literally just "Credit Card"; Trips becomes mode-aware
rather than staying permanently manual-only; mode switches never delete data). Verified end-to-end
on-device against the real Plaid sandbox API (not mocked) — not-configured and real Plaid
rejection errors both surface correctly, the Connect-a-bank gate, Add Account's type-gating and
investment-account exemption, the Expenses empty state, and the Trips picker's mode filter. Also
carries forward the CI fix from v0.2.1's cycle (PR #37/#38) that removed the Docker build's
dependency on GitHub Actions artifact storage — the `Release APK builds` job remains exposed to
that same quota and is still failing as of this release; known, deferred, not re-litigated here.

## v0.4.0 — 2026-09-19
**Features added:** Shared multi-user account access — the biggest reversal of MoneyMan's earlier
strict single-owner data model to date. Every account (manual or Plaid) defaults private to its
creator; access to another user on the same server is always an explicit grant, never automatic,
via a new "Manage access" screen (reached from an account's Graph & analysis app bar) and new
`GET/POST/DELETE /api/accounts/{id}/access` endpoints, backed by a new `account_access` junction
table (`AccountAccessModel`) that's now the single source of truth for "can user X see/use account
Y" — replacing `AccountModel.user_id == user_id` checks across `account_service`, `expense_service`,
`expense_import_service`, `import_service`, `investment_service`, `investment_import_service`,
`trip_service`, and `bucket_service`'s account-reference lookups. A user with access gets full
read/write on the account's data (transactions, balance history, investment holdings) — no finer
per-user permission. Trips widen from creator-only to "requester has access to every one of the
trip's accounts," since a trip is nothing but an aggregation over a specific account set. A new
non-admin `GET /api/auth/users` (slim id/username list) powers the "share with" picker. Categories,
category rules, and buckets-as-an-entity deliberately stay per-creator this pass — a documented,
known limitation, not an oversight (see `decisions.md`). Separately: the expense_mode toggle's
"Automated" option is now genuinely disabled (greyed out, not just erroring after a tap) until a
live Plaid connection-status check actually passes, with an inline hint explaining why not.
**Key files changed:** `backend/models/account_access.py` (new), `backend/services/
account_access_service.py` (new), a new Alembic migration, `backend/api/accounts.py`,
`backend/routers/auth_router.py`, `backend/services/{account,bucket,expense,expense_import,
import,investment,investment_import,trip,plaid}_service.py`, `frontend/lib/screens/
manage_account_access_screen.dart` (new), `frontend/lib/screens/account_analysis_screen.dart`,
`frontend/lib/screens/settings_screen.dart`.
**Key architectural decisions:** Per-account sharing (not "everything shared instance-wide" or
"only Plaid data shareable") was the user's own explicit choice among three options presented —
see `decisions.md`'s 2026-09-19 entry for the full rationale, the scope calls made without a
further round-trip (which entities became access-gated vs. stayed per-creator, and why), and the
documented category-boundary known limitation. The upgrade migration auto-shares every existing
account with every existing user on the instance (a one-time cross-join backfill, per the user's
explicit "auto-migrate to shared" choice) — verified via a downgrade/upgrade cycle against seeded
2-user/1-account data. Verified end-to-end both automated (11 new tests in
`tests/test_account_access.py`, plus confirming `tests/test_multi_user_isolation.py`'s existing 7
assertions still pass unchanged) and on a live two-real-user on-device QA backend: created an
account as one user, confirmed a second real user got 404s everywhere, shared it through the new
UI, confirmed the second user's account list now included it, then unshared and confirmed they
lost access again. The mode-toggle gating was verified against the real live Plaid sandbox API
with intentionally-invalid per-user credentials, confirming the connection-status check is a true
reachability check, not just a "credentials present" check.

## v0.5.0 — 2026-09-19
**What shipped:** Brokerage / 401k / IRA accounts linked through Plaid now appear in the Invest tab
and net worth, with holdings synced as a Plaid-priced snapshot (read-only in the app; refreshed on
every sync). Banks linked before this release get an "Enable investments" button (Plaid Link update
mode — reuses the Item, no extra connection). New links request Plaid's maximum 730 days of history.
Sync hardening: errored Items are retried (previously skipped forever), per-Item DB sessions,
bounded restart on `TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION`, 10s/120s timeouts on every Plaid
call, SQLite busy timeout, holdings failures isolated from transaction sync. Transactions: visible
"Delete transaction" on the Expenses edit sheet; a deleted pending Plaid transaction keeps its posted
twin excluded; search treats `%`/`_` literally; select-all in search. Docker base pinned to
`python:3.11-slim-bookworm` (the floating tag moved to trixie and broke the v0.4.0 image with
`exec format error` on the user's host).
**Key files changed:** `backend/services/plaid_investment_sync_service.py` (new),
`plaid_sync_service.py`, `plaid_service.py`, `investment_service.py`, `core/plaid_client.py`,
`core/database.py`, Alembic `f7a8b9c0d1e2`, `backend/Dockerfile`, `frontend/lib/screens/{settings,
plaid_link,investment_detail,investments,expenses,transaction_search}_screen.dart`.
**Key architectural decisions:** see `decisions.md` 2026-09-19 "Plaid investment accounts" entry.
**Known limits:** Plaid caps history at 730 days (nothing before ~Sept 2024 from Plaid); the window is
fixed at first link, so earlier-linked banks keep theirs unless re-linked; verified with a mocked
Plaid SDK only, not live Plaid; no APK attached (Actions artifact-storage quota).

## v0.6.0 — 2026-09-20
**What shipped:** Independent Manual/Auto switches for Expenses and Invest (each on its own tab, all four
combinations; Auto is read-only and enforced server-side). Settings split into Expense accounts (Plaid) and
Investment accounts (Plaid); Plaid Items carry a `purpose`. Synced checking/savings and a new HYSA appear in
the Ledger and net worth via one scoping rule (`ledger_visible`); credit cards stay out. A taxable brokerage's
cash-sweep fund (SPAXX…) is carved into a read-only "<Institution> HYSA" account with balance, history and
deposit/withdrawal activity. Auto-mode Invest shows allocation, dividends & interest, net contributions and
honest cost-basis handling; YTD price gain / short-long split / by-year remain Manual-only.
**Key files changed:** `backend/services/{account_scope,plaid_investment_sync,plaid_sync,plaid,investment,
account}_service.py`, `backend/models/investment_transaction.py` (new), Alembic `a9b0c1d2e3f4`,
`frontend/lib/widgets/auto_manual_toggle.dart` (new), `frontend/lib/screens/{investments,expenses,settings,
dashboard,plaid_link,investment_detail,account_analysis,add_account}_screen.dart`.
**Key architectural decisions:** see `decisions.md` 2026-09-20 entry.
**Known limits:** not verified against live Plaid (mocked SDK + simulated upgrade only); investment-transaction
subtype classification unverified on Fidelity data; a manual cash account duplicating a synced one still counts;
Plaid history capped at 730 days; no APK attached (Actions artifact-storage quota).

## v0.6.1 — 2026-09-20
**What shipped:** Plaid-synced transactions are categorized using Plaid's own `personal_finance_category` (a new
tier between merchant rules and MCC; rules/user corrections still win; only confident matches; renamed/deleted
categories skipped) with a per-bank "Re-categorize" action for already-synced rows. Trips → "Add transactions"
picker: default window = trip dates ±3 days, search across all dates on the trip's cards, "A week earlier /
A week later" buttons that widen the window repeatedly, selection kept across searches.
**Key files changed:** `backend/core/plaid_categories.py` (new), `core/categorize.py`, `services/plaid_sync_service.py`,
`services/plaid_service.py`, `services/trip_service.py`, `api/trips.py`,
`frontend/lib/screens/{trip_add_transactions,trip_detail,settings}_screen.dart`.
**Key architectural decisions:** see `decisions.md` 2026-09-20 entries (Plaid categories tier; trip picker window).
**Known limits:** Plaid category mapping unverified against live data; no schema change; no APK (Actions artifact quota).

## v0.6.2 — 2026-09-20
**What shipped:** Every transaction shows the card/account it was made on beside its category (Expenses, search,
trip detail). Include/exclude chips per card on the Expenses tab (summary, hero, breakdown and list move together;
stored as the excluded set per Manual/Auto mode so new cards are included by default) and over a trip's own cards
in the "Add transactions" picker (`account_ids`, narrow-only). Create-bucket "Use account balance" button (fills the
balance, or the unearmarked remainder). Correcting a DoorDash/Uber Eats/Grubhub/Postmates/Instacart order now
teaches the whole platform (auto-categorized orders follow; hand-set ones don't).
**Key files changed:** `backend/core/categorize.py`, `backend/services/{expense,trip}_service.py`, `backend/api/{expenses,trips}.py`,
`frontend/lib/screens/{expenses,transaction_search,trip_detail,trip_add_transactions,add_bucket}_screen.dart`.
**Key architectural decisions:** see `decisions.md` 2026-09-20 (card name/filters/bucket seed) and `rejections.md` (delivery-platform rules).
**Known limits:** released before being tried on live data (user redeployed to check); no schema change; no APK (Actions artifact quota).

## v0.6.3 — 2026-09-20
**What shipped:** Auto-categorize — Plaid's category is stored on every synced transaction and a per-user map
(`plaid_category_map`) lets the user file each Plaid category under one of THEIR OWN categories (new screen reached from
the Expenses "need a category" banner; applies to uncategorized transactions only, all-or-nothing, and to future syncs).
Fixes ~940 of ~1,150 transactions staying Uncategorized for a user whose categories are all custom-named. CI: APK
artifacts no longer uploaded on every run (they filled the free plan's 500 MB Actions storage and every later upload
failed); APKs now build on version tags (`release-apk.yml`) and attach to the GitHub Release; the weekly cleanup also
prunes artifacts (>2d) and old workflow runs (>30d).
**Key files changed:** `backend/models/plaid_category_map.py` (new), Alembic `b0c1d2e3f4a5`,
`backend/services/plaid_category_service.py` (new), `core/categorize.py`, `core/plaid_categories.py`,
`services/plaid_sync_service.py`, `api/expenses.py`, `frontend/lib/screens/plaid_categories_screen.dart` (new),
`.github/workflows/{full-build,release-apk,cache-cleanup}.yml`.
**Key architectural decisions:** see `decisions.md` 2026-09-20 "Plaid categories are mapped to the USER's categories".
**Known limits:** CI APKs are debug-signed by the runner (install as a new app, can't update a locally built one);
the map is per-Plaid-category (Uber rides vs Uber Eats can't be split); not run against live Plaid data before release.

## v0.6.4 — 2026-09-20
**What shipped:** Fix for `DioException [receive timeout]` on Re-scan / Re-categorize / Sync now (and price refresh, backup,
restore): the client-wide 5 s timeout was shorter than these operations. Long body-less POSTs now use `_postLong` (5 min,
including the connect timeout, which the web adapter treats as time-to-first-byte); file uploads get 5 min send/receive.
Auto-categorize refreshes after a failed/partial re-scan.
**Key files changed:** `frontend/lib/services/api_service.dart`, `frontend/lib/screens/plaid_categories_screen.dart`.
**Key architectural decisions:** see `rejections.md` 2026-09-20 (client timeout).
**Known limits:** multipart uploads still rely on the client's 5 s connect timeout (untested via `fetch` in a browser); no schema change.

## v0.6.5 — 2026-09-20
**What shipped:** The last bucket can be deleted (the dashboard's "Cannot delete the last bucket" guard was a UI-only rule from the
initial commit; the server never required a bucket, and with none, deposits land in the account in full). Deleting any bucket now
asks first, stating what goes (the bucket, its rules, its earmarked balance — account balances untouched).
**Key files changed:** `frontend/lib/screens/dashboard_screen.dart`, `backend/tests/test_buckets.py`.
**Known limits:** none; no schema change.

## v0.7.0 — 2026-09-23
**What shipped:** Six features (five approved together as "what's missing vs. YNAB/Monarch", one requested as a
follow-up), an architecture fix for the app's original mixed manual/automated-investment gap, and a stability/
edge-case review pass — the first real release since v0.6.5, breaking API contract v3.

- **Net worth breakdown**: cash/investments/debt split card on the Ledger tab, matching the trend's own total.
- **Category rules screen**: view/edit/delete the merchant-pattern rules `core.categorize` checks (seeded and
  learned), without needing another correction to fix a wrong one.
- **Export transactions**: date-ranged CSV download from Settings, mirroring the Expenses list's own filters.
- **Recurring charge detection**: a pure read over transaction history (amount + interval consistency, lapsed
  cutoff) surfacing likely subscriptions/bills, with a per-item dismiss.
- **Budget categories**: a user-defined spending bucket (e.g. "Food") rolling up one or more real expense
  categories (Groceries, Eating Out, Food Delivery), each with its own monthly limit and live progress — shipped
  as a simpler 1:1-category version first, then redesigned same-cycle into the grouping shape once the gap
  ("budget categories are different to transaction categories") was called out; the 1:1 version never shipped in
  a tagged release, so the redesign dropped its table outright rather than migrating it forward.
- **Investment accounts drop their manual/auto mode gate**: the mixed-household gap from the original 5.0/6.0
  design (a hand-tracked 401k Plaid can't reach, alongside a synced brokerage) — manual and Plaid-synced
  investment accounts now always coexist, visible and editable, gated only per-account by `plaid_account_id`
  rather than a household-wide `investment_mode` switch (which is removed entirely, endpoints included).
- **Stability review**: found and fixed 3 more bugs while at it — Budgets' total silently dropped uncategorized/
  shared-account spend; CSV export had no formula-injection guard; Category Rules accepted catastrophic-
  backtracking regex patterns.
- Daily (not weekly/30-day) Actions storage cleanup, keeping only the most recent 40 workflow runs — the actual
  fix attempt for repeated ~3s CI failures, which turned out to be a GitHub billing/payment issue on the account,
  outside this repo's control (CI has been down for this entire release; every PR since was merged on local
  verification instead).
**Key files changed:** `backend/models/{budget_category,recurring_dismissal}.py` (new; `category_budget.py`
removed), `backend/services/{budget,recurring,export,account_scope,investment,account,plaid}_service.py`,
`backend/api/{expenses,investments}.py`, `backend/routers/plaid_router.py`, 4 new Alembic migrations (final head
`e0f1a2b3c4d5`), `frontend/lib/screens/{budgets,budget_categories,recurring,export,category_rules,investments,
add_account,settings,dashboard}_screen.dart` (2 new), `frontend/lib/services/{api_service,backend_config}.dart`,
`.github/workflows/cache-cleanup.yml`.
**Key architectural decisions:** see `decisions.md`'s 2026-09-22/23 entries (budgets-vs-buckets, investment-mode
removal, budget-categories redesign, the 3 stability fixes) and `rejections.md`'s matching 2026-09-22 entries.
**Known limits:** none of this release's work has been exercised against a live Plaid connection or run through
GitHub Actions (still down at the account-billing level) — every PR this cycle was merged on local verification
(full backend pytest + `flutter analyze` + a full `flutter build web` compile check) instead; no rollover in
Budgets; no icon/color picker yet for a budget category (defaults to a generic swatch); the ReDoS guard on
category-rule patterns is a heuristic, not a formal proof.

## v0.8.0 — 2026-09-23
**What shipped:** The two pieces left over from this session's earlier Category-Details / InvestMixed Artifact
mockup, now built as real code. (1) Tapping the Expenses tab's BY CATEGORY / BY SOURCE card opens a full-screen,
page-able details view — swipe or use the chevrons to move a previous/next month (or year, for the Year/All
range), tap the donut or a legend row to multi-select categories, with a matching transaction list grouped by
month when paging by year. Pure frontend — reuses the same summary/transactions endpoints the Expenses tab itself
already calls. (2) Manual (non-itemized, non-Plaid) investment accounts get an actual "Update total" affordance
— an inline button on the Invest tab's account tile and a matching button on the account detail screen, both
opening a small sheet to type in the month's new total. This was the literal original gap behind this session's
"I have to manually update a family member's 401k every month" report: the investment-mode architecture fix (v0.7.0)
let a manual account coexist with synced ones, but there was genuinely nowhere in the UI to type in its new
balance. No backend changes for either — `services/expense_service.py`'s existing filters and
`account_service.update_account`'s existing balance-set path both already supported this; only the UI callers
were missing.
**Key files changed:** `frontend/lib/screens/category_details_screen.dart` (new), `frontend/lib/widgets/
update_investment_total_sheet.dart` (new), `frontend/lib/screens/{expenses,investments,investment_detail}_
screen.dart`.
**Known limits:** not exercised on-device this pass — the connected test device dropped its USB connection
mid-verification and didn't reconnect before release; verified instead via `flutter analyze` (whole project,
clean) and a full `flutter build web` compile. No backend changes, so the existing backend test suite (497
passing) is unaffected but doesn't cover this UI directly.

## v0.9.0 — 2026-09-24
**Features added:** Navigation redesign — the app bars on Ledger and Expenses were carrying 4–6 icons each with
no consistent logic for what stayed visible versus what got buried two taps deep in Settings. Replaced with one
navigation drawer, shared by every native screen (hamburger tap or a left-edge swipe), holding Budgets, Budget
categories, Recurring, Trips, Import statement, Export transactions, Category rules, Settings, and (admins only)
Administration, plus a footer with Lock now. The 4-tab bottom nav (native) and 4-link top bar (web) are
unchanged — research done before writing any code (Material Design 3, Monarch Money, Copilot Money) was
unanimous that changing the tab set per screen hurts discoverability, so this redesign only touches what sits
*above* that stable tab set. Ledger's action row is now hamburger + Update balances + Refresh (Settings and
Lock moved into the drawer). Expenses' app bar is now hamburger + Search + Sync (Plaid mode only) — Trips,
Recurring, Budgets and Import statement moved into the drawer, and the manual-mode "Add" icon was dropped
outright (not moved) since the FAB one row down already did the same thing. Web has no drawer of its own — its
existing account-avatar menu grew the same sections instead, since a slide-out panel is a phone-space-
constrained pattern a browser with room for a persistent top bar doesn't need. Mocked up first as an Artifact
Design canvas (per-screen decision table + before/after boards) and approved by the user before any code
changed.
**Key files changed:** `frontend/lib/widgets/nav_drawer.dart` (new), `frontend/lib/screens/{navigation_shell,
dashboard_screen,expenses_screen}.dart`.
**Key architectural decisions:** see `decisions.md`'s 2026-09-24 entry — includes the two real deviations found
while wiring the approved mockup into actual code (Update balances stays a Dashboard-local action rather than a
generic drawer entry, since its handler needs Dashboard's own already-loaded account/bucket state; Plaid
credentials/Backend & market data/Security/About stay one Settings entry rather than four separate rows, since
they're sections of one existing screen).
**Known limits:** frontend-only change; backend test suite untouched and not re-run this pass (this sandboxed
dev environment has no Python venv tooling available without sudo, which needs an interactive password this
session doesn't have — a genuinely new constraint, not the already-known GitHub Actions billing block). Verified
via `flutter analyze --no-fatal-infos` only (clean, whole project) — no on-device or browser QA pass yet.

## v0.10.0 — 2026-09-28
**Features added:** Stability initiative Phase 0 + 0.5. Finished half-built features: `clear_category`/
`clear_limit` actions (mirroring the existing `clear_trip` pattern), a budget-category icon/color picker, a
shared-account category-resolution fix (a co-sharer's category on a joint account now resolves by name/color
instead of showing blank "Uncategorized"), and account/category filter chips on the Export screen. Added
instance-wide email support: bring-your-own SMTP, invite emails, self-service "forgot password" (with a
genuinely self-service reset-password flow, not just an admin-triggered reset), and a friendly (non-forced)
annual password-change reminder.
**Key files changed:** `backend/services/{email_service,instance_settings_service,password_reset_service}.py`
(new), `backend/models/{instance_setting,password_reset_token}.py` (new), `frontend/lib/screens/{forgot_
password_screen,reset_password_screen}.dart` (new), `frontend/lib/screens/{admin_ops_screen,budget_categories_
screen,export_screen}.dart`, `frontend/lib/widgets/app_lock.dart`, `frontend/lib/main.dart`.
**Key architectural decisions:** see `decisions.md`'s 2026-09-25/26/27 entries — instance-wide settings get
their own key/value table separate from the existing per-user one; password-reset tokens mirror the existing
invite-token pattern; Docker image publish moved from every dev/main push to release-tag-only, fixing a Jenkins
host permission issue that had nothing to do with code correctness.
**Bugs caught by on-device QA, not static analysis, and fixed before release:** the new Email (SMTP) settings
card rendered completely blank on-device (a `FilledButton.icon` layout quirk — see `rejections.md`'s 2026-09-26
entry); invite/reset-password deep links silently did nothing when the recipient was logged out or PIN-locked —
the two most common real-world cases, and a pre-existing bug in the invite flow too, not just the new one (see
`rejections.md`); the Export screen's new filter chips overflowed the viewport with this instance's full
category list (`rejections.md`).
**Known limits:** live email delivery only tested against mocked SMTP — the self-hosted admin still needs to
verify a real send with their own mail provider. The Jenkins host's `docker.sock` permission issue is fixed as
of this release (confirmed: this tag's own build built and pushed the Docker image successfully, and built both
APK flavors) — the first two retries of the APK build stage hit unrelated, transient build-agent issues (a
Gradle daemon crash under resource pressure, then a corrupted shared Gradle transform cache left behind by that
crash, cleared by hand) rather than anything code- or release-process-related.

## v0.10.1 — 2026-09-30
**Features added:** Budget snapshot — a budget-vs-actual table for one month or for the ledger's budget year up
to a chosen month (new "Budget snapshot" drawer/web-menu entry). Budgets are effective-dated ("only this month"
or "this month onwards" on every edit, carried forward, never backfilled, 0 = not set); category membership is
date-ranged (e.g. Costco joins Grocery from September without rewriting August); months with no budget are
detected per category and fillable; Trips and Unbudgeted rows; income / net saved; Fixed vs Variable tags and
subtotals; a configurable budget-year start month. Budgets now belong to a **ledger** (a group of users who share
them; other ledgers never see them). Trips ↔ bucket link: every expense added to a trip is deducted from a linked
bucket (e.g. Travel), previewed before linking, refunded on unlink, shown on the Trips row.
**Key files changed:** `backend/services/{budget_service,budget_snapshot_service,ledger_service,trip_bucket_service,
bucket_service}.py`, `backend/models/{ledger,budget_category}.py`, `backend/alembic/versions/{a3b4c5d6e7f8,
b4c5d6e7f8a9}_*.py`, `backend/api/expenses.py`, `frontend/lib/screens/{budget_snapshot_screen,
budget_categories_screen}.dart`, `frontend/lib/services/api_service.dart`.
**Key architectural decisions:** see `decisions.md`'s 2026-09-28 and 2026-09-29 entries — effective-dated amounts
and membership supersede the flat "one limit, every month" design; ledgers scope budgets only (account access is
still per account); the trip-bucket deduction is kept correct by an idempotent reconcile against a per-transaction
record rather than by hooking every write path.
**Known limits:** existing `monthly_limit` values were deliberately not migrated (budgets are entered fresh with
real start months); the upgrade backfills ledgers from account sharing transitively; bucket balances are
corrected on the next read rather than at write time; recording a bucket payment for a trip expense would deduct
twice; the Buckets screen still lists only a user's own buckets. The new screens were verified by
`flutter analyze` and an HTML re-creation rendered from real backend responses, not by a run of the compiled app.
Full lists in `features/budget_snapshot.md` and `features/trip_bucket_link.md`.

## v0.10.2 — 2026-10-02
**Features added:** Ledgers own everything — a ledger holds accounts, categories/rules, buckets, trips, budgets, Plaid
links and the Expenses mode; membership is the only access rule (per-account sharing retired); an account lives in
exactly one ledger; no combined view, the app shows one ledger at a time (`X-Ledger-Id`, server falls back to
last-used → default → first). One transferable instance admin who creates/renames/deletes ledgers, manages
membership and join requests, and has no implicit access to ledger contents. Ledger switcher in the drawer; a
no-ledger screen with join requests; Administration → Ledgers and Plaid keys. Plaid keys are admin-managed
credential sets (one per ledger or none; the default ledger falls back to the env keys; each linked bank keeps the
keys that created it). Upgrade collapses v0.10.1's ledgers into one Default ledger. API contract 4.0.0.
**Key files changed:** `backend/{core/scope,core/auth_deps,core/plaid_client}.py`, `backend/models/{ledger,plaid_credential}.py`,
`backend/services/*` (all take a `Scope`), `backend/routers/ledger_router.py`,
`backend/alembic/versions/c5d6e7f8a9b0_ledger_ownership.py`, `frontend/lib/services/ledger_controller.dart`,
`frontend/lib/widgets/{ledger_gate,ledger_switcher,ledger_picker}.dart`,
`frontend/lib/screens/{no_ledger,admin_ledgers,admin_plaid_keys}_screen.dart`.
**Key architectural decisions:** see `decisions.md`'s 2026-09-30 entry and invariants 10–12 — services take a
`Scope(user_id, ledger_id)` and filter by `ledger_id` only; membership is verified on every request, never trusted
from the header; the admin's privacy-by-default is a convention, not a security boundary.
**Known limits:** no cross-ledger net worth, no moving an account between ledgers, no per-ledger roles, ledger names
visible to a user in no ledger; the upgrade merges same-named categories (a downgrade can't un-merge them). Hand-tested
on an Android phone except create-user/invite with ledgers, Make admin and the web build. Full list in
`docs/LEDGERS.md` and `features/ledgers.md`.

## v0.10.3 — 2026-10-04
**Features added:** Inbound transfers/ATM deposits are income instead of hidden `billpay`; inbound Zelle/Venmo are credits; Fidelity
`FID BKG SVC` lines are From/To HYSA (new Expenses tab) and sit outside Net saved; budget snapshot `Net saved = income + credits −
expenses` plus `Next month starts with = Net saved + From HYSA − To HYSA`. Uncategorized tab (kind `uncategorized`: ATM withdrawals and
unplaceable bank transfers, in no total) with a "Treat this as" picker and a Hidden-payments view. Rename rules (`COT*HTL` → a chosen name,
literal contains-match on the original text, optional category, future always / existing opt-in, conflict prompts, deleting keeps past
renames, `transactions.original_description`). First-launch setup-screen bug fixed (`BackendConfig.chosen`). v0.10.1 release notes written.
**Key files changed:** `backend/services/{expense_import_service,plaid_sync_service,expense_service,budget_snapshot_service,description_rule_service}.py`,
`backend/models/description_rule.py`, `backend/alembic/versions/{d6e7f8a9b0c1,e7f8a9b0c1d2,f8a9b0c1d2e3}_*.py`, `backend/api/expenses.py`,
`frontend/lib/screens/{expenses_screen,budget_snapshot_screen,category_rules_screen,backend_setup_screen}.dart`,
`frontend/lib/widgets/rename_rule_sheet.dart`, `frontend/lib/{main.dart,services/backend_config.dart}`.
**Key architectural decisions:** `decisions.md`'s 2026-10-02 (income/credits/HYSA; rename rules) and 2026-10-04 (Uncategorized) entries — our own
wording rules run before Plaid's generic transfer label; HYSA moves are outside Net saved; a hidden line can never be found, so anything the app
can't place is shown; renames match the bank's original text so classification never depends on a display name.
**Known limits:** `FID BKG SVC` matches any Fidelity brokerage move; own-account non-Fidelity transfers count as income; contains-only matching;
per-month (not running) carry-over; Uncategorized re-kinding is per transaction. The Uncategorized tab, rename rules, HYSA tab and the first-launch fix
were all hand-tested on an Android phone. Full lists in `features/{income_credits_hysa,uncategorized_tab,rename_rules}.md`.

## v0.11.0 — 2026-10-06
**Features added:** Goals: buckets get a target amount and date, icon and colour, pace (ahead / on track / behind / past due / complete / no date), monthly amount needed, projected finish, complete/archive/restore and a balance history (`bucket_history`, an opening row for every bucket that already held money). Income sources (`income_sources`, `account_deposits`): several incomes per goal, a rule can name one, a recorded deposit names its income, and the 100% cap holds per income across all goals. The Ledger tab is the Dashboard with an Overview of 12 customizable widgets (one MoneyMan default layout, a private copy per member per ledger, Net worth with YTD). The Map tab is Routing: per-income splits, Fixes that apply at once with Undo, a Flow diagram. Home planner in the Money menu (Conventional/FHA/VA, First-time buyer, weekly Freddie Mac rate via FRED that the member can override, prefill from the ledger, saved scenarios). Budget snapshot, Budgets and Budget categories grouped under Budget in the menu. Settings shows the app and server version. Production image without a compiler (961 MB to 570 MB); a release ships only the prod APK.
**Key files changed:** `backend/alembic/versions/c7d8e9f0a1b2_*.py`, `backend/services/{goal,routing,bucket_history,dashboard,income_source,home,mortgage_rate}_service.py`, `backend/services/bucket_service.py`, `backend/api/{routing,dashboard,home,income_sources}.py`, `backend/models/{income_source,bucket_history,dashboard_layout,home_scenario}.py`, `backend/main.py` (`APP_VERSION`), `backend/Dockerfile`, `Jenkinsfile`, `frontend/lib/screens/{dashboard_overview,bucket_detail_screen,goal_editor_screen,routing_screen,home_planner_screen}.dart`, `frontend/lib/core/{mortgage_math,dashboard_layout,routing_rules,flow_layout,app_version}.dart`, `frontend/lib/widgets/{overview,goal,routing,home}/`.
**Key architectural decisions:** `decisions.md`'s four 2026-10-05 entries: goals are buckets with a target and incomes are an explicit entity routed when a deposit is recorded (so synced Plaid paychecks are not auto-routed); a Dashboard layout is a server-stored per-member copy of one default; the Home planner computes in the app and takes its rate from a cited weekly survey (invariant 15); the release version lives in three places that a test keeps equal. Invariants 13 (per-income 100% cap) and 14 (layouts and scenarios private per member).
**Known limits:** Routing runs only on hand-recorded deposits; its dollars are estimates from the last 3 months or a typical amount; pace is a straight line; the 20-year rate is a labelled midpoint; the planner needs outbound HTTPS to `fred.stlouisfed.org` or asks for a typed rate; selling a current home, "Safe to spend" and a ledger-activity widget are not built. Full lists in `features/{goals_income_routing,dashboard_overview,home_planner}.md`. Hand-tested on an Android emulator (411 and 360 dp) and a Samsung an Android phone with the prod release APK, which found and fixed nine defects (see `rejections.md`, 2026-10-05 and 2026-10-06 entries).

## v0.11.1 — 2026-11-22
**Features added:** Plaid connection health (error classification table, per-bank health state, backoff with jitter, `item/get` probe,
in-place repair via update-mode Link, re-link adopts old accounts and skips stored transactions, per-bank event timeline); S&P 500 / Dow /
Nasdaq Composite from FRED beside a contribution-adjusted (Modified Dietz) portfolio return; real error text when saving income sources,
goals, fixes and planner scenarios; proxy/firewall refusals reported as such.
**Key files changed:** `backend/core/plaid_errors.py`, `backend/api/market.py`, `backend/alembic/versions/d9e0f1a2b3c4_v0_11_1_plaid_connection_health.py`,
`backend/services/plaid_sync_service.py`, `frontend/lib/screens/` (Invest, bank cards, repair sheet), shared `errorText` helper.
**Key architectural decisions:** no webhooks (polling `item/get` instead); health state kept separate from legacy `status`; see `decisions.md`.
**Known limits:** never run against the Plaid sandbox; cursor disappears when deleting in bucket allocation % on a Samsung keyboard (not
reproduced); `test_restore_rejects_path_traversal_filename` fails on `dev` too (405 not 404) in the `mm-test` image.

## v0.12.0 — 2026-11-25
**Features added:** MoneyMap tab (donut of where money went, Month / Year to date / Year with a year picker, budget vs actual bars with a "covered" state, Budgets editor with a Not-in-any-budget list); shared expenses with repayment matching (one credit to many expenses and the reverse, suggestions never automatic); paycheck details on income sources; every total net of repayments; Budget moved out of the drawer and Settings into the tab.
**Key files changed:** `backend/services/{moneymap,repayment}_service.py`, `backend/api/{moneymap,repayments}.py`, `backend/models/expense_repayment.py`, `backend/alembic/versions/e1f2a3b4c5d6_v0_12_0_moneymap.py`, `backend/services/{budget_snapshot,budget,dashboard,expense,income_source}_service.py`, `frontend/lib/screens/money_map_screen.dart`, `frontend/lib/widgets/moneymap/`, `frontend/lib/widgets/shared_expense_section.dart`, `frontend/lib/core/{money_map,shell_nav,spend_total}.dart`.
**Key architectural decisions:** `decisions.md`'s 2026-11-25 entry: a hand-drawn donut with patterns, built on the budget snapshot so numbers agree; the member matches repayments, never the app; overall budget is the sum of the categories and unbudgeted spending counts against it.
**Known limits:** only one income source per income category may carry paycheck details; "Fronted for others" needs the member to say how much others owe; no PNG export or Dashboard strip; phone-tested on one device, not the web build or live Plaid sandbox. `features/money_map.md`.

## v0.12.1 — 2026-11-25
**Features added:** the MoneyMan logo (a four-slice ring, the MoneyMap donut): new Android launcher icons (adaptive, round and themed), web favicon (SVG and a sharp 32 px PNG), web app and Apple touch icons, the logo in the web top bar and on the sign-in and server-setup screens, and `branding/` with the SVG logos and the script that draws every icon.
**Key files changed:** `branding/make_icons.py`, `frontend/lib/widgets/moneyman_logo.dart`, `frontend/android/app/src/main/res/mipmap-*`, `frontend/web/{favicon.png,favicon.svg,index.html,icons/}`, `frontend/test/branding_test.dart`.
**Key architectural decisions:** one set of numbers draws every icon and the in-app mark; a test fails if the Python script and the Dart widget drift apart or an icon is the wrong size.
**Known limits:** no iOS icon set (the project has no iOS build yet); the lockup uses the app font, not a custom wordmark; no animated or splash-screen logo.

## v0.13.0 — 2026-11-29
**Features added:** readable transaction names (Plaid's own merchant name, else a local tidy-up; bank wording kept; a Readable names card to tidy existing history); per-account Synced / By hand switches in Settings -> Accounts & syncing with a review step on resume (replaces the ledger-wide Manual/Auto mode and the Expenses toggle); one Goals tab (Goals and Income flow) with donut charts replacing Buckets and Routing; Light, Dark and System theme with every colour a named, contrast-checked role.
**Key files changed:** `backend/core/readable_name.py`, `backend/services/{account_sync,name_tidy}_service.py`, `backend/services/plaid_sync_service.py` (`ingest_added`, paused accounts skipped), `backend/alembic/versions/f2a3b4c5d6e7_v0_13_0_account_sync.py`, `frontend/lib/core/{theme,theme_controller}.dart`, `frontend/lib/screens/{goals,accounts_sync}_screen.dart`, `frontend/lib/widgets/{donut_ring,appearance_card,tidy_names_card,resume_sync_sheet,theme_bridge}.dart`
**Key architectural decisions:** `decisions.md`'s three 2026-11-29 entries (readable names, per-account syncing, Goals tab + donut + theme palette).
**Known limits:** never run against the Plaid sandbox; cursor disappears when deleting in goal allocation % on a Samsung keyboard (never reproduced); see `features/{readable_names,account_sync,appearance_theme}.md`.

## v0.13.1 — 2026-11-30
**Features added:** Carefree fund (a monthly top-up minus expenses tagged Carefree, from creation until deleted; amount changes start next month; orange when below zero); in-app update from the member's own server (stage the APK into the backend image; sign-in and PIN kept)
**Key files changed:** `backend/{models/carefree.py,services/carefree_service.py,services/app_update_service.py,api/carefree.py,api/app_update.py}`, `backend/alembic/versions/b7c8d9e0f1a3_v0_13_1_carefree_fund.py`, `scripts/stage_app_update.py`, `frontend/lib/{widgets/carefree_card.dart,widgets/update_sheet.dart,services/app_updater.dart}`, `frontend/android/app/src/main/kotlin/com/taisamaa/moneyman/MainActivity.kt`
**Key architectural decisions:** `decisions.md`'s 2026-11-30 entry (computed balance; server-carried app because the repo is private).
**Known limits:** `features/{carefree_fund,in_app_update}.md`; releases must be built with the same signing key.

## v0.13.2 — 2026-11-30
**Features added:** the in-app updater checks an APK's package and signing key before handing it to Android and explains a refusal (found on a phone: Android refused a wrong-key APK but the app still said it was ready)
**Key files changed:** `frontend/android/app/src/main/kotlin/com/taisamaa/moneyman/MainActivity.kt` (`checkApk`), `frontend/lib/{services/app_updater.dart,widgets/update_sheet.dart}`
**Key architectural decisions:** none new; see `features/in_app_update.md` (R8, R9) for what was exercised on a phone.
**Known limits:** same as v0.13.1.

## v0.13.3 — 2026-12-01
**Features added:** MoneyMap donut = the budget's own categories + Trips + Unbudgeted + Left over (money in minus spent), no Taxes/Savings/Fronted/Planned; server time zone (`TZ`, `core/clock.py`, shown in Settings -> About); first run is connect -> sign in -> PIN -> biometric offer; splash screen; Carefree fund offered with no goals; several Carefree funds per ledger with an optional per-member limit; first-run polish (Checking label, MoneyMan name, add-account flow, FAB overlap)
**Key files changed:** `backend/{core/clock.py,services/moneymap_service.py}`, `docker-compose*.yml`, `.env.example`, `frontend/lib/{widgets/splash_screen.dart,screens/biometric_offer_screen.dart,widgets/app_lock.dart,widgets/server_clock_rows.dart,core/money_map.dart,widgets/moneymap/*}`, `frontend/android/app/src/main/res/{drawable*,values*}`
**Key architectural decisions:** `decisions.md` 2026-12-01 (donut) and 2026-12-02 (server clock and first-run order).
**Known limits:** see `docs/releases/v0.13.3.md`.

## v0.13.4 — 2026-12-03
**Features added:** retirement goals (`buckets.kind`, `bucket_account_links`, `retirement_service.py`) totalling linked accounts; MoneyMap Month stepper (`months` in the response); $0 legend rows for unspent budget categories; scheduler uses the server zone so a bad `TZ` can't stop start-up.
**Key files changed:** `backend/{services/retirement_service.py,services/bucket_service.py,services/moneymap_service.py,main.py,alembic/versions/d9e0f1a2b3c5_v0_13_4_retirement_bucket.py}`, `frontend/lib/screens/{goal_editor_screen,bucket_detail_screen,money_map_screen}.dart`.
**Key architectural decisions:** `decisions.md` 2026-12-03.
**Known limits:** see `docs/releases/v0.13.4.md` (keyboard redraw report not reproduced).

## v0.13.5 — 2026-12-03
**Features added:** fix for bank syncs failing with "unhashable type: 'CounterpartyType'"; security hardening (see `decisions.md` 2026-12-03): `PUBLIC_BASE_URL` for emailed links, other devices signed out on a password change, refresh-token theft detection, per-account sign-in lockout, one-use authenticator codes, server-enforced temporary-password change, password rules, upload cap, non-root container, plain-http warning in the app, optional release signing key.
**Key files changed:** `backend/{core/{readable_name,security,rate_limit,auth_deps,public_url,config}.py,services/{auth_service,password_reset_service,invite_service}.py,routers/auth_router.py,api/imports.py,docker-entrypoint.sh,Dockerfile,alembic/versions/e0f1a2b3c4d6_v0_13_5_security_hardening.py}`, `frontend/lib/{main.dart,services/{api_service,backend_config}.dart,widgets/backend_connect_panel.dart,screens/change_password_screen.dart}`, `frontend/android/app/build.gradle.kts`, `docker-compose*.yml`.
**Key architectural decisions:** `decisions.md` 2026-12-03 (hardening); invariants 18 and 19.
**Known limits:** see `docs/releases/v0.13.5.md`.

## v0.13.6 — 2026-12-03
**Features added:** "Ask bank to re-check" in a bank's three-dots menu (expense banks): asks Plaid to fetch from the bank now (`/transactions/refresh`), syncs at once and again ~60 s and ~180 s later. Found because a Capital One card synced "fine" with nothing new after Nov 30 while the bank's own app had newer posted charges.
**Key files changed:** `backend/{services/plaid_service.py (recheck_item, _follow_up_sync),routers/plaid_router.py,schemas/plaid_schema.py}`, `frontend/lib/{services/api_service.dart,widgets/bank/bank_card.dart,screens/settings_screen.dart,screens/expenses_screen.dart}`, `backend/{models/transaction.py,api/expenses.py,services/account_sync_service.py,alembic/versions/f1a2b3c4d5e7_v0_13_6_purchase_date.py}`.
**Also:** a bank-synced transaction shows the date of the purchase (Plaid `authorized_date`), with the posted date kept in `transactions.posted_date` (migration `f1a2b3c4d5e7`, which also clears expense-bank cursors once so stored dates get corrected).
**Key architectural decisions:** `decisions.md` 2026-12-03 ("Ask the bank to re-check", "A synced transaction's date is the purchase date").
**Known limits:** see `docs/releases/v0.13.6.md` (not run against real Plaid; Plaid fetches in the background so results arrive minutes later).

## v0.14.0 — 2026-12-03
**Features added:** spread an expense over N months from a start month (shares in budgets, MoneyMap, summary, lists; refunds shrink it in every month); Recurring & spread screen (recurring + spread = monthly cost, found/finished/next-up); Invest tab redesign: Savings (HYSA & cash | Investments), Sort accounts (tag an account or one position), Money flow (transfers matched by amount and date), Retirement (put in / converted / growth with typed anchors); app deletes older downloaded APKs on start; `scripts/test_world.sh` (simulated household on port 2224) and `scripts/testworld/seed_plaid_sandbox.py` (moved out of `backend/` in v0.14.1 because v0.14.0 shipped it inside the image).
**Key files changed:** `backend/{services/{spread_service,recurring_spread_service,invest_service,retirement_growth_service,transfer_service}.py,api/{spreads,invest}.py,models/{spread,invest}.py,alembic/versions/{a2b3c4d5e6f8_v0_14_0_spread,b3c4d5e6f7a9_v0_14_0_invest}.py}`, `scripts/testworld/seed_test_world.py`, `frontend/lib/{screens/{recurring_spread_screen,invest/*}.dart,widgets/spread_section.dart,core/spend_total.dart}`.
**Key architectural decisions:** `decisions.md` 2026-12-03 (v0.14.0 minor release) and 2026-12-03 (spread and Invest design).
**Known limits:** see `docs/releases/v0.14.0.md`: Stock comp not built; Invest verified against the simulated household, not real Plaid; Sandbox seeder never run.

## v0.15.0 — 2026-12-19
**Features added:** statement PDF reader (`backend/statement_reader/`, a standalone module) that finds columns, sections and amount direction from layout and checks itself against the statement's printed opening/closing balances; the import preview says whether a statement adds up and requires confirmation when it does not; combined statements are read per account; a passphrase-locked Plaid secret (`PLAID_SECRET_ENC`, `scripts/encrypt_plaid_secret.py`, admin unlock in the app); `MONEYMAN_PORT`; README and install guide rewritten to be followed from scratch (Compose and Portainer); navy look (carried from the unpublished v0.14.1, with its dev/prod separation and web fixes).
**Key files changed:** `backend/{statement_reader/*,services/expense_import_service.py,core/{secret_box,plaid_client,config}.py,services/plaid_credential_service.py,routers/ledger_router.py,api/settings.py,scripts/encrypt_plaid_secret.py,.dockerignore}`, `frontend/lib/{screens/{import_expenses_screen,admin_plaid_keys_screen,settings_screen}.dart,services/api_service.dart}`, `README.md`, `.env.example`, `docker-compose.prod.yml`, `docs/{INSTALLATION.md,releases/v0.15.0.md}`.
**Key architectural decisions:** `decisions.md` 2026-12-19 (locked Plaid secret; v0.15.0 scope).
**Known limits:** see `docs/releases/v0.15.0.md`: of 89 real sample statements 12 reconcile, 37 read but do not add up, 28 read with no balances to check, 12 read nothing; real Plaid Link after unlocking not run; Portainer not run live; APK still signed with the debug key.

## v0.16.0 — 2026-12-21
**Features added:** everything prepared as v0.15.0 (statement reader with balance check, passphrase-locked Plaid secret, README/install rewrite, navy look, dev/prod separation) plus **Add money to a Carefree fund from an income stream** (dollars or %, several funds can share a stream) and the Carefree fund as an expense of its own in the monthly budget (budget table, Money Map bar and slice, Net saved; tagged spending leaves its category).
**Key files changed:** `backend/{models/carefree.py,services/{carefree_service,budget_snapshot_service,budget_service,moneymap_service}.py,api/carefree.py,schemas/carefree.py,alembic/versions/d7e8f9a0b1c2_v0_16_0_carefree_additions.py}`, `frontend/lib/{widgets/{carefree_add_money,carefree_card}.dart,screens/{goals_screen,budget_snapshot_screen}.dart,services/api_service.dart}`, `features/carefree_fund.md`, `docs/{API.md,releases/v0.16.0.md}`.
**Key architectural decisions:** `decisions.md` 2026-12-21 (Add money and the Carefree budget line; v0.15.0 folded in).
**Known limits:** see `docs/releases/v0.16.0.md`.

## v0.16.1 — 2026-12-22
**Features added:** the backend image is published for linux/amd64 and linux/arm64 under one tag (Apple-silicon Macs, Snapdragon Windows PCs, Raspberry Pi run it natively); `docs/RUN_ON_A_LAPTOP.md`, a step-by-step guide to hosting MoneyMan on a Windows, macOS or Linux laptop/PC (install Docker, compose + `.env`, firewall, start at boot, keep awake, updates, backups, troubleshooting).
**Key files changed:** docs/RUN_ON_A_LAPTOP.md, README.md, scripts/build_release.sh, scripts/check_prod_image.sh, Jenkinsfile, CONTRIBUTING.md, docs/releases/v0.16.1.md
**Key architectural decisions:** two-platform image built with `--provenance=false --sbom=false` (no attestation entries); Jenkins' release stage never replaces a tag already in the registry; the image is pushed before the tag so Jenkins cannot overwrite it (see decisions.md 2026-12-22).

## v0.16.2 — 2026-12-22
**Features added:** Add money to a Carefree fund can take from an earlier month's income: a month stepper in the sheet, every income stream listed for the chosen month (with nothing left when it had no deposits), a percentage of that month's deposits; the addition is an expense in the budget of the month it was added.
**Key files changed:** backend/services/carefree_service.py, backend/models/carefree.py, alembic e8f9a0b1c2d3, frontend/lib/widgets/carefree_add_money.dart, features/carefree_fund.md, docs/API.md
**Key architectural decisions:** `carefree_additions.income_month` (NULL = `month`) separates the income's month from the budget month; earlier months' budgets never change (see decisions.md 2026-12-22).

## v0.16.3 — 2026-12-23
**Features added:** visual refresh, no behaviour change: IBM Plex Sans bundled in the app, raised selected states for tabs / segments / top-bar links, hairline pill chips, neutral notice cards, one card radius with a light-theme lift, split web sign-in on wide windows, compact web top bar under 900px, stat figures that shrink to fit.
**Key files changed:** frontend/lib/core/theme.dart, widgets/app_card.dart, app_notice.dart, app_badge.dart, screens/navigation_shell.dart, login_screen.dart, frontend/assets/fonts/*, docs/releases/v0.16.3.md
**Key architectural decisions:** the typeface is bundled as three static weights cut from Google's variable font; every component text style in `_build` carries `fontFamily`; tinted warning fills are blended over the surface instead of laid translucent over the page (see decisions.md 2026-12-23, including the cloud-review follow-ups).
**Known limits:** the web app still fetches CanvasKit, a fallback font and Plaid's script from outside CDNs on each load.

## v0.16.4 — 2026-12-23
**Features added:** the web app contacts only your server on a normal visit: renderer and fallback font bundled (`--no-web-resources-cdn`), the three missing symbols bundled, Plaid's script loaded only when linking a bank; README states the one remaining exception (fallback font for emoji / non-Latin names).
**Key files changed:** frontend/lib/services/plaid_script*.dart, frontend/web/index.html, frontend/pubspec.yaml, frontend/assets/fonts/NotoSansSymbols2-Subset.ttf, scripts/build_release.sh, Jenkinsfile, README.md, docs/releases/v0.16.4.md
**Key architectural decisions:** see decisions.md 2026-12-23 (web app contacts no outside server).

