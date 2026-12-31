# Agent Decision Log

<!-- Append one entry per non-trivial design decision. Never edit past entries — if a decision is
     later reversed, add a new entry that says so and explains why, rather than rewriting history. -->
<!-- Format:
## YYYY-MM-DD — <Feature/Decision Name>
**Approaches considered:** <brief list>
**Chosen:** <approach>
**Reason:** <one sentence — the rationale, not just the outcome>
-->

## 2026-08-16 — Nightly build failures on main — actually fixed via scoped PR (supersedes same-day disable decision below)
**Approaches considered:** (1) ship the full 35-commit dev→main release now; (2) a new branch off `main` containing only the CI-related fixes (already present on `dev`), PR'd into `main` directly; (3) leave the workflow disabled (see prior entry) until the real v0.1 release.
**Chosen:** (2) — branch `fix/nightly-ci-main` off `main`, cherry-picked the CI-only files from `dev` (`backend/requirements-dev.txt` +reportlab, `tests.yml` `--no-fatal-infos`, `nightly.yml`→`full-build.yml` rename+push-trigger, `pr-checks.yml` gate on main+dev, new `push-checks.yml`, `CONTRIBUTING.md`), opened as PR #3 into `main`. Re-enabled the "Nightly build" workflow (`gh workflow enable`) rather than leaving it disabled.
**Reason:** User explicitly did not want the workflow left disabled — wanted it actually fixed. A scoped PR into `main` (not a direct commit) satisfies `CONTRIBUTING.md`'s "nothing committed to main outside a PR" rule while keeping the 35-commit feature backlog (multi-user auth, Plaid) out of `main` until the deliberate v0.1 release the user described (MVP scope + production-quality dev/test first). All PR #3 checks (backend pytest, flutter analyze, backend Docker build) passed. Also closed stale PR #1 (`feature/ci-branching-workflow` → `dev`) in the same session — its 3 commits were already merged into `dev` via direct push, leaving the PR orphaned with merge conflicts; branch deleted.

## 2026-08-16 — Nightly build failures on main — superseded, see entry above
**Approaches considered:** (1) ship the full 35-commit dev→main release now to bring main current; (2) directly patch `nightly.yml`/`tests.yml`/`requirements-dev.txt` on main to fix the two bugs without shipping the backlog; (3) disable the stale "Nightly build" workflow (GitHub Actions workflow-disable, not a commit) until the real v0.1 release ships.
**Chosen:** (3) — disabled via `gh workflow disable "Nightly build"`.
**Reason:** `main` (the default branch, where scheduled crons actually run from) is 35 commits behind `dev` — including multi-user auth and Plaid integration — and the user wants MVP planning + production-level dev/test quality before the first real v0.1 release, not an ad-hoc release triggered by a CI annoyance. `main`'s `nightly.yml` was failing on two bugs (`reportlab` missing from `requirements-dev.txt`, `flutter analyze` missing `--no-fatal-infos`) that are already fixed on `dev` — the workflow itself is superseded there by `full-build.yml`'s own nightly cron. Option (2) would have meant committing directly to `main`, which the project's own `CONTRIBUTING.md` branching model forbids outside a dev→main release PR. Re-enable is a one-command reversal (`gh workflow enable "Nightly build"`) whenever dev ships to main for real.
**Reversed same day:** user asked for the workflow to actually be fixed, not left disabled — see entry above.

## 2026-08-16 — Split ~85 pending working-tree files into 6 dependency-ordered feature branches
**Approaches considered:** (1) one branch for everything; (2) split by feature into separate `feature/<name>` branches per `CONTRIBUTING.md`'s "one branch per feature" rule, sequenced by real dependency (Alembic migration chain, UI-kit widget imports).
**Chosen:** (2). Discovered 6 coherent features in the pending diff (only 5 were anticipated up front): `ui-component-kit`, `category-ignored-totals`, `android-dev-prod-flavors` (tier 0, independent — merged first, PRs #4/#5/#6), then `net-worth-history`, `plaid-credential-fallback`, `user-invites` (tier 1/2, branched from `dev` only after tier 0 merged, since they import UI-kit widgets and, for invites, the ignored-category Alembic migration — PRs #7/#8/#9). All 6 merged with full backend pytest + `flutter analyze` passing on every branch.
**Reason:** `CONTRIBUTING.md` requires one branch per feature; the working tree (from an earlier rsync) had ~85 files with several genuinely independent features entangled together. Comparing the working tree against `origin/dev` (not local `dev`, which was 2 commits stale) was necessary to get an accurate diff — an early keyword sweep against local `dev` produced false positives. Several files needed real hunk-level surgery, not just whole-file attribution, because they mixed concerns: `api_service.dart` and `auth_router.py` each got clean split (invites vs. net-worth / invites vs. plaid-fallback); `AndroidManifest.xml`/`Info.plist` split (flavor label vs. invite deep-link scheme). Two real bugs were caught and fixed as part of this: (a) `test_multi_user_migration.py` needed updating for the intentional new "Ignored" category row the ignored-totals migration backfills — not a migration bug; (b) `user-invites` branch was initially missing `auth_service.py`'s `_issue_tokens`→`issue_tokens` rename, causing 4 test failures, found by actually running the test suite per branch before opening each PR rather than trusting the file split alone.
**How to apply:** When more large uncommitted/pending work shows up in this repo's working tree again, diff against `origin/dev` (not local `dev`) first, and verify every branch's full test suite + `flutter analyze` passes before opening its PR — don't trust keyword-based file attribution alone for files that plausibly serve more than one feature.

## 2026-08-28 — Trip Expense Tracker implemented (backlog item shipped)
**Approaches considered:** (1) tag transactions to a trip only via a one-time backfill scan when the trip is created; (2) also hook the ongoing auto-association into all three transaction-write paths (manual entry, statement import, Plaid sync) so new transactions land in an active trip the moment they're created; (3) build the "auto-detect flight/train/car-rental booking" half as a background job that writes a prompt/notification row; (4) compute the booking-detection hint lazily per-transaction in the API response, no new table/job.
**Chosen:** (2) for association — `services/trip_service.find_active_trip_for` is called from `expense_service.create_manual_transaction`, `expense_import_service.import_expenses`, and `plaid_sync_service.sync_item`, in addition to a bulk backfill UPDATE on trip create/widen. (4) for detection — `core/trip_detection.detect_booking` (MCC ranges for airlines/car-rental, regex fallback for carriers Plaid doesn't tag with MCC) is called from `api/expenses.py`'s transaction-dict builder only when `trip_id is None`, surfaced to the frontend as a `booking_hint` field with no backend state at all.
**Reason:** The user was traveling the same day this was built and needed transactions from that trip (via Plaid sync while away) to actually land in the trip automatically — a create-time-only backfill wouldn't help with future spend. A lazy per-response hint avoids a background job/notification table for a feature that's fundamentally "look at what's already being fetched anyway."
**Known limitations (by design, not bugs):** narrowing a trip's date range or account scope does NOT auto-untag previously-matched transactions (same asymmetry as bucket allocations elsewhere in this codebase) — user removes them via `PATCH /api/expenses/transactions/{id}` (`clear_trip: true`). Overlapping trips sharing an account/date tie-break to the most-recently-created trip (`ORDER BY created_at DESC, id DESC` — `created_at`'s SQLite default is only second-resolution, `id` breaks same-second ties). Booking detection is MCC/merchant-regex only, no ML — deliberately narrow (flight/train/car_rental only, no lodging) to avoid false positives on a one-shot prompt.

## 2026-08-28 — Manual trip tagging added to the transaction-edit sheet (no new endpoint)
**Approaches considered:** (1) a brand-new "tag transaction to trip" endpoint separate from category editing; (2) reuse the existing `PATCH /api/expenses/transactions/{id}` (already supports `trip_id`/`clear_trip` from the initial Trip Tracker build) and just surface a trip picker in the frontend's existing category-correction bottom sheet (`_CategorySheet` in `expenses_screen.dart`).
**Chosen:** (2) — no backend change beyond adding `trip_name` to the transaction dict (`api/expenses.py`, via a new `TransactionModel.trip` relationship) so the sheet and the transaction-list row can show the tag by name without a second round trip. The sheet now has an independent "TAG A TRIP (OPTIONAL)" chip row (None + each trip) alongside the existing category chips — picking a trip does not touch `category_id`, and vice versa.
**Reason:** The user asked for exactly the case `update_transaction`'s `trip_id`/`clear_trip` fields were already built for (auto-detection missing a booking, or a booking made months ahead of the trip's own date range) — the backend had zero date/account restriction on a manual trip assignment already, only the UI to reach it was missing. Building a parallel endpoint would have duplicated validation (`trip_id` must belong to the user) for no benefit.

## 2026-09-12 — Trip location-based auto-tagging + lodging/Airbnb booking detection
**Approaches considered:** (1) geocode transaction merchant addresses against the trip's location for a real distance-based match; (2) a lightweight text-match heuristic — no geocoding, tokenize the trip's free-text `location` field and check it against whatever location signal a transaction has; (3) leave location purely cosmetic (as it already was) and only extend booking detection to lodging.
**Chosen:** (2) for matching + extended detection. `services/trip_service._location_matches` tokenizes `trip.location` on commas/whitespace (dropping tokens under 3 chars) and checks for any token inside a haystack of `location_city + location_region + description` (all lowercased) — e.g. trip location "Tokyo, Japan" now matches a transaction description of "TOKYO STATION KIOSK" via the "tokyo" token, which a literal full-string substring match would have missed. `find_active_trip_for` tries the existing account+date rule first (unchanged priority/behavior), then falls back to this location+date rule — deliberately **account-agnostic** (matches on ANY of the user's accounts, not just the trip's own scoped ones), since the point is catching spend incurred while traveling regardless of which card was used. A new `_backfill_by_location` (Python-side sweep, not a single SQL UPDATE, since the match is fuzzy text) runs alongside the existing `_backfill` on both `create_trip` and `update_trip`, so setting/changing a trip's location retroactively sweeps for matches too — same widen-only asymmetry as the existing account/date backfill (narrowing or clearing location never auto-untags). Two new nullable columns, `transactions.location_city`/`location_region` (migration `d8e9f0a1b2c3`), populated only for `source='plaid'` from Plaid's own transaction `location` object — manual entries and statement imports have no structured location, so they rely solely on the description-text fallback. `core/trip_detection.py` (the separate "create a trip from this?" prompt classifier) gained a `"lodging"` category — MCC range 3501-3999 (individual hotel chains) + MCC 7011 (generic hotels/motels/resorts) + a merchant regex for Airbnb/VRBO/Booking.com/Expedia/major hotel chains — its docstring previously said lodging was explicitly out of scope ("too many false positives"); this reverses that now that the feature's own spec calls for it.
**Reason:** Per the user's own feature spec: "Once the trip location is set, the app shall auto categorize the expenses happening at the location of the trip" and "autodetect a trip based on a airline ticket or rental car payment or a hotel/airbnb booking." Real geocoding (option 1) would need a third-party API/key and lat-lon data this app doesn't collect anywhere — far out of proportion to a self-hosted personal finance app's needs. The text-heuristic approach is explicitly documented as approximate (a common city name can false-positive against an unrelated transaction) rather than silently pretending to be precise.
**Known limitations (by design, not bugs):** location matching is text-only, no geocoding — false positives are possible for common city names; narrowing/clearing a trip's location does not auto-untag previously-matched transactions (same asymmetry as the pre-existing account/date backfill, see the trip-tracking entry above); manual/imported transactions can only match via description-text since they have no structured location data at all.

## 2026-09-13 — Ship a web build instead of desktop/iOS; fully retire the separate admin panel
**Approaches considered (web):** (1) a separate branded web deployment/entry point; (2) build `frontend/lib/main.dart` itself for web (`flutter build web`) and serve it from the same backend at `/`, reusing every screen as-is. **Approaches considered (admin):** (1) keep `/admin` as a second Flutter-web build (`main_admin.dart`) alongside the new "real" web app; (2) delete the separate admin build entirely and reach the exact same admin screens (`AdminUserManagementScreen`, `AdminOpsScreen`) from a new tile in `settings_screen.dart`'s existing `is_admin` section, on every platform.
**Chosen:** (2) for both, per explicit user direction (replacing the MVP checklist's old "Discover-bank PDF parsing" item) modeled on how Immich folds admin into the regular account. `backend/main.py` mounts `backend/web_app/` (the `flutter build web -t lib/main.dart` output) at `/`, registered after every `/api/*` route and the `/invite/{token}` page so it only ever catches what nothing else matched; `full-build.yml` gained a `web-build` job that bakes this into every published Docker image automatically (no manual copy step, unlike the old admin panel's build process). `main_admin.dart` and `admin_home_screen.dart` were deleted outright — `AdminUserManagementScreen`/`AdminOpsScreen` had zero dependency on that shell already (plain `Scaffold` routes) and just needed a mobile-reachable push site, which `settings_screen.dart` already had a pattern for (the existing "Manage users" tile).
**Reason:** The user's own words: "Instead of building a desktop app for linux/windows and IOS, I want to build an web app that I can ship with MVP" and "Instead of a separate admin panel, I want the admin panel integrated into the admin's user account (study immich and how they implement this)." The backend's auth was already web-safe with no code changes needed (bearer JWT, no cookies, `allow_origins=["*"]`/`allow_credentials=False`), and admin auth was already just "any user with `is_admin=true`" — nothing admin-specific to reconcile between a web build and the existing mobile app.
**Verified end-to-end** on a real `flutter build web` served from a local backend and loaded in an on-device Chrome browser (not just `flutter analyze`/unit tests): login → PIN setup → dashboard → Settings, both "Manage users" and "Instance" (`AdminOpsScreen`) tiles work fully as an admin; a freshly created non-admin user sees no "Administration" section at all; `GET /admin` 404s; the existing 768px `NavigationRail` breakpoint in `navigation_shell.dart` correctly activates in landscape with no overflow. `plaid_flutter` 5.1.1's own `pubspec.yaml` confirms real web platform support (not just mobile) via a `flutter_web_plugins`-based implementation that loads Plaid's hosted Link JS SDK — added the required `<script src="https://cdn.plaid.com/link/v2/stable/link-initialize.js">` tag to `frontend/web/index.html` rather than gating Plaid behind `kIsWeb`, since no fallback/hiding was actually needed.
**Known limitations (by design, not bugs):** file-picker code paths (`import_positions_screen.dart` etc.) were verified web-safe by inspection (`withData: true` + `.bytes`, no native file paths) rather than by completing a real file upload through the browser during this session.

## 2026-09-14 — PR #31 scope — one PR with 6 commits instead of 5 separate PRs
**Approaches considered:** (1) the originally-planned 5 separate feature branches/PRs (change
password, forced gate, web-skip-PIN, web top bar, trips picker), each independently reviewed and
merged in sequence; (2) one branch/PR covering all 5 features plus the 2 bugs found while building
them, as 7 (later consolidated to 6) logically-separated commits.
**Chosen:** (2).
**Reason:** In practice the features shared files in ways that made clean separation artificial —
`api_service.dart` was touched by both the retry-loop fix and the trips picker's new client
method; `login_screen.dart`'s forced-gate wiring only makes sense read alongside the change-
password screen it pushes. On-device verification was also done as one continuous pass across all
5 features rather than gated per-feature, so there was no natural "feature 1 fully verified and
mergeable" checkpoint before feature 2 began. Kept the commits themselves cleanly separated (one
feature or fix per commit, `git add -p` used to split files touched by two unrelated changes) so
the PR is still reviewable piece-by-piece even though it isn't split into separate PRs. Flagged
this deviation explicitly in the PR description rather than silently diverging from the plan the
user approved.

## 2026-09-14 — Trips add-transaction picker — bulk-tag via looped PATCH, not a new bulk endpoint
**Approaches considered:** (1) loop the existing `PATCH /api/expenses/transactions/{id}`
(`trip_id`) once per selected transaction from the frontend — zero new backend work, reuses an
already-tested endpoint; (2) a new `POST /api/trips/{id}/transactions` bulk endpoint taking a list
of transaction ids — one round-trip, one DB transaction, but new backend surface area.
**Chosen:** (1).
**Reason:** The existing per-transaction endpoint is already proven and tested; a real trip's
candidate-selection count is small in practice (the design mockup's own example data was 4 items,
and the on-device QA pass tagged 1), so N sequential round-trips is a real but minor cost, not a
correctness or usability problem. Revisit toward (2) only if real usage shows trips commonly get
many transactions added in one picker session.

## 2026-09-14 — Master expense_mode toggle (manual vs. Plaid) — real backend enforcement, not a display flag
**Approaches considered:** (1) keep `plaid_display_enabled` as-is (a pure display preference,
softened by `&& plaidIds.isNotEmpty`) and only improve its UI prominence/wiring; (2) promote it to
an authoritative `expense_mode` ("manual"/"plaid") setting with real backend enforcement at every
write path (account creation, manual transaction entry, statement import, trip account selection),
not just a client-side filter.
**Chosen:** (2), replacing `plaid_display_enabled` outright (renamed key, same `app_settings` KV
store, no schema change) rather than layering a second toggle on top.
**Reason:** The user's spec was explicit that this is a *mode*, not a display preference — "the
app shall have a master toggle," "shall not allow the user to upload any import statements" (in
Plaid mode), "manually adding credit cards shall be disabled." A display-only toggle can't satisfy
"shall not allow" — that requires the backend to actually reject the write, which the old design
never did anywhere. Scope calls made without re-confirming with the user (documented in the
approved plan, `~/.claude/plans/rustling-stirring-ember.md`, since superseded/deleted post-merge):
non-investment-type gating applies to all 4 manual account types, not literally just "Credit
Card" (Plaid can link any of them); Trips becomes mode-aware (account picker matches current mode)
rather than staying permanently manual-only, since the old permanent Plaid-exclusion was a gap
(Plaid-only users couldn't use Trips at all) not a deliberate feature; switching modes never
deletes data, only changes what's shown/allowed; "only allow connection when Plaid is established"
is two stacked gates — mode must be Automated AND a live `create_link_token` check
(`GET /api/plaid/connection-status`) must pass, with the specific error shown inline rather than
only after a failed Link attempt.
**Verified end-to-end on-device** (isolated QA backend, fresh DB) against the actual live Plaid
sandbox API (not mocked): switching to Automated with no credentials shows "not configured";
adding intentionally-invalid per-user sandbox credentials surfaces the real Plaid `INVALID_FIELD`
error inline; "Connect a bank" is hidden until mode=Automated AND credentials are configured (a
live-unreachable-but-configured state still shows the button, per design — the live check is a
separate warning banner, not an additional gate on the button itself); the 4 non-investment
account types are visually disabled in Plaid mode with the default selection falling back to the
first investment type, and creating an investment account (401k) succeeds despite being in Plaid
mode, confirming investment accounts are completely unaffected by the toggle; the Expenses tab's
new empty state ("No bank connected yet") and its "Change in Settings" link (now a real
navigation, not dead text) both work; the Trips account picker correctly filters to zero available
accounts when in Plaid mode with no Plaid accounts linked (rather than wrongly offering the
existing manual/investment account). A small Alembic migration (`c4d5e6f7a8b9`) backfills
`expense_mode` from the old `plaid_display_enabled` value for existing per-user rows.
**Known limitations (by design, not bugs):** the connection-status error surfaces Plaid's raw JSON
error body rather than a prettified message — functionally correct (shows the real cause) but not
polished copy; not fixed this pass since it matches the pre-existing error-surfacing pattern
elsewhere in the app.

## 2026-09-19 — Shared multi-user account access — reverses part of the earlier per-user-isolation design

**Approaches considered (sharing scope):** (1) everything instance-wide shared, admin/regular
becomes pure permissions (no data-ownership boundary); (2) only Plaid-linked accounts/transactions
shareable, manual data stays strictly per-user as today; (3) per-account sharing, fully
configurable — every account (manual or Plaid) independently markable private or shared with
specific other users via a many-to-many junction table, defaulting to private-to-creator. **User
explicitly chose (3)** when asked directly, along with "auto-migrate existing accounts to shared
on upgrade" and "admin/regular stays user/instance-management only, no finer per-account admin
override" — both also asked and answered explicitly.
**Chosen:** (3), implemented as a new `account_access` junction table (`AccountAccessModel`) —
`AccountModel.user_id` keeps its column but its meaning becomes "creator" (audit only), no longer
the access check. New helper module `services/account_access_service.py`
(`get_accessible_account_ids`/`require_account_access`/`share_account`/`unshare_account`/
`list_account_access`) is the one thing nearly every other service now calls instead of
`AccountModel.user_id == user_id`. New accounts (manual, via `account_service.create_account`, or
Plaid, via `plaid_service.commit_accounts`) get exactly one access row — their creator's — at
creation time; sharing beyond that is always an explicit follow-up action via
`POST/DELETE /api/accounts/{id}/access`, never automatic. A user with access has full read/write
on the account's data — no finer per-user permission, matching the third clarifying answer above.
**Reason:** The user's own words: "two people in one household can see the same accounts and same data...a
single Plaid account or transactions associated with that account can be connected to single or
multiple users." Confirmed by research (three parallel Explore agents over
`account_service.py`/`expense_service.py`/`trip_service.py`/`bucket_service.py`/
`investment_service.py`/`plaid_service.py`) that every one of those tables was previously
NOT NULL `user_id`-owned with no sharing mechanism at all — this is a deliberate, explicit reversal
of that earlier isolation model (see the multi-user-auth entries above), not an oversight.
**Scope calls made without a further round-trip to the user** (each documented here so the
reasoning is inspectable, not asked individually to avoid over-asking on top of the 3 questions
already answered): (a) **access-gated (shared once granted): accounts, transactions, balance
history, investment holdings/lots, and trips** — all either an account directly or something that
exists only in reference to a specific set of accounts, so sharing the account has to mean sharing
these too or the experience breaks visibly (e.g. `trip_id` set on a shared transaction that the
other user's `GET /api/trips/{id}` would 404 on if trips stayed creator-only — `list_trips`/
`_require_trip` widened to "requester has access to every one of the trip's accounts", not just
"trip.user_id == me"; `find_active_trip_for`'s account-scoped rule dropped its `user_id` filter
entirely so a transaction either shared user enters still auto-associates). (b) **categories,
category rules, and buckets-as-an-entity stay per-creator, unaffected** — categories aren't
account-scoped at all today (a user-wide taxonomy seeded once at account-creation time), so
sharing them would mean deduping and repointing every `category_id` FK across two users' sets, a
real data migration with its own risk the user's ask didn't specifically call for; buckets are a
personal money-routing plan, not something needing the "identical view for both spouses" guarantee
transactions/balances do. Buckets' *account references* (`bucket_service._require_account_by_name`
and the 100%-allocation/earmark cap checks) DO become access-based and account-wide (not
user-scoped) — otherwise two users could each independently think they have "up to 100%" of a
shared account's deposits available to route, jointly overcommitting it; this is a correctness fix
enabled by sharing, not a widening of bucket visibility itself. (c) Plaid Items (the actual bank
login/access-token) stay owned by whoever ran the Link flow — only the *resulting accounts* become
shareable; the linking user keeps managing sync/disconnect, other shared users just see the
resulting data (background sync isn't tied to any logged-in session either way).
**Known limitation, explicitly flagged (not fixed this pass):** a transaction on a shared account
recategorized by a non-owning user points to *their own* private category — the other user's
category list won't resolve it by id (shows as effectively uncategorized to them), and the same
per-user category boundary means the "excluded from totals" Ignored-category exclusion in
`get_summary` only recognizes whichever user's own Ignored category was used. A real fix would
require the category-taxonomy unification scoped out in (b) above.
**Migration** (`e5f6a7b8c9d1`): creates `account_access`, then one SQLite-native cross-join
`INSERT OR IGNORE INTO account_access SELECT a.id, u.id, ... FROM accounts a, users u` —
deliberately grants every existing user access to every existing account, a one-time "make what I
already have visible to everyone already on this server" step; nothing going forward auto-shares.
Verified via a downgrade/upgrade cycle against seeded 2-user/1-account data.
**Separately, in the same release:** hardened the expense_mode toggle so "Automated" is genuinely
unselectable (not just erroring after a doomed tap) until a live Plaid connection-status check
passes — `set_expense_mode` gained a cheap presence-check gate server-side (defense-in-depth, no
live API call on every toggle flip) and `settings_screen.dart`'s `_ExpenseModeSection` now fetches
connection-status unconditionally on load and disables the Automated segment until `_connected ==
true`. Verified live end-to-end on-device: with genuinely bad per-user sandbox credentials, the
connection-status check hit real Plaid sandbox and surfaced its actual `INVALID_FIELD` rejection,
correctly keeping Automated locked (proving this isn't just checking "credentials present").
**Verified end-to-end**, both automated (`tests/test_account_access.py` — 11 new tests covering
share/unshare/list, the last-access-removal 400 guard, and per-entity-type 404-before/200-after
proof for transactions/balance-history/holdings/trips; `tests/test_multi_user_isolation.py`'s
existing 7 assertions re-run unchanged and still pass, confirming the *default* no-sharing behavior
is byte-for-byte unchanged) and on-device (created an account as one user, confirmed a second real
user got 404s everywhere, shared it via the new "Manage access" screen reached from the account's
Graph & analysis app bar, confirmed the second user's `GET /api/accounts` now includes it, then
unshared and confirmed they lost access again — via a live two-user QA backend, not mocks).

## 2026-09-19 — Plaid investment accounts (holdings sync), 730-day history, sync hardening
**Decision:** (a) A Plaid account of type `investment`/`brokerage` becomes a real investment
account (`is_investment=True`, `plaid_account_id` set) — deliberately NOT `is_plaid_linked`, which
means "expense-only, invisible to net worth". New `AccountModel.is_plaid_synced` (= has a
`plaid_account_id`) is the "Plaid owns this" flag that gates read-only behaviour for both kinds.
(b) Holdings are a per-sync **snapshot** upserted by (account, ticker) via `/investments/holdings/get`
(`services/plaid_investment_sync_service.py`); positions valued at Plaid's `institution_price`
(stored as `manual_price`, used ahead of the quote API for synced accounts so totals match the
brokerage). Real `tax_lots` become dated lots when they sum to the position, else one lot from
`cost_basis` (or market price = zero gain when the institution reports none, common for 401k funds).
Investment *transactions* are intentionally not synced — Plaid only exposes ~2 years of them, so
reconstructing basis from them would be wrong for older positions. (c) All hand-edit paths on a
synced account 400 (they'd be silently overwritten next sync). (d) Link tokens request
`days_requested=730` (Plaid's max) + `required_if_supported_products=[investments]`, with a
transactions-only fallback so an un-enabled Investments product can never break bank linking;
already-linked banks get investments via Link **update mode** (`?item_id=`), which reuses the Item
(no extra connection burned). (e) Investments status lives on the Item as `investments_status`, separate
from `status`, and the holdings sync is wrapped so it can never fail the (already committed)
transaction sync. (f) Hardening: scheduler now retries `error` items (it used to skip them forever
— one blip permanently stopped a bank), fresh DB session per Item, restart-from-original-cursor on
`TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION` (bounded), 10s/120s timeouts on every Plaid call
(SDK default is none), SQLite busy timeout 30s. (g) Visible "Delete transaction" on the Expenses
edit sheet (deletion of a synced row already excluded it from future syncs).
**Why:** User linked Fidelity and wanted its 401k/brokerage in the Invest tab, full history, and a
backend that can't be broken by a bad sync.
**Known limits, stated plainly:** Plaid caps history at 730 days, so nothing before ~Sept 2024 can
come from Plaid (older data needs statement import); the window is fixed at first link, so banks
linked before this change keep their original (default 90-day) window unless re-linked. Not
verified against live Plaid (no credentials this session) — covered by mocked-SDK tests only.

## 2026-09-20 — v0.6: independent expense/investment Manual-Auto switches, item purpose, HYSA carve-out
**Decision:** (a) Two independent per-user switches — `expense_mode` (existing) and new `investment_mode`
— live on the Expenses and Invest tabs (not Settings); all four combinations work, and while a switch is
Auto nothing can be added by hand (manual transactions/holdings/imports/accounts rejected server-side).
(b) Each Plaid Item has a `purpose` (`expenses` | `investments`) chosen when connecting from one of two
Settings sections; it selects the Plaid product (Transactions w/ 730 days vs Investments), what sync runs
(investments Items never call `/transactions/sync`), and which account types are offered. Existing
Items backfilled: any Item owning an investment account → `investments`. (c) Ledger/net-worth scoping is
one rule in `services/account_scope_service.py`, exposed as `ledger_visible` and reused by net-worth
history: synced checking/savings follow expense_mode, synced brokerage + HYSA follow investment_mode,
manual investments follow investment_mode, manual cash always shows, synced credit cards never count.
`is_plaid_linked` keeps meaning "expense source" so Expenses scoping is untouched.
(d) Taxable-brokerage cash sweep (SPAXX/FDRXX/FZFXX/FZDXX/FCASH) is carved out into a synthetic read-only
"<Institution> HYSA" account (`plaid_account_id = "<parent>:cash"`), removed from the parent's holdings and
balance (parent = Plaid total − HYSA). Only `brokerage` subtype: IRA/401k cash must stay in the account.
(e) Auto-mode Invest drops price-YTD, short/long-term and by-year (need per-lot purchase dates Plaid doesn't
send) in favour of what Plaid can supply: value, cost basis/gain (where reported; `plaid_no_basis` lots are
flagged, not shown as +$0), allocation by security type, dividends/interest and net contributions from
`investment_transactions` (separate table — must never feed Expenses totals). HYSA activity = sweep-fund
buys/sells only (dividends omitted: Plaid also reports the reinvestment as a buy → would double count).
**Why:** User runs Chase/Capital One for expenses and Fidelity for investments and wanted the two to be
independently switchable, checking in the Ledger, SPAXX treated as their HYSA, and metrics that are real.
**Known limits / unverified:** not run against live Plaid (mocked SDK only); investment-transaction
classification (dividend/contribution subtypes) is from Plaid's documented enum, unverified on Fidelity data;
a manual cash account duplicating a synced one is still counted (manual cash always shows) — user deletes it.

## 2026-09-20 — Plaid's own categories as a categorization tier
**Approaches considered:** (a) add an ML/NLP library to categorize descriptions locally; (b) map Plaid's
`personal_finance_category` (already fetched, previously used only to detect transfers) onto the app's own
categories; (c) leave it to the 5 seeded merchant rules.
**Chosen:** (b) — new tier between rules and MCC in `core/categorize.py`, mapping in `core/plaid_categories.py`.
Rules (incl. every user correction) still win; only confident matches are assigned (rides/parking/bank fees stay
Uncategorized rather than mis-filed); categories resolved by name per user, so a renamed/deleted one is skipped.
Existing uncategorized rows are filled on re-sync and via a per-bank "Re-categorize" action (cursor reset +
normal dedup) that never overwrites an existing category and never resurrects deleted transactions.
**Reason:** No categorization library ever existed in this app; Plaid already classifies every transaction, so using
it needs no new dependency and no guessing, whereas ~340 synced transactions were Uncategorized outside 5 merchants.

## 2026-09-20 — Trip "Add transactions" picker: ±3-day window, search across all dates, expandable weeks
**Chosen:** `GET /api/trips/{id}/candidate-transactions` takes optional `start`/`end`/`search`. Default window is
the trip's dates ±3 days; `start`/`end` widen it; `search` (description or category, LIKE wildcards escaped) ignores
the window unless one is given explicitly — a flight/hotel is often booked 1–2 months before the trip. Still
scoped to the trip's own cards and untagged transactions only. The picker keeps "A week earlier / A week later"
buttons that extend the window from its current edges (repeatable) and keeps ticks across searches/widening.
Response stays a plain list (backward compatible); window arithmetic in the client is done in UTC (local-time
Duration math is off by a day across DST changes).
**Reason:** The old picker showed only the exact trip dates, so pre-booked flights/hotels and late-posting charges
could not be found or added.

## 2026-09-20 — Card name on transactions, per-card filter on Expenses and the trip picker, "use account balance" bucket seed
**Chosen:** (a) Every transaction payload carries `account_name`; shown beside the category on Expenses rows, search
results and trip detail (trip picker already did). (b) Expenses gets include/exclude chips per card/account in the
current mode's scope; stored as the EXCLUDED set per mode in local storage (a newly connected card is included by
default), applied to the summary, hero, breakdown and list together, and the last included card can't be dropped.
The trip picker gets the same chips over the trip's own cards via `account_ids` on the candidate endpoint, which can
only narrow (ids not on the trip are ignored). (c) Create-bucket starting balance gets a "Use account balance"
button that fills the balance — or, when other buckets already earmark part of it, the still-unearmarked remainder
(the exact maximum the server accepts), with a note saying why it's less.
**Reason:** User mixes several cards, wants to see/limit spending per card, and finds retyping a 401k balance for a
100% retirement bucket tedious.

## 2026-09-20 — Plaid categories are mapped to the USER's categories (per-user map), not matched by name
**Approaches considered:** (a) keep matching Plaid categories to categories by starter *name*; (b) auto-create a
starter set for users who lack it; (c) let the user map each Plaid category to one of their own categories once.
**Chosen:** (c) — `plaid_category_map` (per user, kind, Plaid key → category), an Auto-categorize screen (Expenses banner)
listing the Plaid categories found with counts/sample merchants and a dropdown of the user's categories (or create /
skip), and Plaid's category stored on each transaction (`plaid_category_primary/detailed`) so it can be remapped without
re-fetching. Lookup order: merchant rules (incl. corrections) → user map (detailed, then primary) → built-in name
defaults → MCC. Applies only to uncategorized transactions; all-or-nothing.
**Reason:** A real user's categories were entirely custom-named ("Outside Food", "Doordash Food", "Gas"…), so name-based
defaults matched nothing and ~940 of ~1,150 synced transactions stayed Uncategorized. (b) would create categories the
user never asked for.

## 2026-09-22 — Auto-categorize splits delivery-platform orders out of Plaid's "restaurant" bucket
**Approaches considered:** (a) leave delivery orders inside the generic Plaid-category group; (b) split any
transaction matching a known delivery-platform merchant family (core.categorize.DELIVERY_FAMILIES) into its own
group in the Auto-categorize screen, keyed `family:<key>` instead of a Plaid detailed code.
**Chosen:** (b). Plaid classifies a DoorDash order the same as a sit-down restaurant
(FOOD_AND_DRINK_RESTAURANT), so a user with separate categories for the two (this app's own real case: "Doordash
Food" vs "Outside Food") couldn't route them differently from the Plaid-category tier alone. The family split is
matched on merchant text, so it also catches rows synced before Plaid's category was stored. Choosing a category
for a family group creates a real `CategoryRuleModel` (the same mechanism a manual correction's `learn_from_
correction` uses — the two share one rule, whichever ran last wins, no duplicates), so it also wins on every future
sync, not just a plaid_category_map entry (which can't discriminate within one Plaid code). Suggestion matching is
slightly looser for family groups than the Plaid-category tier (substring match on the platform name, e.g.
"doordash" in "Doordash Food") since the platform name is usually literally in the category name a user picked.
**Reason:** Real user data: DoorDash/Grubhub orders stayed lumped with sit-down restaurants after mapping
FOOD_AND_DRINK_RESTAURANT once, requiring per-transaction correction the delivery-family rule mechanism already
existed to avoid (see the 2026-09-20 rejections.md entry this builds on).

## 2026-09-22 — Recurring-charge detection: pure read, amount+interval consistency, lapsed cutoff
**Chosen:** Group a user's own transactions (last 400 days) by `(merchant_normalized, kind)` — the same key
`core.categorize` already computes — and call a group recurring when it has ≥2 occurrences whose amounts are
within 15% (or $2, whichever is larger) of each other AND whose gaps land in a recognized bracket
(weekly/biweekly/monthly/quarterly/yearly) with gap-to-gap spread ≤ 35% of the average gap. A group whose last
occurrence is more than 2.5× its own interval overdue is treated as lapsed and excluded, rather than shown
forever as still active. No new transaction-level storage — only a dismissal (`recurring_dismissals`, additive
migration) for a false match, scoped by the same (merchant, kind) key.
**Reason:** One of five features approved together this session (see the 2026-09-22 "features other finance apps
have" conversation). No existing recurring/subscription tracking in the app; Monarch's own recurring screen was
used as the closest reference for the list/detail shape (list grouped, dismiss a false match, no calendar view in
this v1 — scoped out as a later addition if wanted).
**Known limits:** purely heuristic (a merchant that changed price meaningfully, or Plaid's own name/amount drift
across a re-sync, can un-detect a real subscription); 400-day lookback caps how far back it can spot a yearly
charge's history; no manual "add a recurring bill Plaid didn't catch" in this pass.

## 2026-09-22 — Category budgets, kept separate from Buckets
**Chosen:** `category_budgets` (additive migration, one row per user+category, `monthly_limit`). `GET /budgets`
lists every expense category (Ignored excluded) with this calendar month's real spend (summed straight from
transactions, not stored) and a limit where set; status `ok`/`warning` (≥85%)/`over`, adapted loosely from YNAB's
red/yellow (YNAB's yellow means "underfunded", a different concept — this is purely %-of-limit). No rollover in
this pass. Deliberately separate from Buckets: a Bucket is a savings goal a deposit actually routes money INTO;
a budget only watches spend-so-far against a number, moving nothing.
**Reason:** Last of five features approved together this session — the single biggest gap named against YNAB/
Monarch (a spending *cap*, as opposed to Buckets' *allocation*).
**Known limits:** no rollover of an unused/overspent amount into next month; no per-account default scope
persisted (the UI always shows the unscoped total; `account_id` is supported server-side for a future pass).

## 2026-09-22 — Investment accounts drop their manual/auto mode gate entirely (supersedes the `investment_mode` half of the 2026-09-19 "independent expense/investment switches" decision)
**Approaches considered:** (1) leave `investment_mode` as-is, tell the user to keep manually switching it when
they need to touch the 401k; (2) add a per-account override to the mode (e.g. "always show this one regardless");
(3) drop the mode as a visibility/edit gate entirely — manual and Plaid-synced investment accounts always show
and can always be edited (per their own account), gated only by that account's own `plaid_account_id`.
**Chosen:** (3). `account_scope_service.is_ledger_visible` no longer takes `investment_mode` at all — an
investment account (manual or synced) is ledger-visible unconditionally, same as the HYSA cash-sweep carve-out.
`investment_service.scoped_investment_accounts` returns the union, not a mode-filtered either/or.
`investment_service.require_manual_investing` (the global gate) is deleted outright — every one of its 4 call
sites (`add_lot`, `add_contribution`, `import_positions`, `set_tracking`) already had the CORRECT per-account
check (`reject_if_plaid_synced` / `account.plaid_account_id`) sitting right next to it, so the global check was
pure redundant-and-wrong logic layered on top of already-correct logic — deleting it fixes the bug with no loss
of real protection. `account_service.create_account`'s investment-mode gate is removed too (a hand-created
account can never itself claim to be Plaid-synced, so there was never anything real to gate). The
`GET/PUT /api/plaid/investment-mode` endpoints, `plaid_service.get_investment_mode`/`set_investment_mode`, and
the `investment_mode` app_settings key are deleted — nothing reads them any more. Frontend: `investments_screen.dart`
drops its `_investMode`/`_auto` state and the `AutoManualToggle` entirely; the account list, hero card, FAB, and
menu are computed once from the union of accounts, each tagged with its own `is_plaid_synced` badge. Cost-basis-
dependent hero figures (invested $, gain $, gain %) already had a `basis_unavailable`-aware exclusion (added for
Auto mode, to avoid a no-cost-basis 401k reading as a fake +∞% gain) — this filter is now applied UNCONDITIONALLY
(`_totalCost`/`_totalGain`) instead of only in Auto mode, since it's the same real problem for a mixed portfolio.
A synced (dateless) holding's value already fell back to the existing `undated_gain`/`'Undated'` year bucket
rather than a real YTD/year figure — reused as-is for the merged view rather than inventing new UI.
**Reason:** Directly the user's own reported real-world case: "I am not able to connect a family member's 401k account,
so I have to manually update it every month... I was thinking giving an account a property (manual or automated)."
The original `investment_mode` switch modeled investments the same binary either/or way `expense_mode` correctly
does for CASH accounts — but that binary-ness is a deliberate, correct constraint for expenses (an expense
account is created as either Plaid-synced or hand-entered, never both, by construction) that does NOT hold for
investments: a household routinely has both a Plaid-reachable brokerage AND a 401k/pension Plaid can't reach, at
the same time, forever — not as a transitional state. Reusing the expense_mode pattern for investments was the
actual bug: flipping to Auto for the synced accounts silently deleted the manual account from the Ledger/net
worth and blocked editing it, discovered via this session's stability review (traced from "Ledger visibility" all
the way through to "can't even add a lot to the account that already exists").
**Known limits:** the Invest tab's hero "Invested"/"gain %" still can't include a no-cost-basis account's own
contribution to those two SPECIFIC figures (nothing changed there — it was already correctly excluded, just now
excluded regardless of mode instead of only in Auto); its value still counts in the portfolio total and is called
out via a caveat line under the hero, same mechanism as the pre-existing YTD price-history caveat.

## 2026-09-22 — Thorough stability/edge-case review — 3 real bugs found and fixed
**Approaches considered:** n/a — a systematic pass over the 5 recently-shipped features (budgets, recurring,
rules, export, net worth) plus whatever else surfaced, per the user's "thorough checking, edge cases, and overall
stability" request, catching real bugs by writing failing reproduction tests before fixing anything.
**Chosen (bugs fixed, see rejections.md for the caught-and-fixed detail on each):** (1) `budget_service`'s
"spent this month" hero total silently dropped uncategorized transactions AND, on a shared account, any
transaction the other household member categorized under their own taxonomy — fixed to sum ALL of this month's
in-scope spend, matching `get_summary`'s own total, not just spend under the current user's own budgeted
categories. (2) `export_service`'s CSV export had no defense against formula injection (a description/category/
account/trip name starting with `=`/`+`/`-`/`@` would execute as a formula if the exported file is opened in
Excel/Sheets) — added a quote-prefix guard on the free-text columns only (never Amount/Date/Kind). (3)
`expense_service._validate_pattern` (the new Category Rules screen's regex field) accepted syntactically-valid
but catastrophically-backtracking patterns like `(a+)+` — added a length cap and a nested-quantifier heuristic
reject, verified against both known-bad patterns and every real pattern already in the codebase (delivery-family
regexes, etc.) to confirm no false positives.
**Reason:** All three were genuinely reachable by an ordinary user (an uncategorized Plaid sync, a normal
merchant/account name that happens to start with a special character, a hand-typed rule pattern) rather than
contrived edge cases — worth fixing rather than just documenting.
**Known limits:** the ReDoS guard is a heuristic (catches the classic nested-quantifier shape, not ambiguous-
alternation patterns like `(a|aa)+`), not a formal proof or a real engine-level timeout.

## 2026-09-23 — Budget categories redesigned as their own grouping layer, distinct from expense categories
**Approaches considered:** (1) leave budgets as a 1:1 limit on one expense category (v1, shipped same session);
(2) let a budget optionally span multiple categories by adding a `budget_id` column directly onto
`CategoryModel`; (3) a proper new `BudgetCategoryModel` + `BudgetCategoryMemberModel` junction, decoupled from
`CategoryModel` entirely, with the limit living on the new grouping entity instead of the transaction category.
**Chosen:** (3). `budget_categories` (user_id, name, icon, color, monthly_limit — the limit lives here now, not
on a transaction category) + `budget_category_members` (budget_category_id, category_id — `category_id` UNIQUE,
so an expense category belongs to at most one budget category at a time, never double-counted). `category_budgets`
(v1's table) is dropped outright — never in a tagged release, so no real deploy depends on its shape — but the
migration still backfills one 1:1 budget category per existing row first, so any local/QA data already keyed in
isn't lost. `budget_service.list_budget_categories` returns each budget category's rolled-up spend/limit/status
plus `unassigned_categories` (expense categories not yet grouped) — `total_spent` stays the full honest total from
the 2026-09-22 fix (every budget category + unassigned + uncategorized + a shared account's foreign-category
spend), not just the budgeted subset. New `BudgetCategoriesScreen` (reached from Settings → Categorization, and
from an app-bar icon on the existing progress-view `BudgetsScreen`) is where a budget category is created and its
member categories are picked — a category already claimed by another budget category shows disabled with a label
naming it, rather than silently allowing a double-claim (`_reject_already_claimed`, mirrored client-side).
`BudgetsScreen` itself becomes read-mostly: per-budget-category progress + an "unassigned" section, tapping a row
deep-links into the management screen for that one.
**Reason:** User's own follow-up on the just-shipped v1: "budget categories are different to the transaction
categories... I can add a budget category like food and map one or more transaction categories to it." The v1
design conflated the two — a household thinks of "Food" as one number even though the app deliberately keeps
Groceries/Eating Out/Food Delivery as separate transaction categories for rules/reporting reasons budgeting
doesn't care about.
**Known limits:** no way yet to explicitly CLEAR an existing limit back to "no limit" from the edit sheet (same
accepted partial-update limitation as `update_category_rule` elsewhere in this codebase — a provided field always
means "set to this", there's no separate "unset" signal); no icon/color picker UI yet (defaults to a generic
swatch) — the fields exist server-side for a later pass.

## 2026-09-23 — Category details drill-in and manual investment "Update total" — pure frontend, no new backend
**Approaches considered:** for the details view — (1) a new dedicated backend endpoint purpose-built for it; (2)
reuse `GET /api/expenses/summary` + `GET /api/expenses/transactions`, the same two calls the Expenses tab itself
already makes, just with a `limit` high enough for a full year. For the investment total — (1) a new investment-
specific "set balance" endpoint; (2) reuse `PUT /api/accounts/{id}` (`updateAccountBalance` on the frontend),
which already accepted `balance` for any non-liability, non-Plaid-linked account, investment ones included.
**Chosen:** (2) in both cases — no backend work at all. Confirmed by reading the actual backend/API-client code
before writing the screen, not assumed: `list_transactions`/`get_summary` already take `category_ids`+date range
with no server-side max on `limit`, and `account_service.update_account` already branches on `is_liability` to
set `balance` directly (with a `BalanceHistoryModel` row) for exactly this case.
**Reason:** Closes the last two pieces of the Category-Details/InvestMixed Artifact mockup from earlier this
session — the donut/legend card was static (no tap), and there was no UI anywhere to type a manual investment
account's new monthly total (the architecture fix in v0.7.0 let it coexist with synced accounts, but never added
a way to actually update it) — the user's own words were "I have to manually update a family member's 401k every month,"
which was still true after v0.7.0 shipped.
**Caught during implementation:** a transaction dict doesn't carry `category_color`/`category_icon` (only
`category_id`/`category_name`) — icon/color has to be resolved from the already-loaded category list by id,
same as `expenses_screen.dart`'s own `_TransactionRow` already does it. Assumed otherwise on the first pass;
fixed before it ever ran, by cross-checking `api/expenses.py`'s `_txn_dict` directly.
**Known limits:** shipped without on-device verification (connected test device's USB connection dropped mid-
session) — verified via `flutter analyze` (clean, whole project) and a full `flutter build web` compile instead.

## 2026-09-24 — Navigation redesign: one shared drawer (native) / extended account menu (web), decluttered app bars
**Approaches considered:** (1) leave app-bar icons as-is; (2) a left navigation drawer as the primary nav surface,
replacing the bottom tab bar; (3) a drawer as a *secondary* surface alongside an unchanged 4-tab bottom bar
(native) / unchanged 4-link top bar (web), moving everything except each screen's single highest-frequency action
into it.
**Chosen:** (3), mocked up first as an Artifact Design canvas (6 boards: overview, Ledger before/after, drawer
open, Expenses before/after, a full per-screen decision table, and a web before/after) and approved by the user
before any code changed. Bottom nav (Ledger/Invest/Expenses/Map) and the web top bar's 4 links are unchanged —
research during the mockup phase (Material Design 3, Monarch Money, Copilot Money) was unanimous that a stable
tab set is core usability, not a preference; apps that made bottom nav contextual lost discoverability. New
`widgets/nav_drawer.dart` (`AppNavDrawer` + `NavDrawerScope`, an `InheritedWidget` that hands the *outer*
`NavigationShell` Scaffold's `openDrawer` down through the *inner*, per-screen Scaffolds Dashboard/Expenses each
still have — `Scaffold.of(context)` from inside one of those would only ever find its own nested Scaffold, never
the shell's). Dashboard's action row: hamburger (native only, via `NavDrawerScope`) + Update balances + Refresh;
Settings and Lock moved into the drawer. Expenses' AppBar: hamburger (native) + Search + Sync (Plaid mode only);
Trips/Recurring/Budgets/Import statement moved into the drawer, and the manual-mode "Add" icon was dropped
outright (not moved) since the FAB already does the same thing one row down — a real duplicate, not a relocation.
Web's `_WebTopBar` account-avatar menu gained the same Money/Import & export/Categorization sections the drawer
has, so web reaches every destination without a phone-shaped slide-out panel (MD3: a drawer is a
space-constrained-phone pattern, not what a browser with room for a persistent top bar needs).
**Reason:** User's own framing: "I want the app to transform from a home written app to a app that looks like
professionally coded app... rethink the UI to be functional rather than vibe coded" — sparked by noticing the
Expenses app bar's icon count and asking why a drawer (the pattern Claude's own Android app uses) hadn't been
considered. Full per-screen decision table lives in the approved Artifact, not duplicated here.
**Deviation from the mockup, found during implementation:** "Update balances" was mocked as a drawer entry, but
its handler (`_openUpdateBalances` in `dashboard_screen.dart`) constructs `UpdateBalancesScreen` from Dashboard's
own already-loaded `_visibleAccounts`/`_buckets` state — a generic drawer (which has no access to any specific
screen's state) can't build that call. Kept it as a Dashboard-local header action instead of generalizing it into
the drawer; a real architectural constraint the mockup (built without re-reading this handler) missed.
**Known limits:** "Plaid credentials", "Backend & market data", "Security" and "About" — shown as separate drawer
rows in the mockup — collapse into a single "Settings" drawer/menu entry in the real implementation, since they're
sections of one existing `SettingsScreen`, not separate screens; splitting `SettingsScreen` apart was out of scope
for a navigation pass. Shipped verified via `flutter analyze` (clean) only — no on-device or web-browser QA pass
in this session; do that before calling the redesign done.

## 2026-09-24 — CI moved off GitHub Actions to self-hosted Jenkins (`.github/workflows/` removed)
**Approaches considered:** (1) keep the `.github/workflows/*.yml` files in place, dormant, alongside a new
Jenkinsfile, in case GitHub's account-billing block ever gets resolved; (2) remove the GitHub Actions workflows
entirely and make the repo-root `Jenkinsfile` the one definition of "passing," now that the user is standing up
a Jenkins server on their homelab specifically because Actions has been unusable for this repo for weeks.
**Chosen:** (2), per explicit user instruction. New `Jenkinsfile` (declarative pipeline) replicates every stage
the old workflows ran: backend pytest + `flutter analyze` on every push (`tests.yml`'s job), a Docker build sanity
check on feature/bugfix branches with no push (`push-checks.yml`), building the web app + building and pushing
the backend image to GHCR with the same `main`->`:latest`/`dev`->`:dev`+`:<channel>-<sha>` tagging and the same
`--provenance=false --sbom=false` flags (`full-build.yml`), and building both APK flavors + attaching them to the
tag's GitHub Release on a `vX.Y.Z` tag push (`release-apk.yml`). `cache-cleanup.yml` has no Jenkins equivalent —
Jenkins' own build-workspace caching isn't the same shared-quota-limited resource GitHub Actions' cache was, so
there's nothing analogous to periodically purge.
**Also done:** deleted the repo's 3 active GitHub Actions caches (~1.8GB combined — Flutter SDK, pub packages,
pip) via `gh cache delete`, freeing that quota now that nothing will ever read them again. Actions artifact
storage was already at 0 (an earlier session's fix, per `full-build.yml`'s own comments, once release APKs moved
to GitHub Release assets instead of workflow artifacts) — nothing to clean up there.
**Reason:** User's own words: "remove the github actions stuff from the repo as well, and once clean the space
on github" — sent while this session was mid-release for v0.9.0, immediately after asking for the Jenkinsfile.
**Known limits:** the Jenkinsfile is authored against the documented GH Actions behavior it replaces, not yet
run against a real Jenkins server (none exists yet — this is explicitly prep work ahead of the user building
one). Its header comment lists the agent tooling (Python 3.12+/venv, Flutter+Android SDK, Docker, `gh`) and
Jenkins credentials (`ghcr-credentials`, `github-token`) it assumes; verify those once the server exists, before
trusting a green build the way `pr-checks.yml` used to be trusted. Old GitHub Actions run history (not caches or
artifacts) was left alone — deleting completed run logs wasn't part of "clean the space" and destroys an audit
trail for no storage-quota benefit (runs don't count against the cache/artifact quotas that motivated this).

## 2026-09-25 — Jenkins multibranch job created via REST API + script console; agent tooling via a custom image
**Approaches considered, for reaching the user's real Jenkins instance (`192.168.1.x:3333`, LAN-reachable from
this session's Bash tool since it runs on the user's own machine, same subnet):** (1) walk the user through every
UI click themselves; (2) the user generates a Jenkins API token and hands it over, and this session scripts the
whole setup via Jenkins' REST API / Groovy script console. **Chosen:** (2), the user's explicit choice when asked.
Created 3 global credentials (`ghcr-credentials`, `github-token`, `github-credentials`) via `POST
.../createCredentials` — sourced from tokens already on this machine (the existing `gh auth token` and the GHCR
PAT already in `~/.netrc` from the earlier docker-push session), never asked the user to re-paste a secret into
chat. Created the `MoneyMan` multibranch pipeline job via the Groovy script console (`/scriptText`, confirmed
`taisamaa` has `Overall/Administer`) rather than hand-rolled `config.xml` — safer, since every constructor
(`GitHubSCMSource(repoOwner, repository)`, `BranchDiscoveryTrait(boolean,boolean)`, `TagDiscoveryTrait()`,
`PeriodicFolderTrigger("5m")`, `DefaultOrphanedItemStrategy(boolean,int,int)`) was confirmed against the actual
installed plugin classes via reflection first, not assumed from memory. Polling every 5 minutes, not a webhook —
`192.168.1.x` is a private LAN address GitHub's webhook servers can't reach without port-forwarding/a tunnel,
which the user hasn't set up.
**Found:** the job's first scan correctly picked up `main`/`dev` (both have the Jenkinsfile) and correctly
skipped tags/branches that don't yet — including `v0.9.0`, tagged before the Jenkinsfile existed. Both initial
builds failed identically: `python3: not found`, `flutter: not found` — the Jenkins host is the stock
`jenkins/jenkins:2.541.3-jdk17` image (JDK only), confirmed via the script console that `/var/run/docker.sock`
**isn't actually bind-mounted** either (resolves to an empty file on the container's own tmpfs) — Docker access
was never wired up, not just untested.
**Chosen fix:** a custom image (`jenkins/Dockerfile`, `jenkins/README.md`) extending that same base with Python,
a pinned Flutter 3.47.4 + Android SDK (compileSdk 36/targetSdk 35/build-tools 36.0.0/NDK 28.2.13676358 — the
exact versions already proven against this repo on this session's own dev machine, not guessed), the Docker CLI
only (talks to the host daemon via the socket mount the README adds), and the GitHub CLI. Every download URL was
verified reachable (HTTP 200/302) before writing it into the Dockerfile, not assumed. The user's explicit choice
when asked, over installing tools directly in the running container (ephemeral, and this session has no `docker
exec` access to that host anyway) or standing up a separate build agent (more isolation, but nothing to point it
at yet).
**Known limits:** this session cannot build or deploy `jenkins/Dockerfile` itself — no Docker access to
`192.168.1.x`'s host shell, only to Jenkins' own JVM via its HTTP API. The user has to run the build + redeploy
themselves per `jenkins/README.md`, including finding their host's `docker` group GID (also not visible from
inside the Jenkins container). Once redeployed, re-run the `MoneyMan/main`/`MoneyMan/dev` job and confirm all
four tools resolve before trusting a green build.

## 2026-09-25 — Jenkins tooling installed live (no root needed) instead of waiting on the Dockerfile rebuild
**Context:** user asked to "fix jenkins" right away, not wait for them to build/redeploy `jenkins/Dockerfile`.
**Approaches considered:** (1) tell the user this needs the Dockerfile rebuild first, nothing more to do from
here; (2) find a way to install the missing tools into the *running* container without root. **Chosen:** (2) —
confirmed via the script console that `/opt` and `/usr/local/bin` aren't writable by the `jenkins` user (root-
owned) but `$JENKINS_HOME` (`/var/jenkins_home`, a 489GB persistent volume, 379GB free) is. Installed, all via
`/scriptText` + `bash -c` (never as root, nothing requiring `apt-get`):
- Python 3.12.14 — a relocatable `astral-sh/python-build-standalone` "install_only" build extracted to
  `/var/jenkins_home/opt/python312` (no venv/pip package needed from a system manager; the standalone build
  includes both).
- Flutter 3.47.4 — same tarball URL the (removed) GH Actions workflows pinned's successor; the container has no
  `xz` binary (`tar -xJf` failed with "Cannot exec"), worked around with Python's own `tarfile` module (`mode='r:xz'`)
  instead of shelling out to a missing tool.
- Android SDK cmdline-tools + `platforms;android-36/35/34` + `build-tools;36.0.0` + `ndk;28.2.13676358` +
  platform-tools — matched to what this session's own dev machine already has verified working against this
  repo's `compileSdk 36`/`targetSdk<=35` constraints, not guessed. No `unzip` either — same `zipfile`-module
  workaround; Python's zip extraction doesn't preserve the unix executable bit, so `sdkmanager` needed an explicit
  `chmod -R +x` after extraction before it would run (a Permission Denied, not a missing-file error, and worth
  recording since it looks like a different problem than it is).
- Docker CLI (static binary) + `gh` CLI (release tarball) — both just single binaries into
  `/var/jenkins_home/opt/bin`, no package manager involved either way.
**Jenkinsfile changed to match:** `environment` block now prepends both `/var/jenkins_home/opt/...` (what
actually exists right now) and `/opt/...` (what `jenkins/Dockerfile` would bake in, if/when the user rebuilds) to
`PATH` — either one resolves, a missing directory in `PATH` is silently skipped, so the same Jenkinsfile works
under both provisioning approaches without another edit. Also switched the "Build and push backend image" stage
from `docker buildx build --provenance=false --sbom=false --push` to plain `docker build` + two `docker push`
calls: the standalone static Docker CLI binary installed here has no `buildx` plugin, and — more to the point —
plain `docker build` never generates the provenance/SBOM attestation manifests `buildx build` defaults to
producing since v0.10, which is the *entire reason* `full-build.yml` needed those two flags in the first place
(see the "exec format error" entry search in this file). Dropping buildx removes the failure mode outright
instead of re-disabling it via flags on a CLI that may not even have the plugin.
**Still broken, not fixable from here:** `/var/run/docker.sock` is still an empty file on the container's own
tmpfs, not bind-mounted from the host (see the previous entry) — `docker build`/`docker push` will still fail to
reach a daemon until the user redeploys the container with a real socket mount (`jenkins/README.md` step 3).
Everything installed this pass lives on the same persistent volume either way, so it survives that redeploy
regardless of whether they also rebuild with `jenkins/Dockerfile` — the two approaches don't conflict.
**Known limits:** none of this is captured as a Dockerfile layer — a fresh `JENKINS_HOME` volume (a real disaster-
recovery restore, not just a container recreate) would need this whole live-install sequence repeated, or the
`jenkins/Dockerfile` rebuilt and deployed instead. Not re-verified against a from-scratch volume in this session.

## 2026-09-25 — Tests stage de-parallelized after a segfault under concurrent load; root cause not fully pinned down
**What happened:** with the live-installed tooling in place, `main` and `dev` both rebuilt automatically (rescan
triggered manually to verify rather than waiting out the 5-minute poll). `flutter analyze` completed successfully
on both — same 65 info-level lints this session's own local run produces, real confirmation the Android SDK/
Flutter setup is correct, not just "a command exists." `pytest tests/ -v`, running in the OTHER half of the same
`parallel` block, died with a bare `Segmentation fault (core dumped)` about 5 seconds after `pip install`
finished — no Python traceback, nothing pytest itself reported, an OS-level crash.
**Investigation (script console, `/var/jenkins_home/debug-test`, cleaned up after):** individually confirmed:
`python3 --version`/a literal `print()` — fine; a fresh venv + a trivial `pytest` file — fine; every real
dependency in `requirements.txt`/`requirements-dev.txt` importing individually (fastapi, pydantic, cryptography,
SQLAlchemy, alembic, plaid-python, passlib/argon2, pyjwt, pyotp, ...) — every single one fine, no crash. Finally
cloned the actual repo and ran the real `pytest tests/ -v` against real code, standalone (no `flutter analyze`
running alongside it): **500 passed, 229 warnings in 1026.55s** — clean, twice. The only variable that
differed between the failing run and these clean reproductions was concurrency: the failing run had `flutter
analyze` (mid-download/JIT-compiling a fresh Dart snapshot) running at the same time, competing for the same
host. Checked for the obvious explanation (resource exhaustion) and didn't find it: 23GB RAM with 17GB free, no
cgroup memory or CPU limits, 7 cores — not an OOM in any conventional sense, though a container's `dmesg` access
being filtered means an OOM-adjacent kernel event can't be fully ruled out either.
**Chosen fix:** de-parallelized the "Tests" stage into two sequential stages. `tests.yml`'s original `parallel`
jobs were free on GitHub Actions because they were genuinely separate runners; here they share one host, so the
tradeoff that made parallel free there doesn't hold here. This is a mitigation for a race this session could not
fully root-cause, not a proven fix for a proven cause — flagged clearly in the Jenkinsfile's own comment at that
stage, specifically so a future recurrence (if it happens again even without the concurrency) points at something
else (most likely suspect: the `astral-sh/python-build-standalone` "install_only" CPython build itself, which is
optimized/PGO-built in a way occasionally reported to interact badly with heavy concurrent process/thread churn
on some hosts — not confirmed here, just the next thing to suspect).
**Also noted, not addressed:** 1026 seconds for a suite of 500 tests is slow — worth investigating later
(`pytest-xdist` for in-suite parallelism, or the underlying volume's I/O speed), but out of scope for "get this
building reliably," which was the actual ask.

## 2026-09-25 — Parallel Tests stage restored; the real fix was the node's executor count, not this stage
**Context:** user asked for the pipeline to visually match GitHub Actions' job graph again ("add stages like it
was in GitHub Actions, make it better visually") — the previous entry's fix (de-parallelizing Tests) had traded
away the side-by-side "Backend tests" / "Frontend analyze" layout `tests.yml` originally showed.
**Reconsidered the segfault's actual trigger:** re-checked the timeline of the failing build (`main` build #3) —
it started at the same moment as `dev` build #3, both fired by the same manual rescan. With `numExecutors: 2` on
the built-in node, both pipelines ran genuinely at once, each internally running its OWN 2-way `parallel` Tests
block — 4 heavy processes competing, not the 2 a single pipeline's parallel stage would ever produce on its own.
The de-parallelization fix removed a *plausible* contributor but never distinguished "this stage's own
parallelism is unsafe" from "two whole pipelines racing is unsafe" — worth being honest that this wasn't
conclusively separated before, only assumed.
**Chosen fix:** `Jenkins.instance.setNumExecutors(1)` (+ `.save()`) via the script console — at most one pipeline
runs on this instance at a time now, across every branch/tag job, full stop. That makes a single pipeline's
own 2-way `parallel` Tests stage the only concurrency that can ever occur, which is exactly the concurrency level
that passed clean in every standalone reproduction during the original investigation. Restored `stage('Tests') {
parallel { ... } }` in the Jenkinsfile, matching `tests.yml`'s original job graph. Also grouped "Build web app"
and "Build and push backend image" under one parent `stage('Docker publish') { stages { ... } }` with the shared
`when` stated once instead of duplicated on both — `pipeline-graph-view` (confirmed already installed among the
92 plugins from the 2026-09-24 entry — no new plugin needed) renders nested `stages` as a visually grouped
section, closer to how full-build.yml's `docker-build` job read as one thing rather than two.
**Trade-off, stated plainly:** this trades a single point of failure (nothing else can build while one pipeline
runs, even on a totally unrelated branch) for restoring the visual layout and the concurrency safety margin this
session actually verified in its investigation. On a personal homelab CI with one contributor, that trade reads
as clearly worth it; revisit if concurrent multi-branch throughput ever actually matters here.
**Verification:** re-triggered a rescan (hits `main` and `dev` together, replicating the exact conditions of the
original failure) after this change shipped — see the immediately following entry for the result, checked for
real rather than assumed from the reasoning above.

## 2026-09-25 — Verification of the above FAILED: reverted back to sequential Tests, restarted Jenkins
**What the re-verification found:** `main` build #5 and `dev` build #5 started 258ms apart — genuinely
concurrent — despite `numExecutors` reading `1` (confirmed live via the script console: 1 executor, 0 busy)
*after* the fact. Whatever the exact Jenkins-internal reason (most likely: the queue had already reserved both
builds before the reduced count was reconciled — config changes to a live node's executor count don't appear to
retroactively affect items already past that checkpoint), the cross-job-racing theory from the previous entry
was not actually holding by the time it mattered. More importantly: `main` build #5's OWN two `parallel`
branches both crashed independently — Dart's analysis server ("`===== CRASH =====` si_signo=Segmentation
fault(11), si_code=SEGV_MAPERR", exited -6) and, separately, CPython itself ("Fatal Python error: Segmentation
fault", faulthandler's dump naming `greenlet._greenlet`, `sqlalchemy.cyextension.*`, `_cffi_backend`, `PIL.
_imaging`, `ujson` as the loaded C-extension modules, no Python traceback beyond the pytest entrypoint — a true
OS-level crash, not a catchable exception). Two unrelated native runtimes crashing the same way in the same
concurrent window is a strong signal this is about concurrent heavy load on this specific host in general
(memory pressure, a hypervisor/cgroup quirk, page-cache contention — never conclusively identified), not a bug
isolated to one library or one theory about *why* two things were running at once.
**Chosen fix:** stopped theorizing and reverted to the one configuration this session actually verified clean,
twice, under real conditions: `pytest` and `flutter analyze` never running concurrently, full stop — back to two
sequential top-level stages, `parallel` removed again. Also ran `/safeRestart` on the Jenkins instance itself (0
builds running at the time, so effectively immediate) specifically so the executor-count reduction to 1 takes
effect at a clean, freshly-initialized executor pool rather than one that's been live since before the config
changed — closes the gap this entry's first paragraph found, as a defense-in-depth measure even though the
actual fix (removing intra-pipeline parallelism) no longer depends on it.
**Honest framing for future reference:** this session tried the parallel-visual request twice, in good faith,
each time with a specific hypothesis for why it should be safe — both were wrong, and both times the wrongness
was only caught by actually re-running the pipeline and reading the crash output, not by re-reasoning about it.
The `Jenkinsfile`'s own comment at this stage says this plainly rather than presenting the sequential version as
if it were the first and only thing tried. If someone wants the side-by-side visual back later, the prerequisite
is root-causing this host's concurrent-native-process instability for real (a different, beefier Jenkins agent
would be the fastest way to find out whether it's host-specific), not another theory tested only by reasoning
about it.

## 2026-09-26 — `.env.dev` found committed with real secrets; rotated + history rewrite
**What was found:** while checking "is there anything that can't be made public" ahead of a possible GitHub Pro /
public-repo decision (see the branch-protection thread below), `.env.dev` — a REAL, filled-in file, not
`.env.dev.example` — turned out to be tracked in git right now, added 2026-08-16 (`e77f43a`), last touched
2026-08-28 (`7ce0b99`). Contents: a real `DEV_JWT_SECRET_KEY`, `DEV_APP_ENCRYPTION_KEY` (encrypts Plaid access
tokens at rest), a real-looking Plaid client ID + secret, a real-looking Finnhub API key, and
`admin`/`admin` bootstrap credentials. Root cause: `.gitignore`'s `*.env` only matches a filename literally
*ending* in `.env` — `.env.dev` ends in `.dev`, so it was never actually covered despite the intent stated right
above it in the same file. Confirmed via `git check-ignore -v .env.dev` returning nothing (not ignored).
**Approaches considered** (for containment): (1) leave history alone, just stop tracking the file going forward;
(2) full history rewrite (`git filter-branch`, since `git-filter-repo`/`pip` aren't installable in this sandbox
without root) to strip the file from every commit on every ref that has it, then force-push. **Chosen:** (2), per
the user's explicit choice ("fix the leak first, decide [public/private] after") — every current branch and tag
except `v0.0.1` contains it (it's part of the base history almost everything descends from). First, `git
ls-remote --heads origin` to find what's ACTUALLY on GitHub now (only 6 real branches — `main`, `dev`,
`bugfix/bucket-screen-plain-language`, `bugfix/login-navigator-crash-and-error-messaging`,
`feature/plaid-integration`, `feature/trip-location-tagging` — the other ~50 "remotes/origin/..." refs seen
locally were stale cache entries for branches already deleted on GitHub, confirmed and cleaned via `git fetch
--prune`). `feature/plaid-integration` is fully merged into both `dev` and `main` (`git merge-base
--is-ancestor`) — deleted outright rather than rewritten, since it carries no unique content. The other three
(plus `main`/`dev`) got the real rewrite.
**Fixed the actual gitignore gap too:** `.gitignore`'s `.env` section is now `*.env` + `.env.*` +
`!.env.*.example` (claws the templates back) — verified every real variant (`.env`, `.env.dev`, `.env.staging`,
`backend/.env`) now returns ignored and every `*.example` template still doesn't. New invariant #8 in
`invariants.md`.
**Rotation:** generated fresh `DEV_JWT_SECRET_KEY` (`secrets.token_urlsafe(48)`), `DEV_APP_ENCRYPTION_KEY` (32
random bytes, urlsafe-b64), and a fresh bootstrap admin password myself — pure crypto, no external account
needed. Plaid client secret and the Finnhub key need the user to rotate via their own dashboards (plaid.com,
finnhub.io) — left blank with an explicit comment in the new local `.env.dev` rather than silently carrying the
exposed values forward.
**Also cleaned up:** the Jenkins host had 3 full clones of this repo sitting on disk with the old, unrewritten
history in them (two multibranch workspace dirs the pipeline itself creates, plus this session's own
`/var/jenkins_home/debug-test` and `/var/jenkins_home/authtest` scratch clones) — all a residual copy of the
leaked secret regardless of what happens to `origin`. Removed as part of this cleanup, not left for "next build
will overwrite it eventually."
**Known limits:** GitHub may retain now-unreferenced commit objects from before the rewrite for some internal
grace period (dangling-object garbage collection isn't instant, and GitHub doesn't publish a hard SLA for it) —
telling the user honestly rather than claiming an immediate guarantee. Anyone who already cloned this repo before
today (a backup, another machine, a fork) still has the old history with the real secrets in it until they
re-clone — this session can only fix what it has access to.

## 2026-09-26 — Staying private; merge gate enforced by convention instead of GitHub branch protection
**Approaches considered:** (1) upgrade to GitHub Pro (~$4/mo) to unlock real branch protection/rulesets on this
private repo; (2) make the repo public (unlocks the same features for free, but the whole codebase becomes
world-readable); (3) stay private and free, and enforce "tests must pass before merging to `dev`, full suite +
release-specific tests before tagging a release" as a convention Claude follows, not something GitHub blocks.
**Chosen:** (3), per the user's explicit choice, now that the `.env.dev` leak (previous entry) is fully
remediated — deliberately didn't want to make the public/private call while a real secret was sitting in history.
Documented in two places: `CONTRIBUTING.md`'s new "Merge gate" section (the human-readable policy and why it's
convention- not GitHub-enforced) and `invariants.md`'s new rule 9 (the actual binding instruction, since that's
what gets read every session per `CLAUDE.md`).
**Reason:** the user's own request, framed as an authority-restricted rule ("only me as override authority") —
since GitHub can't provide that restriction here, the practical equivalent is: only a human explicitly overriding
this instruction (not Claude on its own initiative) skips the gate. Only taisamaa has push access to this repo at
all, so "restricted to taisamaa" already holds by construction, not by the rule itself.
**Known limits:** this is honesty-based, not tooling-based — nothing stops a merge on a red build the way real
branch protection would, whether that merge is attempted by a future Claude session that doesn't load this
context, or by the user directly clicking merge on GitHub's PR UI. Revisit if the repo ever goes public or the
account upgrades to Pro (see the previous entry) — the gate should move from "Claude follows this rule" to
"GitHub enforces it," which is strictly stronger and doesn't depend on this file being read.

## 2026-09-26 — Stability initiative kicked off; Phase 0 (finish half-built features) shipped to dev
**Context:** user shifted priority to "make the app incredibly stable, with all features implemented first" —
planned via `EnterPlanMode` (approved plan at `~/.claude/plans/rustling-stirring-ember.md`), covering: finish
half-built features, add email support (a new mid-planning request), close the documented "known limits"
backlog, an Android/web feature-parity audit, and a full on-device+browser QA pass. Two Explore-agent research
passes during planning found the actual scope (an incomplete-features scan, and a `kIsWeb` parity audit that
came back essentially clean — no native-only feature with zero web path).
**Phase 0 shipped** (merged to `dev` at `73789c7`, verified 504 passed / 0 failed against this exact branch tip
on the Jenkins host before merging — the first fully green full-suite run this session):
1. The "set but can't unset" pattern, fixed consistently: `TransactionUpdate.clear_category` (mirrors the
   existing `clear_trip`) plus a real "Uncategorized" chip in the correction sheet (previously Save was simply
   disabled with no category picked, which also blocked editing an already-uncategorized transaction's
   description); `BudgetCategoryUpdate.clear_limit`.
2. Budget category icon/color picker — the model/API fields already existed, `budget_categories_screen.dart`'s
   edit sheet never exposed them.
3. Shared-account category resolution — `get_summary`'s `breakdown()` and `budget_service`'s rollup both
   resolved categories by viewer-only `user_id` while the transactions being summarized already correctly
   spanned shared accounts; a co-owner's category showed as blank "Uncategorized" instead of resolving by name/
   color. Fixed via new `account_access_service.get_user_ids_for_accounts()` — category lookups for a shared
   account's transactions now resolve across every user with access to it. Also loosened
   `update_transaction`'s category-id validation the same way (a shared user can now apply a co-sharer's
   category to that account's transaction without a wrong 404) and `budget_service`'s `unassigned_categories`
   now itemizes a co-sharer's category by name/color instead of only folding its spend into the invisible total.
4. Export screen account/category filters — the backend always supported this; the screen's own doc comment
   called it out as a deliberate "v1, later pass" cut.
**Known limits carried forward, stated plainly (not silently dropped):** the category *picker* in the
correction sheet still only offers the acting user's own categories — a shared user can now have a co-sharer's
category applied to their account's transaction (validation no longer wrongly rejects it), but can't yet pick
it from the UI themselves; a real "show both sharers' categories on a shared account" picker is a larger UX
question, deliberately left for a later pass per the approved plan's "display + validation-layer fix, not a
full taxonomy merge" scope. The `test_auth.py` full-suite order-dependency bug (tracked in an earlier entry)
did not reproduce on this run — still unresolved, not re-investigated this pass, noted as a known open item.
**Next:** Phase 0.5 (email support — SMTP settings, invite/reset emails, self-service forgot-password, an
annual password-change reminder) per the same approved plan.

## 2026-09-26 — Phase 0.5 (email support) shipped to dev
**Context:** email support was a mid-planning addition to the stability-initiative plan (user's request,
rejecting the first `ExitPlanMode` draft: "add email support since it will make adding users, sending reset
passwords, annual change password email much easier"). Design choices made during planning: bring-your-own
SMTP (no third-party email API/SDK, matching the app's existing Plaid/price-API bring-your-own-credentials
pattern), genuine self-service forgot-password (not just an admin-triggered reset), and a friendly-reminder-only
annual password nudge (never forced).
**Shipped** (merged to `dev` at `74d6af8`, backend pytest 521/521 and `flutter analyze` clean — info-level
findings only — verified against the branch tip on the Jenkins host before merging):
1. `InstanceSettingModel` — a new instance-wide (not per-user) key/value store for SMTP settings, distinct from
   `AppSettingModel` (per-user Plaid/price-API creds) since SMTP is one shared relay for the whole self-hosted
   instance.
2. `PasswordResetTokenModel` + `password_reset_service.py` — mirrors the existing invite-token pattern exactly
   (hashed one-time token, atomic conditional-UPDATE redemption guard), 2-hour expiry (shorter than invites'
   72 hours, since this authorizes takeover of an existing account). `POST /forgot-password` always returns 200
   regardless of whether the email is registered — standard anti-enumeration practice.
3. `email_service.py` — stdlib `smtplib` only, three template senders (invite/reset/reminder), a daily
   APScheduler job (gated on `instance_settings_service.is_email_configured()` at startup, not a new env flag)
   that reminds a user once per password-change anniversary via `password_reminder_sent_at`.
4. Frontend: `forgot_password_screen.dart` (new) → emailed `moneyman://reset-password` deep link (native) or
   `?reset_token=` query param (web) → `reset_password_screen.dart` (new) — the latter deliberately does NOT
   auto-login (unlike `accept_invite_screen.dart`), since the backend revokes every existing session on reset.
   `main.dart`'s deep-link handling now discriminates invite vs. reset-password links by host/query-param name,
   not just by the `moneyman://` scheme. Admin UI: an `_EmailSettingsSection` in `admin_ops_screen.dart` (SMTP
   form + "send test email"), and an optional email field on the create-invite dialog.
**Real bug caught mid-build, fixed as part of this work (not scope creep — found while building the exact
feature being built):** `PUT /admin/email-settings` unconditionally overwrote the stored SMTP password with
whatever the request carried — since `GET` deliberately never echoes the password back (so the settings form
necessarily re-submits it blank whenever the admin edits any OTHER field), this would have silently wiped the
password on the very first "change the port" edit. Fixed in `instance_settings_service.set_smtp_settings`: a
blank password now means "leave the stored one unchanged," not "clear it." Covered by a new regression test.
**Known limits:** the Jenkins pipeline's "Backend Docker build sanity check" stage failed on this branch's
verification run — root-caused to a pre-existing `docker.sock` permission problem on the Jenkins host itself
(`/var/run/docker.sock` owned by `root:988`; the `jenkins` user inside the Jenkins container has no group with
that gid, no sudo, and `/etc/group` isn't writable by it) — confirmed identical on `dev`'s own prior build
(`#10`), so not a regression from this branch. Claude cannot fix this itself: the only access path is the
Jenkins HTTP script console, which runs as the unprivileged `jenkins` user inside the container, with no SSH to
the host (192.168.1.x) and no way to reach `docker.sock` (that's the very thing that's broken) to restart the
container. The real fix — `group_add: ["988"]` on the jenkins service in its compose file, then recreating the
container — needs to happen from the host side; the user opted to apply it themselves rather than grant SSH
access. Merged to `dev` on the strength of pytest + `flutter analyze` being green (matching `dev`'s own current
status) rather than a fully green Jenkins pipeline run, per the user's explicit call given this is a pre-existing
infra gap, not a code regression.
**Next:** re-verify a fully green Jenkins build once the docker.sock fix lands; on-device QA pass (the user's
Android device, per Phase 4 of the plan) before an MVP release is tagged — the user asked for thorough scrutiny
since this is meant to be the MVP.

## 2026-09-27 — Docker publish moved from every dev/main push to release (tag) only
**Context:** the user noticed a build log showing `dev` pushing a Docker image
(`ghcr.io/taisamaa/moneyman-backend:dev`) with no version tag involved, and asked why — "not all dev builds are
release builds." Checking what actually consumes that `:dev` GHCR tag found the answer: nothing.
`docker-compose.dev.yml` builds its own local `moneyman-backend:latest` tag (`docker build -t moneyman-backend:
latest ./backend`, no registry involved at all) — it was never pulling the GHCR `:dev` image the old Jenkinsfile
published on every push to `dev`. That publish step was pure unused work, and — as of the previous entry — is
also the exact stage failing on the Jenkins host's docker.sock permission issue, meaning every single dev/main
push was showing red for a reason completely disconnected from code correctness.
**Chosen:** Docker publish (and the web-app build it depends on) now only runs in a new tag-triggered `Release`
stage, alongside the existing APK build/GitHub-Release-attach step — all three are the same event now: cutting
an actual release. Tagging scheme simplified from `:latest`/`:dev` + `:<channel>-<sha>` to just `:latest` +
`:<TAG_NAME>` (e.g. `:v1.2.3`) — a human-meaningful version pin is more useful than a commit-sha pin here, and
there's now only ever one publish event to tag, not two channels. The `Backend Docker build sanity check` stage
(build-only, no push) stays scoped to feature/bugfix branches, unchanged from before this entry.
**First draft of this change was wrong, caught by actually running it, not just reasoning about it:** widened
the sanity-check stage to "every non-tag push, including main/dev," reasoning that main/dev no longer needed
their own real publish to catch a broken Dockerfile with. Pushed a branch with that change and watched its
Jenkins build — it failed at the sanity-check stage with the *identical* docker.sock permission error, because
`docker build` without a push still needs the same daemon socket access `docker push` does; build-only was never
exempt. Reverted the sanity check back to its original feature/bugfix-only scope — dev/main don't need an extra
build-only check in between anyway, since a feature/bugfix branch already runs it before ever reaching `dev`,
and a release re-verifies the real build for real. This is what actually decouples ordinary dev/main pushes from
the docker.sock issue, not the "just also run it on main/dev" version.
**Reason:** the user's explicit instruction, matching the already-documented release flow (`CONTRIBUTING.md`'s
"Releasing" section: merge `dev` into `main`, then tag that commit) — a release was always meant to be a
deliberate action, not something that happens on every merge.
**Files:** `Jenkinsfile` (stages restructured), `CONTRIBUTING.md`'s CI table, `docker-compose.prod.yml`'s header
comment (was already stale, referencing the retired `.github/workflows/full-build.yml` — fixed to point at the
Jenkinsfile's `Release` stage instead).
**Known limits:** the Jenkins host's docker.sock permission issue (previous entry) is still unfixed as of this
entry — it just no longer matters for day-to-day dev/main/feature-branch work that doesn't touch Docker at all
(dev/main) or only does a local, no-daemon-needed... no, correction: the sanity check on feature/bugfix branches
*does* still need docker.sock and will still fail until the host permission issue is fixed — it's unavoidable
for any actual `docker build`, this entry only removes the *redundant* copies of that dependency (the unused
`:dev` publish, and the mistaken main/dev sanity-check widening), not the dependency itself. It will also still
need fixing before the first tag-triggered release build can actually publish anything. Verified: `dev` and
`main` pushes no longer invoke Docker in any form and are fully decoupled from this host issue; feature/bugfix
branches and releases still need it fixed to go green.

## 2026-09-28 — docker.sock fix applied and confirmed; v0.10.0 cut as the first Jenkins-published release
**Context:** the user applied the `group_add` fix (per this file's 2026-09-26 entries and `jenkins/README.md`)
to the Jenkins host, adding the container to the docker.sock's owning group (gid `988`, confirmed from the host
side — the `999` placeholder in `jenkins/README.md` predates the socket ever actually being mounted and was
never the real value).
**Verified end to end:** cut `v0.10.0` (`dev` -> `main` PR #87, merge, tag) and watched its Jenkins build. Docker
build + push to GHCR (`:latest` and `:v0.10.0`) succeeded on every attempt — confirms the permission fix itself
works. The APK build stage failed its first two attempts for reasons unrelated to the docker.sock fix or to any
code in this release: attempt 1, the Gradle daemon crashed under resource pressure mid-`assembleProdRelease`
("daemon disappeared unexpectedly", JVM crash log) — very likely host contention with other builds running
around the same time (this project's own Jenkinsfile history already documents native-process crashes under
concurrent load on this host); attempt 2 failed fast with "the contents of the immutable workspace ... have been
modified" — attempt 1's crash had left a corrupted entry in the *shared, persistent* Gradle transform cache
(`/var/jenkins_home/.gradle/caches/9.1.0/transforms/...`, not per-build-workspace, so it survives `cleanWs()`
between builds and poisons every subsequent one). Cleared the one specific corrupted transform directory by hand
via the script console (jenkins user owns its own `~/.gradle` cache — no host/root access needed for this part,
unlike docker.sock) and retried; attempt 3 succeeded completely — both APK flavors built, GitHub Release created
and both APKs attached.
**Reason:** verifying a fix by actually running the real workflow it's meant to enable, not just trusting that
the described host change was sufficient — exactly the "verify for real" pattern this project's history already
leans on (see the Jenkinsfile's own comments on the parallel-pytest segfault saga). Doing this for the fully
end-to-end path (image push AND both APK builds AND GitHub Release) rather than stopping at "Docker push works"
also surfaced the stale Gradle cache problem, which wouldn't have been found otherwise until the next real
release attempt.
**Known limits:** if the Gradle daemon crashes again under resource pressure on this host, the same "corrupted
transform cache" symptom will likely recur and need the same by-hand clear — this wasn't a one-time fluke tied
to `v0.10.0` specifically, it's a structural consequence of the shared, persistent Gradle cache surviving a
daemon crash. Worth revisiting if it keeps happening: either give the Gradle daemon less/more heap
(`-Xmx8G` is what's currently configured per this build's own log), or accept "if an APK build stage fails with
an 'immutable workspace ... modified' error, clear the named transform directory and retry" as a documented,
known recovery step for future releases rather than something to re-diagnose each time.

## 2026-09-28 — Budget snapshot: effective-dated budgets, date-ranged membership, and ledgers (v0.10.1)
**Approaches considered:** (1) one flat `monthly_limit` per budget category, "set once, every month" (what
2026-09-22/23 shipped); (2) a full row per category per month; (3) effective-dated entries — `(category, month,
amount)` carrying forward until the next row — with an explicit NULL "not set" marker. For the tabular snapshot
the user needed any past month to show what was budgeted *then*, plus "only this month vs. this month onwards" on
every edit. Sharing: (A) an explicit household/ledger entity, (B) derive it from shared accounts, (C) keep budgets
per user.
**Chosen:** (3) — supersedes the 2026-09-22/23 "one limit, every month" design. `budget_amounts` rows; "only this
month" writes the month plus a restore row for the next month so it isn't dragged along. 0 is stored as NULL (the
user's rule: 0 = unset). Membership got the same treatment: `budget_category_members` gains
`start_month`/`end_month` ([start, end)), loses its category-level UNIQUE, and "one budget category per expense
category per month" is enforced in `budget_service` (a range can't be a plain constraint). A brand-new budget
category's members apply to ALL months; only later edits are dated. Ledgers (A, as the user described): `ledgers`
+ `ledger_members` (one ledger per user), budget categories now belong to a ledger, and the budget year's start
month is per ledger. Solo ledgers are created lazily (`ledger_service.get_or_create_ledger`) rather than hooking
every user-creation path; the migration backfills ledgers from existing account sharing. Trips: any expense with a
`trip_id` counts under a Trips row instead of its category, so nothing is double-counted; whatever no budget
category covers in a month lands in Unbudgeted, so the total is always real.
**Reason:** user's own spec — "if a budget is set for a category, assume it's the same for the coming months
unless it's changed", "I get a Costco membership in Sept... add to groceries from Sept", "mom and dad use the same
backend but have a completely separate thing".
**Known limits:** ledgers scope budgets only — account visibility is still per-account, and spend is measured
against every account any member can access; existing `monthly_limit` values are deliberately not migrated (the
owner enters fresh budgets with real start months); the migration's sharing→ledger backfill is transitive;
Fixed/Variable is an undated tag; no owner role (any member can add people, a member can only remove themselves).
Full list in `features/budget_snapshot.md`.

## 2026-09-29 — Trip spend deducted from a linked bucket via idempotent reconcile, not write hooks (v0.10.1)
**Approaches considered:** (1) a derived, non-mutating "bucket minus trip spend" view (recommended to the user);
(2) mutate `bucket.balance` on every trip-transaction write, hooking each path (create, PATCH, bulk delete, CSV
import, Plaid sync, trip create/update/delete, the bulk-`UPDATE` trip backfill); (3) mutate the balance, but keep
it correct with an idempotent `reconcile` that diffs the *desired* deductions against a recorded per-transaction
ledger of what's been taken.
**Chosen:** (3), because the user asked for it explicitly ("when a trip is recorded, ideally I want it to be
deducted from the travel bucket", all trip spend, all time) — and (2)'s failure mode is silent, permanent drift
whenever any one of ~8 write paths is missed (the trip backfill uses a bulk `UPDATE` that bypasses any ORM event).
`ledgers.trip_bucket_id` + `trip_bucket_deductions(transaction_id UNIQUE, bucket_id, amount)`. Desired = expense
txns with a `trip_id` on the ledger's accounts, Ignored-style categories excluded (same rule as the snapshot's
Trips row). `reconcile_ledger` refunds rows no longer desired / on another bucket, adjusts changed amounts, and
deducts new ones; it runs on every bucket-balance read/change (list, payment, deposit — before the max-limit gate
— and update), on the snapshot, and on link/unlink. Linking previews first and deducts all existing trip spend;
unlinking refunds everything; both reversible by construction. `transaction_id`/`bucket_id` are deliberately
plain integers, not FKs: a cascading delete would erase the very record needed to refund a deleted transaction.
Only the bucket moves — never the account (a bucket is an earmark, and the transaction already hit the account).
**Reason:** user's goal — "I want to somehow subtract trip expenses from the travel bucket, that way I know I am
remaining under budget for my travel"; ledger-wide, no bucket owner ("there is no bucket owner in this
architecture").
**Known limits:** eventually consistent (corrected on the next read, not at write time) — any future code that
reads `BucketModel.balance` must call `trip_bucket_service.reconcile_all` first; recording a bucket payment for a
trip expense would double-deduct; balances can go negative; the Buckets screen still lists only a user's own
buckets even though any ledger member can link one. Full list in `features/trip_bucket_link.md`.

## 2026-09-30 — Ledgers become the fundamental unit of ownership and access (v0.10.2) — supersedes the 2026-09-19 "Shared multi-user account access" design and the budgets-only ledger of 2026-09-28
**Approaches considered:** (1) keep ownership per user and per-account sharing, widening the v0.10.1 budgets-only ledger
incrementally; (2) an explicit LEDGER entity that owns everything, membership as the only access rule; (3) a "virtual
tenant" trick — give each ledger a pseudo-user and reuse every existing `user_id` filter unchanged. For passing the active
ledger down: an implicit `ContextVar`, a server-stored "active ledger" on the user, or an explicit argument.
**Chosen:** (2), per the user's spec. A ledger owns accounts (→ transactions, holdings, history), categories, rules, ignore
rules, Plaid mappings, buckets, trips, recurring dismissals, budgets and Plaid links; categories/rules are per ledger; an
account is in exactly one ledger; no combined view; membership is the ONLY access rule (`account_access` retired — table kept,
unused). One instance admin (partial unique index), transferable, with no implicit access to ledger contents; fresh install =
admin + one default ledger; users join the default ledger unless the admin/invite names others; a user may be in 0..n
ledgers; 0 → "contact your admin" screen + join requests (names only, only for users in no ledger); admin-only create/
delete (typed name; default undeletable). Plaid keys are admin-managed credential sets, one per ledger or none, env keys for
the default ledger; each Plaid Item remembers its keys. `expense_mode` moved from a per-user setting to the ledger.
**Why not (3):** it would have kept `user_id` meaning two things and put fake users in the users table — the isolation
guarantee would depend on a naming trick. **Why an explicit `Scope` argument (not a ContextVar / server-stored active
ledger):** a function that forgets the ledger fails at the call site instead of silently reading another ledger's data, and
a header on every request means another device's switch can never redirect a write. The refactor touched ~35 modules; a
`pyflakes` pass flagged every stale `user_id`, and `tests/test_ledger_isolation_matrix.py` probes all 41 id-addressed routes
from a user in another ledger (it also fails if a new id route isn't added to it).
**Upgrade (user decision: "that was not part of the plan"):** v0.10.1's per-sharing-group ledgers COLLAPSE into one default
ledger; same-named categories merge (FKs repointed), same-named accounts/buckets/budget categories are suffixed; per-user Plaid
keys become named sets and each user's banks point at theirs; extra admins are demoted (lowest id stays).
**Reason:** user's design: "a ledger owns investments, expenses, trips etc. — all features we currently have", "membership is
the access rule", "an account cannot be in more than 1 ledger", "one instance admin with transfer", "admin does not have access
to the contents unless added as a user", "keep the plaid keys in docker compose for the 1st ledger".
**Rejected / not done:** per-ledger roles or an owner; moving accounts between ledgers; a cross-ledger view; auto-splitting
existing data on upgrade; making the admin an automatic member.
**Known limits:** see `docs/LEDGERS.md` — ledger names are visible to a user in no ledger; the price-API key stays per user;
hard-deleting a user row would cascade into shared ledgers (invariant 12); merged categories can't be un-merged by a
downgrade; the new screens are verified by widget tests and static analysis, not on a device.


## 2026-10-02 — Inbound transfers are income; Zelle/Venmo are credits; Fidelity moves are HYSA kinds outside Net saved (v0.10.3)
**Approaches considered:** (a) keep hiding every Plaid `TRANSFER_IN` as `billpay` and let the user hand-edit; (b) make all inbound
transfers income; (c) classify by our own description wording first, then Plaid's category, with new kinds for the HYSA.
**Chosen:** (c). `FID BKG SVC` (bank accounts only) → `hysa_from`/`hysa_to`; inbound Zelle/Venmo → `credit`; otherwise inbound
`TRANSFER_IN` → `income`; `TRANSFER_OUT`/`LOAN_PAYMENTS`/card payments stay hidden `billpay`. The rules live in `_infer_kind`, so
statement import and Plaid sync agree; an Alembic migration reclassifies already-synced rows from the stored Plaid category.
Budget snapshot: `Net saved = income + credits − expenses`; HYSA moves are NOT in it — `Next month starts with = Net saved + From
HYSA − To HYSA`. Expenses screen gets a fourth tab, HYSA (From/To).
**Reason:** user's words — RSU/ESPP proceeds arrive by ACH from a company account not linked in Plaid; family repays via Zelle/Venmo
and must net out of spend without being income; HYSA (Fidelity SPAXX, in the Invest tab) moves are shown but must not inflate saved.
**Rejected / not done:** counting HYSA withdrawals inside Net saved (spending savings would look like saving); matching own-account
transfers by amount across linked accounts; a user-editable pattern list (later).
**Known limits:** see `features/income_credits_hysa.md`.

## 2026-10-02 — Rename rules are a separate rule type matched on the ORIGINAL description (v0.10.3)
**Approaches considered:** (a) extend category rules to also rename; (b) a new rule type (`description_rules`) that renames and may also set a
category; (c) just let users rename each transaction by hand (the existing behavior).
**Chosen:** (b), matched with a literal case-insensitive "contains" (the existing category rules are regexes, where `COT*HTL` would mean
something else), on `transactions.original_description` (kept whenever a rule or a hand edit changes `description`). Always applies to future
syncs/imports; applying to existing transactions is an opt-in checkbox. Overlapping rules that would name things differently are never
resolved silently (409 → the user replaces the old rule or edits theirs); if they exist anyway the longest match text wins. Deleting a rule never
un-renames. Classification (HYSA/Zelle/kind), categorizing and trip detection keep using the bank's own wording.
**Reason:** user's words — "COT*HTL is actually Capital One travel portal, for a hotel booking … convert for past current and future transactions,
past and future optional … ask the user to choose or fix conflicting rules … deleting keeps past renames."
**Rejected / not done:** regex rules; a built-in descriptor dictionary or a third-party enrichment API (candidate in the plan); a rule priority
setting; renaming manually typed transactions.
**Known limits:** see `features/rename_rules.md`.

## 2026-10-04 — Unplaceable bank lines go to a visible Uncategorized tab instead of being hidden (v0.10.3)
**Approaches considered:** (a) keep hiding Plaid transfers as `billpay`; (b) guess income/expense for every transfer; (c) a new kind `uncategorized`
shown in its own tab, in no total, which the user resolves with a "Treat this as" picker.
**Chosen:** (c). Bank accounts: ATM withdrawals and any `TRANSFER_OUT`/`LOAN_PAYMENTS` the wording rules can't place → `uncategorized`; ATM
deposits and inbound transfers → income; outbound Zelle/Venmo → expense; card-payment wording stays hidden `billpay`. A Hidden-payments switch
in the tab lists `billpay` rows so even those can be reviewed. Changing a kind drops a category that no longer fits. Migration surfaces
already-buried bank rows (manual, user-categorized and card rows untouched).
**Reason:** user's words — "I want these transactions to be there; if you cannot categorize it, create a new tab called uncategorized, I can add
it to a category then." They don't know what Plaid labels MSPBNA / ATM lines, so the app must not depend on a guess.
**Rejected / not done:** guessing a kind for every transfer; hiding the tab when empty (kept visible with a count); "apply to all like this".
**Known limits:** `features/uncategorized_tab.md`.

## 2026-10-05 — Production image drops the compiler toolchain; releases ship only the prod APK (planned for v0.10.4)
**Approaches considered:** (a) leave `build-essential` in the final image; (b) drop it and add `pip --only-binary=:all:` as a guard; (c) drop it
with no guard (a dependency that truly needs a compiler fails the build by itself); and for releases: (d) keep building and uploading both APK
flavors; (e) build, verify and upload only `--flavor prod`.
**Chosen:** (c) and (e). `backend/Dockerfile` no longer installs `build-essential`; the local image went 961 MB → 570 MB and the app still
imports (argon2, cryptography, plaid, pdfplumber, Pillow, uvloop, `main`: 151 routes). The Jenkins release stage builds and uploads only
`MoneyMan-<tag>-prod.apk`, and the release gate in CONTRIBUTING.md names the prod build only.
**Reason:** the user: "for prod, remove build essentials and make sure we do not ship the dev apk with the release, only rel apk."
**Known limits:** earlier GitHub Releases may still carry `-dev.apk` assets (not deleted here). The dev flavor still exists for local
development (docs/INSTALLATION.md). aarch64 wheels exist for every compiled dependency (checked with `pip download --platform`).

## 2026-10-05 — Goals are buckets with a target; incomes are an explicit entity, routed when a deposit is recorded (v0.11.0)
**Approaches considered:** (a) read Paycheck-categorized Plaid transactions and route them automatically; (b) tie goal rules to a free-text merchant match; (c) an explicit **income source** (a named income arriving in one manual account, optionally tagged with an income category) that rules can point at, with the deposit naming which income it is. For goals: (d) a separate Goal table next to buckets; (e) extra columns on the existing bucket.
**Chosen:** (c) and (e). Routing only runs when a deposit is recorded by hand into a manual account (`process_account_deposit` had one caller and Plaid-synced accounts refuse hand deposits), so (a) would have meant a second, parallel mechanism with double-counting risk. A deposit as source S is split by S's rules plus the rules that name no source (listed under each income as *inherited* rules; an account-wide "Every deposit into <account>" stream exists only for an account with no income named, so deposits are never counted twice); the 100% cap is per income across all goals (invariant 13). Goal fields (`target_amount`, `target_date`, `icon`, `color`, `status`, `completed_at`, `started_on`) sit on `buckets`; `max_limit` stays what it was and the app's "Stop routing at target" switch sets it to the target. New tables: `income_sources`, `account_deposits` (the deposit log Routing averages), `bucket_history` (every balance change, with `balance_after`). Pace is a straight line from the starting balance to the target on the date (±5% of the distance is on track), computed server-side in `services/goal_service.py` so there is one source of truth. Routing (`services/routing_service.py`) derives streams, issues and fix options from the same rules; *Fix* applies the best option and returns the previous rules for Undo.
**Reason:** the user wanted several incomes feeding one goal and to use the existing Paycheck category; the explicit entity reuses the real routing mechanism instead of inventing a second one, and keeps old buckets working unchanged (rules with no source still apply to every deposit).
**Rejected / not done:** auto-routing synced paychecks; an Undo that needs server state (the fix response carries the old rules instead); lowering one goal to fund another.
**Known limits:** `features/goals_income_routing.md`.

## 2026-10-05 — A member's Dashboard layout is a server-stored copy of one default; widgets reuse existing endpoints (v0.11.0)
**Approaches considered:** local-only (shared preferences) layouts; a layout per ledger shared by everyone; a per-member row seeded from a default.
**Chosen:** `dashboard_layouts(ledger_id, user_id, layout JSON)`, one row per member per ledger, created only when they customize. The server owns the widget registry and the default (`services/dashboard_service.py`); a stored layout is normalized on read (unknown widgets dropped, unsupported sizes fixed, widgets added in later releases appended hidden). Widgets read existing endpoints (net worth, budgets, recurring, transactions, investments, trips, buckets); only what they could not get (cash flow by month, runway, spending trend, attention) is new in `GET /api/dashboard/overview`. Each widget loads only when visible.
**Reason:** the user wanted a default layout to start from and each member to have their own in the same ledger; server storage follows the member across devices and survives a reinstall, and the registry normalization means a release that adds a widget never breaks a saved layout.
**Rejected / not done:** "Safe to spend" and "Ledger activity" widgets (the latter needs an audit log); a live preview while customizing (the edit view shows each widget's name and description).

## 2026-10-05 — The Home planner computes in the app and takes its rate from a cited weekly survey (v0.11.0)
**Approaches considered:** a server-side calculator; a hard-coded sample rate; manual-only rates; a weekly survey average the member can override.
**Chosen:** maths in `frontend/lib/core/mortgage_math.dart` (pure, tested against independent calculations); the server only stores scenarios and serves `GET /api/home/rates`, which reads the Freddie Mac survey through FRED's public CSV (no key), caches it in `instance_settings` for 12 hours, retries at most hourly, and returns the last good values (marked stale after 9 days) or `null` (invariant 15). The planner starts empty; "Prefill from my ledger" fills estimated gross income (Paycheck deposits over 0.75) and the savings of the goal being saved for the home, and never guesses monthly debts. It lives in the menu beside Budget, not as a tab. Conventional, FHA and VA only; selling a current home was left out at the user's request.
**Reason:** the user asked for a weekly average by default that can be changed and reset, an empty start with a prefill button, and a place in the menu where Budget lives.
**Known limits:** `features/home_planner.md`.

## 2026-10-05 — The release version lives in three places that a test keeps equal (v0.11.0)
**Chosen:** `kAppVersion` (`frontend/lib/core/app_version.dart`), `version:` in `pubspec.yaml` (`0.11.0+11`, the build number rises so an installed app updates in place) and `APP_VERSION` in `backend/main.py` (returned as `app_version` by `GET /api/version`). `frontend/test/core/app_version_test.dart` fails if they differ; Settings shows the app and server versions and flags a mismatch. `API_VERSION` stays `4.0.0`: this release only adds to the contract, so older apps keep working against a newer server (a new app against an older server shows the new screens without data).
**Reason:** the user wanted the version visible in Settings; three unchecked copies of a version drift.

## 2026-10-06 — Bank connections: classify, back off, probe, repair in place, adopt on re-link (v0.11.1)
**Approaches considered:** (a) keep one `status = error` and retry every cycle; (b) Plaid webhooks (`ITEM_LOGIN_REQUIRED`, `PENDING_EXPIRATION`, `LOGIN_REPAIRED`) to react instantly; (c) classify each failure, retry by itself with backoff, probe waiting banks with `item/get`, repair in place with Link update mode. For a link that is gone: (d) add the bank as new and let the member merge; (e) adopt the existing accounts and match stored transactions.
**Chosen:** (c) and (e). A new `health` (plus error code, retry time, consent date) beside the old `status`, `core/plaid_errors.py` as the one table of what each code means, `services/plaid_health_service.py` for the state machine, backoff 5 min to 6 h with jitter, an `item/get` probe every six hours for a bank waiting on the member (it heals itself when Plaid stops reporting the problem), a warning 14 days before consent ends, and a per-bank event timeline (latest 50, changes only). Repair is Link **update mode on the same Item** (`access_token` and no products), so no new connection is used. After a link is removed, **Connect again** offers to take over the old accounts (institution + last digits); the first sync matches stored rows by account, amount, wording and a two-day date window and re-points them, so the member's edits survive and nothing is duplicated.
**Reason:** the member asked that a broken bank never need a new connector and that the app heal itself where it can and guide otherwise. Plaid forbids a silent password/MFA re-login, so "where it can" means transient failures and logins the bank has already fixed; the rest is a clear, one-tap repair.
**Rejected / not done:** webhooks (a self-hosted server usually has no public URL to give Plaid, and a receiver adds an open route and signature checks; polling finds the same problems within hours); adding the bank as new on re-link (duplicate accounts and 730 days of duplicate transactions); matching transactions by a hash (the new link's ids differ, wording and date shift).
**Known limits:** `features/plaid_connection_health.md`. Not run against the live Plaid sandbox in this release.

## 2026-10-06 — Index comparison on FRED data and a deposit-adjusted return (v0.11.1)
**Approaches considered:** index ETF proxies (SPY, DIA, QQQ) through the existing Finnhub key; FRED's keyless CSV (the mortgage-rate source); portfolio value rebased to 100 versus a contribution-adjusted return.
**Chosen:** FRED `SP500`, `DJIA` and `NASDAQCOM` (the Nasdaq Composite), cached in `instance_settings`, five years kept; and the portfolio line as a chained Modified Dietz return from known deposits, with unknown accounts named and left out.
**Reason:** FRED needs no key and no new dependency, and gives the real indexes where ETFs would add fund fees and tracking error; the member chose the Composite and the adjusted return. Comparing raw value would flatter anyone who makes deposits.
**Known limits:** `features/market_benchmarks.md`.

## 2026-11-25 — Money Map: a donut and budget-vs-actual bars in a MoneyMap tab, shared expenses, paycheck details (v0.12.0)
**Approaches considered:** a Sankey cash-flow diagram like Monarch's; a 10x10 grid of blocks; a donut; a separate Budget tab versus folding budgets into one tab; matching a Venmo/Zelle payment to an expense automatically versus only on the member's say-so; counting spending in no budget toward the overall budget or leaving it out.
**Chosen:** a hand-drawn donut (so a slice can carry a pattern as well as a colour) plus bars of each budget category against its budget, in one **MoneyMap** tab between Expenses and Routing (Overview and Budgets sections). Built on the budget snapshot (`services/moneymap_service.py` on `budget_snapshot_service`), so the numbers always agree with it. Layers: Taxes, Fixed bills, Flexible spending, Fronted for others, Savings, Planned not yet spent, Unbudgeted, Left over; they add up to money in exactly. Periods: Month (default), Year to date, Year, with a year picker from the first year with data; a past budget year is complete. A category over its own budget is *covered* while total spending (unbudgeted included) is within the overall budget (the sum of the category budgets), and a real overspend once it is not. Shared expenses are flagged by the member and matched to credits by the member (`expense_repayments`; one credit can repay several expenses and the reverse); a repayment moves attribution between months and categories and never changes Net saved. Paycheck details (gross, tax, pre-tax savings) live on the income source and scale by the net deposits seen in its income category, so the map can start from gross.
**Reason:** the member asked for something more useful than a Sankey and not a copy of Monarch's; the Reddit complaints (Savings is a leftover nobody can drill into, transfers invisible, gross pay missing, totals that do not reconcile, a desktop-shaped chart) are each answered by a layer, a filter or a footer line. Budgets next to the picture of where the money went is what the member said they use most.
**Rejected / not done:** a Sankey diagram; the 100-block grid (dropped for the donut); a "who still owes me" list (the member keeps that in Splitwise); automatic matching (suggestions only, the member confirms every match); a Dashboard swipe widget (withdrawn); a separate overall spending cap (the overall budget is the sum of the categories).
**Known limits:** every total is net of repayments, including `/api/expenses/summary`, the Dashboard and the budget progress screen (found on a phone: they disagreed at first, now locked by tests); `Fronted for others` needs the member to say how much others owe; only one income source per income category may carry paycheck details (refused with a message otherwise); goal deposits count toward Savings only up to what is left after everything else. See `features/money_map.md`.

## 2026-11-29 — Readable transaction names: Plaid's own fields first, then a local tidy-up (v0.13.0)
**Approaches considered:** (1) use the name fields Plaid already returns; (2) Plaid's standalone Enrich API for imports and history; (3) local clean-up rules (prefixes, store and reference numbers, capitals, a few aliases); (4) an AI model for hard cases; a third-party merchant database.
**Chosen:** (1) + (3). `merchant_name`, else a HIGH/VERY_HIGH merchant, marketplace or income-source counterparty, else the cleaned bank text. The bank's wording is always kept as `original_description`, so rename rules (matched on it) and classification keep working. Existing history is tidied only when the member opts in, with a preview and a confirmation, and never a hand-typed, already renamed or rule-covered line.
**Reason:** the sync preferred Plaid's legacy `name` and ignored `merchant_name`; Enrich is billed per transaction and is not on Plaid's free Trial plan (checked on Plaid's docs and pricing pages), and every self-hosting member has their own Plaid account, so it cannot be a default. The member chose options 1 and 3.
**Rejected / not done:** Enrich (paid; revisit as an opt-in), an AI model (weight and reliability for a self-hosted app), a built-in merchant database (the alias list stays tiny and unambiguous; the v0.10.3 decision against a descriptor dictionary stands), merchant logos (not asked for; they load from Plaid's servers).
**Known limits:** `merchant_normalized` stays made from the bank's wording on purpose (recurring grouping must not change); see `features/readable_names.md`.

## 2026-11-29 — Syncing is chosen per account, not per ledger (v0.13.0)
**Approaches considered:** keep the ledger-wide Manual/Auto switch but relabel it; a per-account switch in Settings with a reconciliation step on resume; per-account source rules only for the duplicate case.
**Chosen:** a per-account **Synced / By hand** switch (`accounts.sync_enabled`, `sync_paused_at`), in Settings -> Accounts & syncing, written next to the switch in words. By hand is instant, reversible and keeps the link and history; the sync job skips the account and the app lets it be edited (`AccountModel.is_actively_synced` is the write gate, not `plaid_account_id`). Resuming asks the bank for what happened meanwhile with a date-range fetch (the sync cursor belongs to the whole login and has moved on without this account), offers each typed line that matches a bank line (same amount within 3 days) as Merge (default) or Keep both, and flips back only once the bank answered. The ledger-wide mode, the Expenses-screen toggle and the trip-account mode rule are gone; `ledgers.expense_mode` stays as an unused column and the old endpoints are deprecated (GET derived, PUT refused).
**Reason:** the member's words: "every account gets a toggle ... if it is switched to manual, it will stop syncing; toggled back, it will sync again". The mode hid half the data and changed totals, a mode error; it was also the only thing stopping a hand-kept and a linked copy of one account from double counting, so the per-account state takes that job. Existing ledgers: Manual-mode ledgers' linked expense accounts start by hand (nothing flows until the member decides), Automated ones keep syncing.
**Rejected / not done:** relabelling only; silent merging on resume; fetching with the cursor (it is per login). A bank-linked cash account now counts toward net worth whether synced or by hand (it is real money); a manual-mode ledger with duplicate hand and linked copies could now count both, noted in the release notes.
**Known limits:** `features/account_sync.md`. Never run against the Plaid sandbox (resume is tested with a faked bank, and on a phone against a stand-in bank).

## 2026-11-29 — One Goals tab, and the donut as the chart (v0.13.0)
**Chosen:** the Buckets list (Dashboard) and Routing (own tab) become one **Goals** tab with two views: Goals (each goal with a progress ring and a tick for where it should be today, what funds it, a behind-pace banner) and Income flow (the former Routing screen, embedded, with donuts for the income summary and each income). The Dashboard loses its Buckets tab. "Bucket" and "Routing" are "goal" and "income flow" everywhere a member reads them (the API and code keep their names). MoneyMan's chart is the donut: goal progress bars became rings on the Goals tab, the Dashboard's Goals card and the goal detail. Plain buckets without a target or cap keep just the balance.
**Reason:** two screens and three words (bucket, goal, routing) for one thing; the member approved the merged design and asked for donuts. No backend change.
**Rejected / not done:** a goal sheet with sliders on the card (the existing goal screen already edits funding); converting the Dashboard's budget, runway and savings-rate bars (they are not goal progress).

## 2026-11-29 — Light, Dark and System theme from one palette (v0.13.0)
**Chosen:** `AppPalette` (core/theme.dart) names every colour once for dark and once for light; `AppTheme` role getters answer for the theme on screen, `ThemeBridge` sets it and rebuilds every open screen on a switch (so screens that read a role directly follow), the choice is kept per device and read before the first frame. ~940 literal whites, 8 blacks and 32 hex values were moved onto the roles; `no_literal_colors_test` fails the build on a new one, `theme_contrast_test` checks every pairing (4.5:1 text, 3:1 graphics) in both themes, `theme_rebuild_guard_test` requires pinned headers to notice a theme change. Light-mode status colours are darker than their dark values so they read as text on tints.
**Reason:** the member asked for System/Light/Dark and a check that every colour is accounted for in both. Phone testing found, and the tests now guard, a Dashboard header that kept the old theme, a selected-segment label left at a dark default, an Undo snackbar that was nearly invisible and one that never went away.
**Rejected / not done:** a two-way toggle (ignores the phone's own setting); per-ledger themes; inverting the dark theme for light.
**Known limits:** `features/appearance_theme.md`.

## 2026-11-30 — The Carefree fund is computed, not stored; the app updates from the member's own server (v0.13.1)
**Carefree fund:** a separate entity (`carefree_funds`, `carefree_rates`, `transactions.carefree_fund_id`), not a bucket, so routing invariants and goal logic are untouched. Its balance is top-ups minus tagged expenses, worked out on each read (the idea behind `trip_bucket_service.reconcile`, without the bookkeeping rows), so no write path can leave it wrong. A new monthly amount is a new rate row from the 1st of next month; past months keep theirs. One fund per ledger; orange card and banner when negative.
**Rejected:** storing a running balance (drifts on any edit/import/delete); making it a bucket kind (routing percentages, pace and goal status would all need exceptions).
**In-app update:** the repository is private, so the phone cannot download release assets from GitHub without a token. The release step stages the prod APK into the backend image (`scripts/stage_app_update.py` -> `backend/update/`) and the app updates from its own server (`/api/app-update`), checking a SHA-256 first. Updating in place keeps sign-in and PIN (same package, same key; secure storage survives). Needs the same signing key every release: the build machine's debug key (`~/.android/debug.keystore`).
**Rejected:** GitHub API from the phone (private repo); a token in the app (secret on every device); silent install (Android does not allow it); a store (not wanted).

## 2026-12-01 — The MoneyMap donut is the budget's spending, one slice per budget category (v0.13.3)
**Chosen (the member's direction):** a one-to-one correspondence between the budget and the donut. One slice per budget category that has spending (fixed bills first, then flexible, biggest first), Trips (it is a row in the bars), and one grey Unbudgeted slice for spending in no budget category. Plus a **Left over** slice = money in minus spent (the member's choice; equals Net saved, so money moved to the HYSA still counts as left over, and money pulled from the HYSA counts as money in), shown only when above zero. Nothing else: no Taxes (deposits are net pay), Savings, Fronted for others or Planned. Each slice is exactly its bar's `actual` (so money fronted for others is not carved out until repaid, like the bars), the centre shows money in (the slices add up to it; when overspent they add up to spent and there is no Left over slice, `over_by` and an amber note say so), with "spent of money in" under the donut. Slice colours are the chart palette (eight colours, then the same with lines: sixteen distinct looks); selecting a slice filters the bars to its group. Paycheck gross/tax/pre-tax stay stored on income sources but no longer feed the Money Map.
**Reason:** the categories on the MoneyMap should be the ones in the budget, and nothing the member does not budget or calculate with.
**Rejected:** a Savings slice (breaks the one-to-one rule with the budget), and Left over as cash left in the accounts (it would move when money is transferred to savings, which is not spending); each category's own colour (cannot be guaranteed to read in both themes).

## 2026-12-02 — The server's "today" follows TZ; first run is connect, sign in, PIN, biometric offer (v0.13.3)
**Server clock:** every `date.today()` in the backend now goes through `core/clock.today()`, which reads the `TZ` environment variable (IANA name; unset or unknown = UTC, with a log warning). Found on a phone: the server container was UTC, so on the evening of Nov 30 in California it was already December on the server and MoneyMap, budgets and the Carefree fund jumped a month early. `GET /api/version` reports `timezone` and `server_date`; Settings -> About shows them and warns when the date differs from the phone's. Compose files pass `TZ=${TZ:-UTC}`; the install guide and `.env.example` ask the operator to set it. **Rejected:** having the app send its own date on every request (touches every endpoint); a per-member time zone (one ledger, one clock is enough for a household).
**First run (the member's direction):** connect to the server, sign in (and the forced password change), then create the PIN, then a one-time Enable / Not now offer for fingerprint or face ("You can enable this later in settings."). Before, the PIN came first, with nothing signed in to protect. The splash (logo with a loading bar, centred) replaces the black first frame; the Android launch screen shows the same logo.

## 2026-12-02 — Several Carefree funds per ledger, with an optional limit (v0.13.3)
**Chosen (the member's direction: "multiple carefree spending accounts, later we can limit it to one per user"):** `carefree_funds.ledger_id` is no longer unique; names are unique per ledger; an expense is tagged to one fund (`carefree_fund_id`, picker on the transaction sheet and Add transaction); each fund has its own card, balance, rate schedule and orange state. The limit is a server setting, `CAREFREE_MAX_FUNDS_PER_USER` (0 = none), counted per creating member within a ledger, so "one per user" is a config change, not a migration. The balance stays computed, so nothing about the earlier design changes.
**Compatibility:** apps from 0.13.1 and 0.13.2 know one fund. `/api/carefree` (GET/PUT/DELETE, transactions) now means the ledger's oldest fund and `carefree: true` tags it, so they keep working against a server with several; their create still refuses a second. The new surface is `/api/carefree/funds[/{id}]`; the isolation matrix probes each id route.
**Rejected:** a breaking API change (would strand phones that update the server first); a hard-coded limit.

## 2026-12-03 — Retirement goals total their linked accounts; the donut lists unspent categories; MoneyMap months (v0.13.4)
**Retirement goal (the member's direction: a retirement bucket with a 401k, Roth IRA and traditional IRA should show all three's total; nothing is ever pulled from it):** `buckets.kind` (`standard` default | `retirement`) plus `bucket_account_links(bucket_id, account_id, counted_amount NULL)`. A retirement bucket has no routing rules and no seeds; its `balance` is the sum of the linked accounts' balances (each whole unless `counted_amount` says otherwise, the "unless specified" case), recomputed on every read by `retirement_service.sync_all` (called from `trip_bucket_service.reconcile_all`, which every bucket reader already calls) so dashboard and home totals agree and the history gets an `accounts` row per change. Payments and hand-edited balances are refused. Chosen over a switch on any goal ("mirror accounts") because the member only needs the retirement case and a dedicated kind keeps routing and the earmark caps untouched. **Rejected:** reusing seeds (a seed is a one-time earmark capped by what other buckets earmarked; it would not follow the balance).
**Donut legend:** a budget category with nothing spent yet now has a legend row with $0 (listed after everything else, no slice), so a new category shows up at once. The donut itself is still spending-only.
**MoneyMap Month:** the response lists `months` and the app has a stepper (arrows plus a list of every month with data), like the year chips for the year views.

## 2026-12-03 — Security hardening from a code review of v0.13.4 (v0.13.5)
**Chosen:** every finding of the review that could be fixed without stranding an install. (1) Emailed links use `PUBLIC_BASE_URL`. (2) A password change signs out every other device (`keep_refresh_token` keeps the caller's); a reused refresh token (`refresh_tokens.rotated_at`) ends all the account's sessions after a 15 s retry grace. (3) Sign-in is limited per address (as before, now pruned) and per account (`FailureLimiter`: 10 failures, 15 minutes, separate counts for password and second step), the unknown-username path spends a real hash, an authenticator code works once (`users.mfa_last_step`). (4) The server enforces the forced password change: `get_current_user` answers 403 `password_change_required`; the app shows the un-skippable screen from a global hook, so killing the app no longer skips it. (5) Passwords: 8+ characters, not a well-known one, not the username, not one repeated character. (6) Uploads over `MAX_UPLOAD_MB` (10) get 413. (7) The container drops to uid 10001 after chowning its data folders. (8) The app warns when a plain-http address is not on a private network. (9) Release builds are signed with `android/key.properties` when present.
**Accepted trade-offs:** the per-account lock lets someone who knows a username delay that account's sign-in for 15 minutes; it never reveals anything. The JWT-key length is a start-up warning, not a refusal.
**Left for later (not fixed):** money columns are `Float` (needs a migration to integer cents); the 4-digit app PIN is checked on the phone only; `/api/version` is public (the app needs it before sign-in); dependencies are old and were not audited (`pip-audit` in Jenkins would show it).

## 2026-12-03 — "Ask the bank to re-check" (v0.13.6)
**Found by the member:** a Capital One card showed nothing after Nov 30 while the bank's own app showed newer posted charges; every sync succeeded with zero new. `/transactions/sync` only returns what Plaid already holds; Plaid fetches from the bank on its own schedule, and this app asked it to do nothing more.
**Chosen:** a bank-menu action ("Ask bank to re-check", expense banks only) -> `POST /plaid/items/{id}/recheck` -> `/transactions/refresh`, then a sync at once and two timer-driven follow-up syncs (60 s and 180 s) because the refresh is asynchronous and this app has no Plaid webhook. A refused ask is non-fatal (the sync still runs, `asked: false` + `note`) and never marks the bank unhealthy. One ask per bank per 120 s (in memory; a paid Plaid plan bills each ask). The follow-up sync takes the same lock as the scheduled sync so two syncs of a bank never overlap.
**Rejected:** a webhook receiver (needs a public, authenticated endpoint on every install, far more than this needs); calling refresh from every scheduled sync (a billed call every 30 minutes for every bank); making the app wait and poll (a closed app would lose the follow-up).

## 2026-12-03 — A synced transaction's date is the purchase date (v0.13.6)
**The member's direction:** the app should show the date of the transaction. Plaid sends `date` (posted; for a pending line, when it happened) and `authorized_date` (when the bank authorised it, usually the day the card was used; not always present). Plaid's own docs prefer `authorized_date` for display. A charge made on the 30th that posts on the 1st landed in the wrong month.
**Chosen:** `transactions.date` = `authorized_date` or else `date` (`plaid_sync_service.purchase_date`); a new nullable `transactions.posted_date` keeps the settle date (NULL while pending and for hand-typed/imported lines); the API returns `posted_date` only when it differs and the transaction sheet says "· posted <date>". Everything that reads `date` (lists, budgets, MoneyMap, trips) follows with no further change.
**Existing rows:** the migration clears each expense bank's sync cursor once, so the next sync re-reads history; `_correct_date` then moves a stored line to the purchase date only while it still holds exactly the bank's posted date (a date the member changed by hand stays) and stamps `posted_date`. Same safe re-read as "Re-categorize"; dedup and exclusions still apply. The re-link twin matcher tries both dates because old rows hold the posted one.
**Rejected:** keeping the posted date and showing the other as a note (the member wants the purchase date everywhere, and a month boundary would still be wrong in totals); a backfill script on the server (the cursor re-read needs no extra step for self-hosters).


## 2026-12-03 — v0.14.0 is a minor release: spread, a redesigned Invest tab, generic banks and brokers (was v0.13.7)
**Approaches considered:** (a) ship the spread feature alone as v0.13.7 and the Invest redesign later; (b) fold both into one release; (c) also split server and app versions so either can ship alone (server-only image keeps the staged APK; app-only APK dropped into a data folder the server prefers over the baked-in one).
**Chosen:** (b), and keep server and app released together (one version, one tag, APK staged into the image; `app_version_test.dart` stays). Invest becomes Savings (HYSA & cash | Investments), Retirement (put in, converted, growth; 2025 for retirement, 2026 for the rest) and optional Stock comp. Any account or position can be tagged to a group (position beats account), replacing the single "My cash account" role. Banks and brokers are supported generically: Plaid's own fields first, then editable per-broker wording rules, then the member's remembered correction; transfers between own accounts are matched by structure (amount out and in within days), not by bank text. Plan: `docs/planned/v0.14.0.md`.
**Reason:** the member wants one coherent release and no version matrix to manage; the additive API rule (same major keeps working) already lets an older app talk to a newer server.
**Rejected:** independent server and app releases (the member declined; the APK only reaches phones through the server image anyway); hard-coding more brokers' wording before seeing real rows from them.
**Also decided:** after an app upgrade the phone keeps only the latest downloaded APK (older ones deleted; today they are only deleted when the next download starts).

## 2026-12-03 — How spread and the Invest tab are built (v0.14.0)
**Spread:** a row per spread expense (`expense_spreads`: transaction, start month, months); reports read shares, the transaction and balance are never altered. Shares are whole cents (last month takes the odd cents). A refund is a repayment link; net = |amount| − repaid, and every month's share is computed from the net, so past months shrink too. Fully refunded = status "refunded", listed as finished and never as "next up". "Next up" lists only merchants that charged more than once (a laptop bought once is not renewing). A found charge opens the sheet pre-filled; it is never spread in one tap (the member asked that start month and months always be chosen).
**Invest:** grouping is the member's tag (account or position, position wins), never per-broker code; Plaid fields and names only *suggest*; a per-ledger rule decides whether money market funds place themselves. Retirement growth = end − start − put in − converted in + converted out, with typed anchors only where Plaid has no history (never guessed). Transfers between own accounts are matched by amount and date; only confirmed links change what counts as spending, and unlinking restores it (`prev_out_kind`/`prev_in_kind`).
**Test world:** a simulated household (`seed_test_world.py`, port 2224) writes banks through the app's API and brokerages directly the way a sync leaves them; Plaid retired its Development environment, so real Plaid testing is Sandbox only (`seed_plaid_sandbox.py`, unrun).
**Rejected:** a single "My cash account" role (replaced by tagging); hard-coding more brokers' wording before seeing real rows; one-tap spreading from a found charge.

## 2026-12-07 — Keeping dev and prod apart (v0.14.1)
**Found when the member asked whether test code ships:** the v0.14.0 image held the test suite, dev requirements, coverage/lint caches, a local `logs/app.log` (only migration lines, no private data) and both seed scripts; every hand-built image served a September web build from `backend/web_app/` (git-ignored, never rebuilt by the manual release steps); the dev app offered the production APK as its update.
**Chosen:** an allowlist `.dockerignore` (a blocklist silently ships whatever it did not foresee, and `*.db`-style patterns only match the top level); one `build_release.sh` that rebuilds web and APK from the checkout; `check_prod_image.sh` on contents, versions and boot, run by the script and by Jenkins; `AppUpdater.supported` false for the `dev` flavor.
**Rejected:** a multi-stage Flutter build inside the Dockerfile (tried earlier, see the Dockerfile's comment); relying on release checklists alone.

## 2026-12-11 — Navy theme and one set of UI rules
**Approaches considered:** (a) swap only the blue-violet colour values; (b) swap the colours and also settle the shared UI rules an unslop audit found broken.
**Chosen:** (b), at the member's request. Navy replaces blue-violet in both themes (light is grey-white, not white); teal stays. Rules for new screens: sentence case (no all-caps labels); type sizes 11/12/14/16/20/28/36 in weights 400-600; spacing on a 4px grid; radii 4/8/12/16 or pill; flat cards with hairline borders (amber/red borders only for warnings); tabs and segments mark the selected one with the teal tint (`AppTheme.selectedFill`, track `trackBorder`); `brand` is a fill colour, words and icons use `brandText`/`brandLight` (deep navy is unreadable as text on dark).
**Reason:** each screen had its own tab, label and card style, which made the app read as assembled rather than designed.
**Kept on purpose:** violet data colours and user-pickable category colours (they tell data apart); whole dollars on dashboard summary tiles; the Expenses add button as a floating button that hides on scroll.

## 2026-12-11 — No floating buttons; errors in plain words; narrow web uses the app layout
**Found by testing on an Android phone (3-button and gesture navigation, light and dark) and in a browser:** the Expenses add button covered the next-month arrow and the Invest "Add holding" button hid the account chips on tall phones; raw `DioException` text reached screens (Sync on the test world); a narrow browser window got the wide top bar and its links ran off the edge.
**Chosen:** adding lives in the app bar (`add-transaction`, `add-holding` keys), so there are no floating buttons; every user-visible error goes through `errorText(e)`; the web top bar only shows at 768 px and wider, narrower windows get the bottom tabs and the drawer (with Log out where the app has Lock now); selected chips, tabs and segments share one tint (`selectedFill`); a negative Net is red.
**Supersedes:** the "Expenses add button as a floating button that hides on scroll" line in the entry above.
**Checked, nothing to fix:** keyboard open/close and field switching in gesture and 3-button mode (layout restores, nothing under the bars); the bottom bar clears the gesture hint.

## 2026-12-11 — PDF statements: read by column position, check against the statement's own balances
**Approaches considered:** (a) keep adding per-bank regex wrappers (Chase, Capital One, ...); (b) one layout-aware engine that reads word positions, finds the header columns (date, post date, description, money out, money in, amount, balance, reference) and the section a row sits in, and does not depend on who issued the statement; (c) OCR plus an LLM read.
**Chosen:** (b), in `services/statement_parsers/` (`layout.py`, `tokens.py`, `summary.py`, `engine.py`, `universal.py`). After reading, the rows are checked against the statement's printed opening and closing balance (bank: opening + net = closing; card: previous - net = new balance). The engine adds interest and fee rows that appear only in the summary, and flips the sign convention when that makes the totals match. The result carries `confidence` (high/medium/low), a `reconciliation` block, `skipped_lines` and the period. The expenses import endpoint refuses `apply=true` with 409 when the totals do not match unless `accept_unverified=true`, and the app shows the gap with a confirmation box. The old line reader stays as a last resort and is marked low confidence. Investment statements are refused (they have holdings, not spending).
**Reason:** "no errors on any statement" cannot be promised, but "no silent errors" can: a missing, doubled or wrong-sign row changes the balance, so the check catches it. A generated corpus (`tests/statement_corpus/`, 15 layouts x 3 start dates, exact match required) measures the reader without storing anyone's real statement.
**Left for later:** scanned (image-only) PDFs need OCR, which would add tesseract to the backend image (image size is a goal, see backend-slimming).

## 2026-12-19 — The Plaid secret in compose can be locked with a passphrase that the admin types in the app (v0.15.0)
**Approaches considered:** (1) encrypt `PLAID_SECRET` with `APP_ENCRYPTION_KEY` and let the server decrypt it at start; (2) lock it with a passphrase the admin types in the app after each start; (3) no env var at all, enter the keys in the app only (already supported: stored Fernet-encrypted in the database).
**Chosen (the member's direction: "give both options"): (2) and (3), plus the old plain `PLAID_SECRET` still working.** `scripts/encrypt_plaid_secret.py` prints `PLAID_SECRET_ENC=mm1.<salt>.<token>` (scrypt N=2^15 -> Fernet, `core/secret_box.py`); the server starts with the secret **locked**; `POST /api/admin/plaid-instance/unlock` (admin only) opens it into process memory (`core/plaid_client`), never to disk or a log; a restart locks it again; five wrong passphrases pause unlocking for a minute. A locked default ledger raises the same "isn't set up" 400 as a ledger with no keys, so the health/scheduler path (invariant 16) does not retry a locked bank. A plain `PLAID_SECRET` wins when both are set.
**Reason:** the backend needs the plaintext secret to call Plaid, so "the app decrypts it" can only mean something the server does; and `APP_ENCRYPTION_KEY` lives in the same environment as the value, so option (1) hides it from nobody who can read the compose file.
**Rejected:** (1) as the protection (security theatre, kept out of the docs); a `$`-separated sealed format (Docker Compose expands `$name` inside a `.env` value and would silently corrupt it: the format is dot-separated and a test fails if it ever contains `$`, a quote, a space, `#` or a backslash); storing the passphrase or the unlocked secret anywhere on disk.

## 2026-12-19 — Release v0.15.0 carries the unpublished v0.14.1 and the statement reader
**Chosen (the member's direction):** one release, v0.15.0, made of everything on `feature/statement-parser` (statement reader and its balance check, the navy look, dev/prod separation, web fixes) plus the locked Plaid secret and a README rewritten to be followed from scratch. v0.14.1 was never published, so it is folded in rather than tagged separately.
**Reason:** the branch was built on top of v0.14.1; tagging both separately would publish an image nobody had tested alone.

## 2026-12-21 — Money added to a Carefree fund from an income stream; the fund is an expense of its own in the monthly budget (v0.16.0)
**Chosen (the member's direction):** "Add money" is a separate button on a fund's card (the fund's screens are unchanged): pick an income stream and take dollars or a percentage of what it brought in that month; several funds may share a stream while it has money. What is set aside shows as a special expense in the monthly budget. Answers to the open questions: tagged spending leaves its category (the set-aside is the expense; counting both would count the same dollars twice); earlier months are unchanged (this month onward); an overspent fund is charged to the month it happens in and recouped by later top-ups.
**How:** `carefree_additions` rows (fund, stream, month, dollars, percent typed, note); balance stays computed (top-ups + additions − tagged spending). `carefree_funds.budget_from` is the first month the fund counts in the budget (the upgrade month for funds that existed; the start month for new ones). `carefree_service.month_charges` works the Carefree line out per month on read (set aside, plus overspend measured against what was set aside since `budget_from`, so the total charged is always the larger of set aside and spent); `leaving_ids` lists the tagged expenses the budget views skip (`budget_snapshot_service._actuals`, `budget_service._spent_by_category`; Money Map reads the snapshot). A stream is an income source or an income category: income sources can only be made on hand-entered accounts (found on the test world, where the paycheck lands in a bank-synced account), so a category with deposits that month is offered too. A source's money for a month is the income deposits in its account (narrowed to its income category), because income transactions are not tied to a source; a category's is every income deposit in it.
**Rejected:** earmark-only with no budget effect (the member wanted it in the budget); counting tagged spending in its category as well as the set-aside (double count); recomputing past months (history would shift); storing a charge row per month (drifts on any edit); a stream's `monthly_amount` as the pool (money that has not arrived cannot be set aside).
**Accepted divergence:** the Expenses list/summary and Dashboard cash flow still show every purchase, so their spending total can differ from the budget's by the Carefree line.

## 2026-12-21 — v0.15.0 is folded into v0.16.0
**Chosen (the member's direction: test, release, push the image and APK once the feature was in):** v0.15.0 was never tagged, so one release, v0.16.0, carries the statement reader, the locked Plaid secret, the README rewrite and Add money. The v0.15.0 release notes became `docs/releases/v0.16.0.md`.

## 2026-12-22 — The backend image is published for Intel/AMD and ARM; a laptop/PC hosting guide (v0.16.1)
**Chosen (the member's direction: "this should run on mac, windows on snapdragon, intel and AMD, all platforms"; build it on this laptop; ship as a patch release):** one tag, two platforms (`linux/amd64`, `linux/arm64`). `scripts/build_release.sh` runs `docker build --platform linux/amd64,linux/arm64` (buildx plugin, QEMU for the ARM half, Docker's containerd image store) and `scripts/check_prod_image.sh` runs once per platform (`CHECK_PLATFORMS`). `docs/RUN_ON_A_LAPTOP.md` is the step-by-step hosting guide for Windows, macOS and Linux (install Docker, compose + `.env`, firewall, start at boot, keep awake); the README has a short section pointing to it.
**Reason:** up to v0.16.0 the image was amd64-only, so Apple-silicon Macs and Snapdragon PCs ran it through emulation. Every dependency in `requirements.txt` has an aarch64 wheel, so the Dockerfile needed no change.
**Jenkins:** its agent has plain `docker build` and no buildx, so its release stage would publish an amd64-only image over the two-platform one. It now does nothing when the tag already exists in the registry. A release is published from a laptop with `scripts/build_release.sh`, as before.
**Rejected:** overwriting the published `v0.16.0` tag (a released tag is never replaced); leaving ARM to emulation.
**Not verified by the author:** the Windows and macOS steps in the guide and the image on real ARM hardware (the ARM image was run only under QEMU on Linux).

## 2026-12-22 — Money for a Carefree fund can come from an earlier month's income (v0.16.2)
**Chosen (the member's direction: "I want incomes from previous months as well, just show all income streams and let the user choose"):** the Add money sheet has a month stepper (this month, back as far as wanted) and lists every income stream for the chosen month, with what is left in it. A new `carefree_additions.income_month` records the month whose income was used (NULL = `month`, for older rows); `month` stays the month whose budget it is an expense in, and that is **the month it was added**. Each (stream, income month) is its own pool, shared by funds as before.
**Reason:** budgets of earlier months are not changed (the v0.16.0 decision: "this month onward"), so setting aside October's bonus in December is a December expense. Making `month` mean both would have either blocked earlier income (the old rule) or rewritten an earlier month's budget.
**Also changed:** income categories with no deposits that month are listed too ("show all income streams"), so the stream list is longer; the API's `month` now means the income month and a past `month` no longer back-dates the budget (the app never used that).
**Rejected:** charging the budget of the income's month (rewrites history); a flat list of every stream-and-month with money left (unbounded as months pass).
**Downgrade:** puts an addition taken from an earlier month's income back in that month, so no stream is overdrawn.

## 2026-12-23 — Visual refresh: a bundled typeface, raised selected states, quieter chips and notices (feature/ui-refresh)
**Chosen (the member's direction: "use all UI/UX plugins and skills, make it look modern, do not break anything, show me the web view"):** a change from the theme outward, no behaviour or route touched. IBM Plex Sans (400/500/600, bundled in `assets/fonts`, Latin only, ~65 KB a weight; its digits are all one width, so no tabular-figures feature is needed). Selected tab/segment = a raised pill (`AppTheme.selectedFill`: white in light, the highest surface in dark) on a quiet track, replacing the grey-teal tint. Filter chips (`AppChip`, `ChipThemeData`) are hairline pills, brand-tinted when on. Notices share `widgets/app_notice.dart` (neutral card, hairline, small tinted round icon); the inline warning boxes use `AppTheme.tinted(colour)` (a pale tint laid on the card surface: a translucent colour laid on the page turned beige in light). Cards: one 16px radius, a hairline and a one-pixel lift in light (`AppTheme.lift`). Light palette: page `#E8EBF0`, cards `#F9FAFC` so cards separate while staying grey-white (the 2026-12-11 "light is not white" decision stands). Web top bar: a 2px underline marks the active link. Sign in on windows 900px+: a brand panel beside the form. `canvasColor` is set to the surface (Material's default is a lavender-white that any colourless `Material` paints).
**Reason:** the 2026-12-11 pass fixed the rules but the app still read as default Material: one default typeface, tinted selection, heavy chips, beige warnings. Found with before/after captures of the real web build (Playwright) and an Android phone, in both themes.
**Rejected:** a 12-column dashboard grid and a wider content column (structural, and the card widths are user-customisable); a gradient or glow brand moment (the project's rule is flat); replacing every ad-hoc card with `AppCard` (too wide a change to verify without breaking screens); claiming the web app is free of outside requests (see below).
**Found, not changed:** the web app still requests CanvasKit and a fallback Roboto and a symbols font from Google's CDN on every load, and Plaid's Link script from `cdn.plaid.com` in `web/index.html`, so "nothing leaves your network" in the README is not true of the web app's browser. The sign-in panel therefore says only that data is stored on the member's server.
**Checks:** 899 app tests (text-fit tests now measure with Plex via `test/helpers/fonts.dart`), analyzer unchanged, every main screen opened on the web and on the phone in light and dark.

### 2026-12-23 - Visual refresh: follow-ups from the cloud review
- **Found by the review, fixed:** the web top bar overflowed between 768 and ~900px and pushed the account menu off-screen (links now scroll inside an `Expanded`, and under 900px drop their icons and tighten); the wide sign-in's brand panel overflowed in short windows (split layout only when height >= 480); `fontFamily` was missing on ListTile, SnackBar, AlertDialog body and NavigationRail text styles, on `_HeroStat` (`RichText` -> `Text.rich`) and on the routing diagram's `TextPainter`; the net-worth stat tiles cut a six-figure change to "+$123,4..." on a 360px phone (now `FittedBox`, with a test); duplicated selected-fill / lift values in `_build`, an unused `AppTheme.track`, identical-branch ternaries, and a misplaced dartdoc.
- **Rule worth keeping:** a Material widget that wraps its child in a fresh `DefaultTextStyle` takes the font from the theme's TextStyle, not from the ambient theme, so every component TextStyle in `_build` carries `fontFamily`.

## 2026-12-23 — The web app contacts no outside server on a normal visit (v0.16.4)
**Chosen:** build the web app with `--no-web-resources-cdn` (CanvasKit and the fallback Roboto ship in `backend/web_app`); bundle a 2.5 KB subset of Noto Sans Symbols 2 (OFL) for the three symbols Plex lacks (U+25CF, U+25B2, U+25BC), tried through `AppTheme.fontFamilyFallback`; load Plaid's Link script from `cdn.plaid.com` only when a member starts linking a bank (`ensurePlaidScript`, called after the link token is fetched), instead of a `<script>` tag in `index.html`.
**Why:** the v0.16.3 network check showed every page load fetched CanvasKit, Roboto and Noto Symbols 2 from Google and Plaid's script from Plaid, which made the README line "Nothing leaves your own network" untrue for the web app, just before the repo goes public.
**Rejected:** self-hosting Plaid's script (Plaid requires it be loaded from Plaid); pointing `fontFallbackBaseUrl` at a local folder (it would draw tofu for any emoji or non-Latin text a member types, where today the browser fetches a fallback font); replacing the triangle glyphs with icons (tests and screens read them as text).
**Left as is, and written in the README:** emoji and non-Latin text still fetch a fallback font from Google when typed into a name.
**Checks:** Playwright network log from login to dashboard lists no non-local request; a browser test (`--platform chrome`) shows no Plaid script at start, one after two calls, and a readable failure with the script removed when offline.


## 2026-12-24 — Branch rulesets applied on the public repo
**Approaches considered:** org with a reviewer team vs. personal account; required code owner review vs. plain approval; empty bypass list vs. admin bypass.
**Chosen:** rulesets on `dev` and `main` (PR, 1 approval, stale approvals dismissed, `pr-target` required, no force push or deletion); code owner review off; only the admin can merge (`update` rule), bypassing from a pull request only; `pr-target` also requires `feature/`, `bugfix/` or `patchfix/` into `dev`.
**Reason:** the owner's choice. With a single reviewer, an empty bypass list would block all of the owner's own pull requests.
**Known limits:** the admin bypass also covers the required check. A pull request can edit the workflow it is checked by, so review workflow changes. Supersedes 2026-09-26 "Staying private".

## 2026-12-29 — Card payment pairs are worked out, not stored (#11)

**Decision:** `card_payment_service` pairs the hidden bank line with the hidden card line on each read; nothing is linked or re-kinded
without the member tapping.
**Why:** A stored link would need the confirm/reject/unlink machinery transfers have, for a pairing that has only one sensible answer.

## 2026-12-29 — A bank update never changes a line's kind; only card payments are hidden (#7, #8)

- `plaid_sync_service._apply_bank_update` keeps the kind unless the amount's sign flips. A posted charge with a
  `pending_transaction_id` takes over the pending row (edits, sharing, tags and links survive); removals are applied after
  every page, so the pending row is never deleted first. No "member edited this" column was needed.
- "Autopay" / "DES:PAYMENT" wording hides a bank line only when a card issuer is also named
  (`expense_import_service.is_card_payment`), or when Plaid says `LOAN_PAYMENTS_CREDIT_CARD_PAYMENT`. Rows already hidden
  are not rewritten.

## 2026-12-29 — Contribution limits ship in the code; cards follow the ledger's accounts (#10)

- IRS figures are a dict in `contribution_limits_service` (no IRS API exists, and the IRS limits page lagged the 2027
  announcement, so it is not scraped). Members can correct a figure per ledger.
- A card appears only when money went into one of its accounts this year or last, or the member asked. Unknown is never 0.
- Additive routes only, so `API_VERSION` is unchanged; an app talking to an older server shows no section.

## 2026-12-29 — What a screen offers follows what the ledger holds (#9)

**Decision:** The server answers what exists (`GET /api/invest/sections`, `kinds_present` on the expense summary) and the app offers only
those sections and tabs. Presence ignores date ranges and account filters, so a tab does not vanish because a month is empty.
**Why:** Deciding in the app would need every account and every transaction fetched first, and the two would drift.

## 2026-12-31 — The dashboard measures spread expenses the way the Expenses summary does (#19)

**Decision:** `dashboard_service.cash_flow` takes spread expenses out of the dated rows and adds their monthly shares
(`spread_service.expense_total_in_range`) to the month, 30-day and 90-day figures.
**Why:** It counted the whole charge on the day it was paid, so a month on the chart differed from Expenses and Budget.

## 2026-12-31 — Synced loans are left out of net worth; a huge percent change is not shown (#21)

- Loans are not supported yet, so every Plaid loan subtype is excluded, the same as mortgages and student loans.
  Only the subtype is stored, so a PayPal credit account still looks like a PayPal cash balance.
- `netWorthChange` drops the percent when the change is over ten times the starting figure. The dollar change stays.

## 2026-12-31 — A bank linked twice leaves the repeated accounts unticked (#23)

**Decision:** The account picker marks an account another working connection to the same institution already added (`duplicate_of`):
same last digits and subtype, asked from that connection, or the account's name when it cannot answer. The app leaves it unticked and
says why; it is not blocked, because two people can hold look-alike accounts at one bank. A link with nothing new offers to drop itself.
A new link is also synced at once.
**Why:** Every account was preselected, so linking a bank again doubled it in net worth.
