# Review Rejection Log

<!-- Append one entry per violation/ruled-out approach — code review catches, reverted changes,
     patterns tried and abandoned. Never edit past entries. -->
<!-- Format:
## YYYY-MM-DD — <PR#/branch> — <what was wrong>
**What was wrong:** <description>
**Rule violated:** <invariant or convention, if any>
**File:** <path:line if known>
**Caught by:** <code review / test failure / manual verification>
-->

## 2026-09-12 — on-device QA pass (dev flavor, dev backend) — login error message masked server errors
**What was wrong:** `login_screen.dart`'s `_submit()` caught every `ApiService().login()` failure
(any `DioException`, regardless of status code) and always showed "Could not sign in. Check your
username and password." A genuine 500 from the backend (see this session's finding: the dev
backend's SQLite file was non-writable, so login 500'd on the `refresh_tokens` insert *after*
password verification succeeded) rendered identically to a typo'd password, hiding a real
server-side outage behind a credentials-shaped message.
**Rule violated:** No formal invariant, but a general "surface what actually went wrong" QA
expectation — the same class of masking would apply to any screen that collapses all
`DioException`s into one hardcoded string.
**File:** `frontend/lib/screens/login_screen.dart` (`_submit`'s catch block; fixed by adding
`_describeLoginError()` which branches on `DioException.response?.statusCode`: 401 → bad
credentials, 5xx → server-error message, no response → connectivity message).
**Caught by:** Manual on-device verification (physical Android device via adb, dev flavor app
against a real dev backend) — reproduced the underlying 500 independently with `curl` against
`/api/auth/login` before tracing it to the frontend's blanket error message.

## 2026-09-12 — on-device QA pass — LoginScreen had no Navigator ancestor (crash on invite link, MFA login broken)
**What was wrong:** `widgets/app_lock.dart`'s `AppLock` renders `LoginScreen` as a bare `Stack`
sibling of the app's real `Navigator` (`widget.child`), and `widget.child` is only mounted once
`_everUnlocked` is true. Tracing the state machine: `_needsLogin=true` is never set at the same
time as `_everUnlocked=true` (`_onAuthChanged` sets both `_needsLogin=true` and
`_everUnlocked=false` together; `_init()`'s cold-start paths agree). So `LoginScreen` never has a
`Navigator` anywhere above it in the tree. `showDialog`/`Navigator.push` calls inside it —
`_openInviteEntry`'s invite-link dialog, and `_submit()`'s push to `MfaChallengeScreen` on an
`mfa_required` response — throw `Navigator operation requested with a context that does not
include a Navigator`, an unhandled exception that killed the whole Flutter session. Net effect:
**MFA login was completely broken** for any user who hadn't already unlocked the app once this
session (not just the invite-link entry point, which is what surfaced it first).
**Rule violated:** No formal invariant. Found in the same on-device QA pass as the login
error-masking entry directly above — this one is a widget-tree/runtime issue that unit or widget
tests on `LoginScreen` in isolation wouldn't catch, since it only manifests through `AppLock`'s
real composition of the screen at runtime.
**File:** `frontend/lib/widgets/app_lock.dart` (the `_needsLogin` branch of `AppLock.build()`).
Fixed by wrapping that branch in a local `Navigator(onGenerateRoute: ...)` so `LoginScreen` (and
anything it pushes) has one to resolve against.
**Caught by:** Manual on-device verification — tapping "Have an invite link?" on a physical
Android device crashed the app ("Lost connection to device" in the `flutter run` log) with a full
stack trace pointing at `_LoginScreenState._openInviteEntry` → `showDialog` → `Navigator.of`.
Fixed, then re-verified on-device: dialog opens, accepts a token, pushes `AcceptInviteScreen`,
shows "This invite link isn't valid." for a bad token, back arrow returns cleanly to Login.
**Follow-up verification (same session):** the MFA-login path itself — the more severe half of
this bug — was separately confirmed end-to-end on-device: enrolled TOTP MFA via
`settings_screen.dart` (computed live TOTP codes locally with `pyotp` against the enrollment
secret, no separate authenticator app needed), logged out, logged back in with `mfa_required`,
and watched `MfaChallengeScreen` push and render correctly instead of crashing. Verifying a
code completed the login and reached the PIN-lock layer normally.

## 2026-09-12 — on-device QA pass — `add_bucket_screen.dart` full of corporate-jargon copy
**What was wrong:** Every other screen in the app uses plain, direct copy ("Bucket name",
"Starting balance (optional)", "Add new account"), but `add_bucket_screen.dart` was written with
bizarre corporate-jargon strings instead: "Configure targeted holding vector settings.", "Target
Destination Paradigm", "Single Anchor Account" / "Map a specific percentage of a single repository
node", "Multi-Account Split Matrix" / "Distribute incoming allocation layers across multiple nodes
by %", "Primary Anchor Institution", "Select destination repository target" (a validator error
users would actually see), "Distribution Mapping Vector", "Add Vector Node". Confirmed via `grep`
that this was real hardcoded source (not dynamically rendered/injected), and a second repo-wide
`grep` confirmed it was isolated to this one file.
**Rule violated:** No formal invariant, but a clear tone/consistency break from every other screen
in the app.
**File:** `frontend/lib/screens/add_bucket_screen.dart`. Rewrote to plain language matching the
rest of the app: "Set up how deposits route into this bucket.", "Allocation type", "Single
account" / "Route a percentage of one account into this bucket", "Split across accounts" / "Route
a percentage from each of several accounts", "Account", "Select an account", "Account splits",
"Add account".
**Caught by:** Manual on-device verification — opening "Add new bucket" during the broader QA
sweep (unrelated to the Trips feature work this session was otherwise focused on).

## 2026-09-13 — targeted security review of auth/MFA/admin surface (Phase 3 of MVP readiness)
**Scope reviewed:** `core/security.py`, `services/auth_service.py`, `core/auth_deps.py`,
`core/rate_limit.py`, `routers/admin_ops_router.py`, `services/invite_service.py`, refresh-token
rotation/revocation.

**Confirmed and fixed — no rate limiting on `/api/auth/login` or `/api/auth/login/mfa`.**
`core/rate_limit.py` only ever guarded the invite routes; brute-force password guessing and TOTP
code guessing against these two endpoints were completely unthrottled. Fixed by adding a second
`SlidingWindowLimiter` (`_login_limiter`, 20 requests/60s per source IP) shared across both routes
(one budget, not two — a credential-stuffing/TOTP-guessing attacker works both steps of the same
flow) via a new `rate_limit_login_routes` dependency, applied to both. Higher ceiling than the
invite limiter's 10/60s since several household users behind one NAT'd IP, or one user mistyping a
password/TOTP code a few times, is a normal case here — not an edge case to punish. Test:
`tests/test_auth.py::test_login_routes_are_rate_limited`, kept last in the file (mirrors
`test_invites.py`'s equivalent) since it shares the module-level limiter's budget with every other
`/login` test above it within the same 60-second window.

**Reviewed and ruled out (no change made):**
- **Username enumeration via response timing** — `auth_service.authenticate_user` returns 401
  immediately (no argon2 hash computed) when the username doesn't exist, vs. a real
  `verify_password` call (which takes measurable time) when it does — a timing side-channel that
  could reveal which usernames exist. Not fixed: this app has no public registration and no
  self-hosted instance realistically exposes its user list as a secret worth defending server-side
  timing for (the invite/user-management flow already assumes admins know their own household's
  usernames). Revisit only if this app ever gains multi-tenant/public-facing deployment.
- **Refresh token rotation** — already correct: `refresh_access_token` revokes the used token and
  issues a fresh pair, so replaying a stolen-then-used refresh token fails closed (`revoked_at` is
  set). No change needed.
- **Admin password-reset session invalidation** — already correct and already tested
  (`test_admin_reset_password_revokes_existing_sessions`): resetting a user's password via admin
  bulk-revokes all of that user's outstanding refresh tokens in the same transaction.
- **MFA recovery codes / TOTP secret storage** — recovery codes are hashed at rest
  (`hash_recovery_code`, one-time use via `used_at`), TOTP secrets encrypted at rest
  (`core/crypto.py`'s Fernet key). No change needed.
- **CORS / cookie auth** — `allow_credentials=False` with `allow_origins=["*"]` is safe specifically
  *because* this app has zero cookie-based auth (bearer tokens only, read from a header the browser
  never attaches automatically) — already documented in `main.py`'s own CORS comment. No change
  needed.

## 2026-09-13 — on-device native APK QA pass — new accounts silently ignored their own type picker for is_investment/is_liability
**What was wrong:** `add_account_screen.dart`'s "Account type" selector lets a user pick 401k, Roth
IRA, Stocks, or HSA (visually distinct icons, clearly investment-flavored) or Credit Card
(clearly a liability), but `_submit()` only ever sent `name`/`type`/`balance` to
`POST /api/accounts` — never `is_investment`/`is_liability`. The backend schema
(`schemas/account.py`) defaults both to `False` when omitted, so **every account created through
this screen with an investment or liability type silently got neither flag**: a "401k" account
was invisible to the entire Investments feature (`services/investment_service.py` gates
`add_lot`/holdings-list/"Add holding" on `AccountModel.is_investment == True`, so the user hit a
confusing "Create an investment account first" wall despite having just created what looked like
one), and a "Credit Card" account's balance silently counted as an asset toward net worth instead
of a debt (`is_liability` flips the balance sign in `account_service.py`/dashboard math). This is
exactly the invariant #6 scenario CLAUDE.md calls out ("verify these flags before writing
balance-mutation logic") — except the violation was upstream of the backend entirely, in the
frontend never forwarding user intent that its own UI had already collected.
**Rule violated:** Invariant #6 (`is_investment`/`is_liability` change how balance is interpreted)
— violated by omission, not by wrong logic.
**File:** `frontend/lib/screens/add_account_screen.dart` — the `_types` list gained
`isInvestment`/`isLiability` fields (401k/Roth IRA/Stocks/HSA → `isInvestment: true`; Credit Card
→ `isLiability: true`; Checking/Savings/HYSA → neither), and `_submit()` now looks up the selected
type's flags and includes them in the `createAccount` payload.
**Caught by:** Manual on-device QA on the native Android APK (not the earlier web-build pass,
which didn't happen to exercise creating an investment-typed account) — created a "Test" 401k
account through the app, then hit "Create an investment account first" on both "Add holding" and
"Import from Fidelity" despite the account existing; confirmed via `GET /api/accounts` that
`is_investment` was `false`. Fixed, rebuilt the APK, and re-verified end-to-end: a fresh Roth IRA
account created through the app correctly showed `is_investment: true` via the API and immediately
unblocked the Investments portfolio view; a fresh Credit Card account correctly showed
`is_liability: true`. No new automated test added — the existing frontend test suite has no
Dio/ApiService mocking infrastructure to assert on an outgoing request payload without a real
network call, and this was caught and verified via direct on-device + API round-trip testing
instead, consistent with how other on-device-only findings were handled earlier this session.

## 2026-09-13 — on-device native APK QA pass — price-key bottom sheet overflowed under the keyboard
**What was wrong:** `widgets/price_key_prompt.dart`'s `_PriceKeySheet` (the "Connect live prices"
bottom sheet shown when a price API key isn't configured yet) wrapped its content in a bare
`Padding > Column(mainAxisSize: MainAxisSize.min)` with no scroll behavior. The sheet's `TextField`
has `autofocus: true`, so the keyboard opens immediately on show, shrinking the available height by
the keyboard's height; the column's natural content height (icon+title row, two paragraphs of
copy, the text field, "Save & connect", and "Not now") exceeded what remained, producing a
visible-in-debug-builds `RenderFlex overflowed by 8.1 pixels` yellow/black hazard-stripe banner
that covered the "Not now" button. Reproduced twice, identically, on the real device (once via
Investments' refresh icon, once via Settings' "Add key").
**Rule violated:** No formal invariant — a standard Flutter pitfall (`showModalBottomSheet` +
`autofocus` + no scroll wrapper) rather than a business-logic bug.
**File:** `frontend/lib/widgets/price_key_prompt.dart` (`_PriceKeySheetState.build`). Fixed by
wrapping the `Column` in a `SingleChildScrollView` (keeping the same `padding`) instead of a bare
`Padding`, so content that doesn't fit above the keyboard scrolls instead of overflowing.
**Caught by:** Manual on-device QA on the native Android APK (debug build renders the overflow
banner that a release build would only manifest as silently clipped content) — re-verified after
the fix by re-triggering the same sheet on the rebuilt APK; "Not now" is now fully visible and the
banner is gone.

## 2026-09-14 — user-reported (real production deploy) — PIN setup broken on web: no keyboard support, "Could not save PIN"
**What was wrong:** Two bugs in the PIN-lock flow, both specific to the web build, reported by the
user immediately after deploying v0.1.1 to production and opening the app in a browser for the
first time:
1. `services/lock_service.dart` used `FlutterSecureStorage` unconditionally for the PIN
   hash/salt/biometric flag — no `kIsWeb` branch at all. Its web backend requires a secure
   context (HTTPS, or `localhost`) to use the browser's WebCrypto API; this app is documented as a
   plain-HTTP-on-the-LAN deployment by default. Every write silently threw, surfacing in
   `lock_screen.dart`'s catch block as "Could not save PIN. Please try again." — this is the exact
   same root cause `auth_token_storage.dart` was already fixed for (see the trip-tracking-era
   `decisions.md`/this file's earlier auth entries), but the identical fix was never applied to
   `lock_service.dart`, so PIN setup — a mandatory step of first login, no way to skip it — was
   completely broken on the web build. A user could sign in but could never get past PIN setup.
2. `screens/lock_screen.dart`'s PIN entry is a tap-only on-screen numeric keypad
   (`widgets/pin_pad.dart`) with no physical-keyboard listener anywhere in the widget tree — built
   only ever for a touchscreen. On the web build, opened in a desktop browser, there was no way to
   type a PIN with a physical keyboard at all.
**Rule violated:** No formal invariant — (1) is the same web-storage class of bug already fixed
once in this codebase and not generalized to the other secure-storage user (a reusable lesson:
grep for other `FlutterSecureStorage` call sites whenever fixing this pattern once); (2) is a
platform-coverage gap in a widget that predates the web build entirely.
**File:** `frontend/lib/services/lock_service.dart` (added `_read`/`_write`/`_delete` wrappers
mirroring `auth_token_storage.dart`'s exact `kIsWeb` → `SharedPreferences` fallback, used
throughout instead of calling `FlutterSecureStorage` directly). `frontend/lib/screens/
lock_screen.dart` (wrapped the body in `Focus(autofocus: true, onKeyEvent: _handleKey)`, mapping
digit-row and numpad `LogicalKeyboardKey`s plus backspace to the same `_press`/`_backspace`
handlers the on-screen keypad already uses).
**Caught by:** User report from a real production deployment (first login after upgrading to
v0.1.1) — not caught by the earlier on-device QA passes this session, which tested the web build
against a fresh admin account created via a bootstrap migration through the browser but evidently
didn't hit this exact path with enough scrutiny, or hit it and it wasn't flagged. No physical
Android device was connected at fix time to re-verify on-device with screenshots the way earlier
fixes this session were; verification here rests on `flutter analyze` passing clean and the
storage fix being a direct, mechanical mirror of `auth_token_storage.dart`'s already-proven fix
for the identical symptom. Flag for a follow-up real-browser check once possible.

**Root cause of why my own on-device QA passes this session missed both, and the fix to my own
testing methodology:**
1. The PIN-storage bug specifically requires a non-secure-context web origin to reproduce
   (`FlutterSecureStorage`'s web backend only fails outside HTTPS/`localhost`). Every web test this
   session went through `adb reverse tcp:<port> tcp:<port>`, so the browser always loaded
   `http://localhost:<port>/` — and browsers special-case `localhost` as a secure context even over
   plain HTTP. That accidentally exercised the one URL shape immune to this exact bug, while the
   user's real deployment (`http://192.168.1.x:2222/`, a real LAN IP) is not exempt. **Lesson:**
   when testing a web build for secure-context-sensitive behavior, proxy through the device's real
   IP (or a non-localhost hostname), never through an `adb reverse`-mapped `localhost`.
2. The keyboard bug specifically requires a physical keyboard to reproduce; every web test this
   session was driven by touch taps on the Android device's own Chrome (a touchscreen), which
   structurally cannot exercise keyboard-only input. **Lesson:** "tested on web" and "tested with a
   desktop-shaped input method" are not the same claim — a mobile-browser pass cannot stand in for
   a keyboard/desktop-input pass.

**Follow-up fix (same day, before the v0.1.2 release PR merged to `main`):** the initial fix above
only patched `lock_screen.dart` directly (duplicating a `Focus`/`onKeyEvent` handler and a digit-key
map inline in that one screen). Auditing for other consumers of the same tap-only
`widgets/pin_pad.dart` `PinKeypad` found two more screens with the identical gap —
`change_pin_screen.dart` and `verify_pin_screen.dart` — that would have shipped still broken for a
keyboard-only user. Re-fixed properly: reverted the per-screen duplication in `lock_screen.dart`
and moved the `Focus(autofocus: true, onKeyEvent: ...)` wrapper + digit-key map into `PinKeypad`
itself (`widgets/pin_pad.dart`), so every current and future consumer of the shared widget gets
keyboard support for free from one place instead of needing the same fix copy-pasted per screen.
Also swept the rest of the frontend for the same two bug classes to make sure nothing else was
missed: grepped for every remaining `FlutterSecureStorage`/`dart:io Platform.` usage (only the
already-fixed two files; the one `Platform.` call is correctly `!kIsWeb`-guarded) and for other
tap-only custom input widgets standing in for real keyboard entry (none found — every other
tap-driven UI element in the app is a legitimate category/option picker, not a keyboard
replacement).

## 2026-09-14 — user-reported (real production deploy, v0.1.2) — "Connect a bank" shown/confusing when Plaid isn't actually usable
**What was wrong:** Two related problems in the Plaid-connection UI, reported by the user after
their first real production login:
1. `settings_screen.dart`'s `_ConnectedAccountsSectionState._plaidConfigured` defaulted to `true`
   and its `_load()` catch block silently swallowed any failure (network hiccup, anything) without
   updating it — so a failed load left "Connect a bank" visibly enabled from a state that was never
   actually confirmed. Fails open instead of closed.
2. The separate "Your Plaid credentials" (per-user) section always said "Add your client ID and
   secret to connect a bank" whenever the user hadn't set their own credentials — even when an
   admin had already configured Plaid instance-wide via `PLAID_CLIENT_ID`/`PLAID_SECRET` env vars,
   in which case bank-linking already works and adding per-user credentials is entirely optional
   (only useful for separate quota). The backend's own `GET /api/settings/plaid-credentials` never
   told the frontend whether an instance-wide fallback existed at all, so there was no way for the
   UI to distinguish "you truly have nothing configured" from "your admin already handled this."
**Rule violated:** No formal invariant — (1) is the same "fail open on error" class of bug as the
web-storage/keyboard entries above (a `try { setState(good) } catch { just clear loading }` pattern
that doesn't reset the field the catch was supposed to be guarding); (2) is a missing piece of
information the backend already computes (`core/plaid_client.py`'s `user_has_plaid_configured`
already checks the env fallback) but never surfaced to this one endpoint.
**File:** `backend/api/settings.py` (`PlaidCredentialsStatus` gained `instance_fallback_available:
bool`, computed the same way `user_has_plaid_configured` does — `bool(PLAID_CLIENT_ID and
PLAID_SECRET)` — and returned from `GET /plaid-credentials`). `frontend/lib/screens/
settings_screen.dart` (`_plaidConfigured` now defaults `false` and the catch block explicitly
resets it to `false`, not just leaves it stale; `_PlaidCredentialsSectionState` now renders three
real states instead of two — configured / not-configured-but-instance-fallback-available
(informational, not a warning) / genuinely-nothing-configured — reading the new field).
**Caught by:** User report from the real production deployment. Backend: 4 new tests in
`tests/test_plaid_credentials_settings.py` covering the new field (env set/unset, per-user-and-env
both set at once, and the both-vars-required case); 2 pre-existing tests in that file did strict
dict-equality on the response body and had to be updated for the new field — a reminder that exact
dict-equality assertions on a growing response schema are brittle by construction. No frontend test
added for the `_ConnectedAccountsSection`/`_PlaidCredentialsSection` fix — same reason as the
account-type-flags fix above (no Dio/ApiService mocking infra for this kind of widget test).

## 2026-09-14 — PR #31 (password mgmt/web redesign/trips picker) — Dio 401-retry interceptor looped forever on non-token 401s
**What was wrong:** `api_service.dart`'s `_authInterceptor()` treated every 401 on a non-auth-route
as "stale access token, refresh and retry" — but `POST /auth/password` also 401s for a simple wrong
*current* password, which a token refresh can never fix. Retrying via `_dio.fetch(opts)` re-enters
the same interceptor for the retried request too, and with no bound on retry count, a 401 that
isn't about token expiry repeated forever: refresh kept succeeding (the session was genuinely
fine), the retry kept 401ing for the same non-token reason, so the caller's request never resolved
— the UI spun indefinitely instead of showing "Current password is incorrect." Every other 401 in
the app already meant "expired token," so this had no code path to trigger before the new
self-service change-password screen (this same PR) added the first UI action that can legitimately
fail its own auth check independent of session validity.
**Rule violated:** No formal invariant — a latent design gap in the retry interceptor, exposed by
new code rather than introduced by it.
**File:** `frontend/lib/services/api_service.dart` (`_authInterceptor`'s `onError`; fixed by
stamping `requestOptions.extra['retriedAfterRefresh'] = true` on the retried request and checking
it before retrying again, bounding each original request to one retry).
**Caught by:** Manual on-device verification (physical Android device via adb, dev flavor app
against an isolated QA backend/database) — the change-password form's "Update password" button
spun forever on a wrong current password; `tail`ing the QA backend's log showed
`POST /auth/password 401` / `POST /auth/refresh 200` repeating without end.

## 2026-09-14 — PR #31 (trips add-transaction picker) — new AppBar action button squeezed out its own title
**What was wrong:** `TripAddTransactionsScreen`'s AppBar has a title (`Text('Add to $tripName')`)
and an `actions: [FilledButton(...)]` ("Add (N)"). The app's global `FilledButtonThemeData` sets
`minimumSize: const Size.fromHeight(54)` — intended for full-width form-submit buttons standing
alone in a `Column` (Update password, Create trip, etc.) — which resolves to
`Size(double.infinity, 54)`. Inherited unchanged inside an AppBar `actions` `Row` instead, the
button tried to occupy all available width, squeezing the title `Text` down to zero width so it
never rendered at all (confirmed both visually and via a `uiautomator` dump showing no title node
in the AppBar). Never shipped/committed — caught during the same on-device session that built the
screen, before the first commit.
**Rule violated:** No formal invariant — a theme default assumed a "standalone full-width button in
a Column" context that a new button in an AppBar `actions` row doesn't share.
**File:** `frontend/lib/screens/trip_add_transactions_screen.dart` (fixed with an explicit
`FilledButton.styleFrom(minimumSize: const Size(64, 36), padding: ...)` overriding the inherited
theme for this one button).
**Caught by:** On-device screenshot + `uiautomator dump` during the same manual verification pass
as the Dio retry-loop entry above.

## 2026-09-19 — fix/pin-bookworm-base — floating `python:3.11-slim` base broke the v0.4.0 image on a real host
**What was wrong:** `backend/Dockerfile` used the floating `python:3.11-slim` tag. It moved from Debian
bookworm to trixie on 2026-09-18, so the v0.4.0 image (first rebuilt after that) silently switched OS.
On the user's self-hosted Docker host (Ubuntu 6.8 kernel, Docker 29 + containerd snapshotter) every
binary in it — even `sh` — failed with `exec format error`, while the bookworm-based v0.3.0/v0.2.1
images ran fine there. Dockerfile/requirements were byte-identical between the two releases, so the
base was the only variable. Ruled out first (wasted two rounds): host CPU arch mismatch (amd64
matched) and buildx provenance/SBOM attestation manifests (v0.3.0 has the same "unknown" manifest and
works; PR #47 was harmless but not the fix).
**Rule violated:** No formal invariant — a general "don't let production images float on an upstream
tag" convention.
**File:** `backend/Dockerfile:2`
**Caught by:** manual verification on the deploy host (user ran old vs new image side by side).

## 2026-09-19 — fix/search-and-delete-exclusion — deleted pending Plaid transaction resurfaced as its posted twin
**What was wrong:** Deleting a Plaid transaction excluded only its own `transaction_id`. A pending charge
settles as a NEW id carrying `pending_transaction_id`, so deleting the pending row let the posted one sync
back in. Also: search treated a typed `%`/`_` as LIKE wildcards (a lone "%" matched everything — dangerous
next to bulk delete).
**Rule violated:** Decision "deleted means gone for good, not hidden until next sync" (see expense_service.delete_transactions).
**File:** `backend/services/plaid_sync_service.py` (added-loop), `backend/services/expense_service.py` (list_transactions search)
**Caught by:** manual review while verifying search + delete; regression tests fail without the fix.

## 2026-09-20 — fix/delivery-merchant-family-rules — a category correction only learned the exact merchant string
**What was wrong:** `learn_from_correction` saved a rule for the exact normalized description. Correcting
"DD *DOORDASH EGGHOLIC-" did nothing for "DD *DOORDASH CHIPOTLEM" (a different restaurant on the same platform),
which stayed under the seeded DoorDash rule's "Food Delivery" instead of the category the user chose.
**Fix:** delivery platforms (DoorDash, Uber Eats, Grubhub, Postmates, Instacart) learn a platform-wide rule and
existing auto-categorized orders follow; payment processors (SQ *, TST*, PAYPAL *) deliberately stay exact-match
because they front unrelated merchants. Orders the user categorized by hand to something other than the rules'
answer are not touched. Consequence: for a delivery platform the LAST correction defines the platform's category.
**Rule violated:** "a correction improves categorization going forward" (core/categorize.py's stated contract).
**File:** `backend/core/categorize.py`, `backend/services/expense_service.py`
**Caught by:** user report on a real DoorDash pair.

## 2026-09-20 — fix/long-running-request-timeouts — client-wide 5 s timeout broke Re-scan / Re-categorize / Sync
**What was wrong:** `ApiService`'s Dio had a 5 s connect and receive timeout for every request. Re-scan (and Re-categorize,
and syncing a big bank) re-downloads history and re-categorizes hundreds of transactions, so it exceeded 5 s and the UI showed
`DioException [receive timeout]` while the server carried on. On the WEB build it is worse: dio_web_adapter treats
`connectTimeout` as "time until headers arrive", which for a long request is the whole request — so raising only the receive
timeout (all `Options` can express) would NOT have fixed it; the fix uses `Dio.fetch(RequestOptions(connectTimeout: …))`.
**Fix:** `_postLong` (5 min) for body-less long POSTs: sync, re-scan, price refresh, backup, restore. Uploads that parse a
file get send/receive limits only (multipart via `fetch` untested in a browser). Verified against a local server that takes 7 s.
**Rule violated:** none formal — a new long-running endpoint (v0.6.1 Re-categorize, v0.6.3 Auto-categorize's Re-scan) shipped
without checking it against the client's timeout.
**File:** `frontend/lib/services/api_service.dart`
**Caught by:** user report ("DIO exception" on Auto-categorize).

## 2026-09-22 — stability review — Budgets' "spent this month" total silently dropped real spend
**What was wrong:** `budget_service.list_budgets`'s `total_spent` was computed by summing only the per-category
rows for the current user's OWN non-excluded categories — so (a) any expense transaction with `category_id IS
NULL` (uncategorized — e.g. right after a Plaid sync, before auto-categorize runs) contributed $0 to the total
regardless of its real amount, and (b) on a shared account, any transaction the OTHER household member
categorized under THEIR OWN category (categories stay per-user, not shared — see the 2026-09-19 account-sharing
decision) also silently vanished from the total. Reproduced with a single uncategorized $75 transaction:
`total_spent` reported `0.0` instead of `75.0`.
**Rule violated:** implicit — the hero total should match what `get_summary` (the existing totals endpoint) would
report for the same scope; it didn't.
**File:** `backend/services/budget_service.py`
**Caught by:** manual reasoning during a stability review (comparing `_spent_by_category`'s query against
`get_summary`'s), confirmed with a written failing reproduction test before fixing.
**Fix:** `total_spent` now sums every entry in the `_spent_by_category` dict (all in-scope expense spend this
month, minus the user's own `is_excluded_from_totals` categories — mirroring `get_summary`'s own exclusion
query, added to `_spent_by_category` too), not just the subset matching the user's own budgeted-category rows.
Per-category rows are unaffected (a budget is inherently tied to one specific category, so those correctly stay
scoped to the user's own categories). Added 3 regression tests: uncategorized spend counts, Ignored-category
spend still correctly excluded, a shared account's co-user-categorized spend counts.

## 2026-09-22 — stability review — CSV export had no formula-injection guard
**What was wrong:** `export_service.export_transactions_csv` wrote Description/Category/Account/Trip straight
into CSV cells with no escaping. A value starting with `=`, `+`, `-`, or `@` (a plausible manual entry, or in
principle a synced Plaid merchant name) executes as a formula when the exported file is opened in Excel/Sheets
("CSV injection", OWASP-documented) — verified with `=cmd|'/c calc'!A0` passing through unmodified.
**Rule violated:** none formal — a new export surface (this session's "export transactions as CSV" feature)
shipped without this standard defensive measure.
**File:** `backend/services/export_service.py`
**Caught by:** manual reasoning during a stability review, confirmed by writing the payload through the actual
`csv.writer` call before fixing.
**Fix:** added `_csv_safe()`, prefixing a cell with a leading `'` when it starts with `=`/`+`/`-`/`@`/tab/CR —
applied only to the free-text columns (Description/Category/Account/Trip), never Amount/Date/Kind (Amount
legitimately starts with `-` for an expense and must stay a real number). Added a regression test covering all
three payload shapes plus confirming Amount is untouched.

## 2026-09-22 — stability review — Category Rules accepted catastrophic-backtracking regex patterns
**What was wrong:** `expense_service._validate_pattern` (the new Category Rules screen's create/edit pattern
field) only checked that a pattern `re.compile()`s without error — a syntactically-valid but catastrophically-
backtracking pattern like `(a+)+` or `(\d+)+` passed validation fine, then runs via `re.search` against every
transaction's merchant string on every sync/import (`core.categorize`), risking a multi-minute+ hang on the right
(wrong) input. This is the one place a user can hand-type an arbitrary pattern — `learn_from_correction`'s
auto-generated rules are always either a fixed, reviewed regex or a fully `re.escape()`'d literal, so they never
hit this path.
**Rule violated:** none formal — a new user-facing regex-input surface (this session's Category Rules screen)
shipped without hardening against pathological input.
**File:** `backend/services/expense_service.py`
**Caught by:** manual reasoning during a stability review (recognizing the field as a new arbitrary-regex entry
point), confirmed by testing the heuristic against both a set of known-catastrophic patterns and every real
pattern already in the codebase (delivery-platform families, etc.) to check for false positives before shipping.
**Fix:** added a 200-char length cap and a heuristic regex (`\([^()]*[+*][^()]*\)\s*[+*{]`) rejecting a group
that already repeats internally AND is itself repeated again right outside — the classic ReDoS shape. Heuristic,
not a formal proof (won't catch e.g. ambiguous-alternation patterns like `(a|aa)+`) — cheap insurance, not a
substitute for a real engine-level timeout. Added regression tests for both the rejected and the still-accepted
patterns, plus the length cap.

## 2026-09-26 — Phase 0.5 on-device QA — `FilledButton.icon` as a bare Row sibling silently blanked its entire ancestor Container
**What was wrong:** `admin_ops_screen.dart`'s new `_EmailSettingsSection` (the SMTP settings card) rendered as
a completely empty gap on-device — no error, no crash, no overflow warning, nothing in logcat — despite
`flutter analyze` passing clean and the widget's own debug prints confirming `build()` ran with real (non-
loading) state. Root-caused via manual bisection (rebuilding the exact same card with pieces progressively
removed/restored, on-device, since this never reproduced in any static analysis): a bare `FilledButton.icon`
(not wrapped in `Expanded`/`SizedBox`) placed as a `Row` sibling next to an `Expanded(child: TextField(...))`
inside a `Container` with no explicit `height` (sized to its `Form`/`Column` child, itself inside a plain
`ListView` under a `RefreshIndicator`) blanks the *entire* Container's rendering — not just the button, not just
the Row, the whole card. Confirmed this is specific to `FilledButton.icon` in this exact position: the identical
`FilledButton.icon` works fine as the *sole* child of a `SizedBox(width: double.infinity)` (the same file's
"Save" button, a few lines above, in the same Column); `OutlinedButton.icon` in the *identical* bare-Row-sibling
position (both this row and the pre-existing "Back up now" row in `_backupsCard()`) works fine; a plain `Text`
or `SizedBox(height: 48, child: FilledButton.icon(...))` in the same spot both still blank the card — only
swapping the widget *type* to `OutlinedButton.icon` fixed it. Root mechanism unconfirmed (never found in Flutter
issue tracker search during this session) — treat as an empirical, reproducible constraint on this Flutter SDK
version, not a fully understood bug.
**Rule violated:** none formal — a genuinely novel Flutter rendering interaction, not a code smell either
`flutter analyze` or a code-only review would have caught. Static tools give no signal here; only running the
actual widget on a real device surfaced it.
**File:** `frontend/lib/screens/admin_ops_screen.dart` (`_EmailSettingsSection`'s "Send a test email" row).
**Caught by:** the user's explicit "check everything thoroughly, this will be MVP" instruction, which is what
justified the on-device pass that found this — this class of bug is invisible to `flutter analyze`, unit tests,
or a code-only review; it only reproduces by actually rendering the widget.
**Fix:** changed the Test button from `FilledButton.icon` to `OutlinedButton.icon` — matches the established
"Back up now" button's own type in this same file, so not even a style inconsistency, just previously-untested
combination. **Takeaway for future work in this file/pattern:** a bare `FilledButton.icon` (no `Expanded`/
`SizedBox` wrapper) sitting in a `Row` next to an `Expanded` sibling, inside a Container that isn't given an
explicit height, is a landmine in this codebase's Flutter version — prefer `OutlinedButton.icon` in that exact
shape, or wrap `FilledButton.icon` in `SizedBox(width: double.infinity)` as the row's only content instead.

## 2026-09-26 — Phase 0.5 on-device QA — invite/reset-password deep links silently did nothing when logged out or PIN-locked
**What was wrong:** `main.dart`'s deep-link handling (both the cold-start path in `_FinanceAppState.initState`
and the warm-start `AppLinks().uriLinkStream.listen(...)` in `main()`) pushed the target screen via
`navigatorKey.currentState?.push(...)` — but `navigatorKey` is attached to `MaterialApp`'s own Navigator, which
`AppLock.build()` only mounts as `widget.child` once `_everUnlocked` is true (`if (_everUnlocked) widget.child`
— deliberate, so nothing app-related loads behind the lock at startup). A deep link arriving while logged out
or still PIN-locked this session hit a genuinely-null `navigatorKey.currentState`, and `?.push(...)` silently
no-op'd — no error, no crash, the link just did nothing. This affected the pre-existing invite-link flow too,
not just this session's new reset-password one — and it's exactly the two most common real-world cases: a
brand-new invitee (never logged in at all) tapping their invite link, or anyone tapping a password-reset link
*because* they're locked out. Root-caused by testing the literal scenario from a real trigger
(`adb shell am start -a android.intent.action.VIEW -d "moneyman://..."`) against each of the three actual
app states (logged out / PIN-locked-not-yet-unlocked / fully in the app) rather than only the
already-logged-in-and-unlocked state a developer normally sits in while testing.
**Rule violated:** none formal — `flutter analyze` has no way to see this; it's a genuine cross-widget state
interaction (AppLock's conditional mounting vs. main.dart's assumption that `navigatorKey.currentState` is
always populated) that only manifests by actually triggering the intent against the app in a specific
lock/auth state.
**File:** `frontend/lib/main.dart`, `frontend/lib/widgets/app_lock.dart`.
**Caught by:** the user's "check everything thoroughly, this will be MVP" instruction — found while verifying
Phase 0.5's reset-password deep link, by deliberately testing it from a logged-out state (the realistic case)
rather than the developer's usual already-authenticated one.
**Fix:** added `AppLock.pushDeepLink(WidgetBuilder)` — the single entry point both cold- and warm-start
handling now call instead of touching `navigatorKey` directly. It routes to whichever Navigator is actually
live: a newly-keyed `_loginNavKey` on `AppLock`'s own local login-time `Navigator` when `_needsLogin`; queued
in a static `_pendingDeepLink` and flushed from `_onLoggedIn`/`_onUnlocked` when PIN-locked-but-logged-in; the
real `navigatorKey` once `_everUnlocked`. `navigatorKey` itself moved from `main.dart` into `app_lock.dart`
(now `AppLock`'s to own, since it's the only thing that should push onto it directly). Verified all three
states on-device post-fix: logged-out invite/reset links now open their screens immediately; a link that
arrives while PIN-locked correctly waits and opens right after unlock.

## 2026-09-30 — feature/ledgers — test fixture turned FK enforcement OFF on a pooled connection and left it off
**What was wrong:** the ledgers refactor made `ledgers <-> buckets` a real foreign-key cycle (a bucket belongs to a ledger, a ledger links one
bucket), so `tests/conftest.py`'s `Base.metadata.drop_all` could no longer order the drops and failed. The first fix ran `PRAGMA foreign_keys=OFF`
on a pooled connection around the drop — but that setting lives on the *connection*, which went back into the pool still OFF. Every later request
reused it with `ON DELETE CASCADE` / `SET NULL` silently disabled, and an unrelated test (`test_delete_trip_sets_null_on_transactions`) failed far from the cause.
**Rule violated:** none formal — a general "a test fixture must not change shared connection state it doesn't restore" lesson; `core/database.py` enables the
pragma only in a `connect` event, so nothing re-enables it for a reused connection.
**File:** `backend/tests/conftest.py` (`clean_db`; fixed by setting `PRAGMA foreign_keys=ON` again before the connection is returned).
**Caught by:** test failure (the trip-delete test), traced to the pooled-connection pragma.

## 2026-09-30 — feature/ledgers — a test passed for the wrong reason
**What was wrong:** `test_net_worth_history_excludes_plaid_linked_accounts` hand-built an `AccountModel(is_plaid_linked=True)` with no `plaid_account_id`
and expected net worth to exclude it. It passed only because the account had no `account_access` row, so the test user couldn't see it at all. Once ledger
membership (not per-account access) decided visibility, the account became visible and the test failed — exposing that the visibility rule keys on
`plaid_account_id` (a genuinely synced account), not on `is_plaid_linked` alone.
**Rule violated:** none — a reminder that a seed row must look like real data. Fixed by giving the account a `plaid_account_id`, not by weakening the rule.
**File:** `backend/tests/test_net_worth_history.py`.
**Caught by:** test failure during the ledger refactor.

## 2026-10-01 — feature/ledgers (PR #90) — Jenkins failed on flutter analyze warnings my own check missed
**What was wrong:** `NoLedgerScreen` called `LedgerController.fetchRequestable` / `sendJoinRequest`, which were annotated `@visibleForTesting` (they are the
test seams for the controller's network calls). `flutter analyze` reports that as `invalid_use_of_visible_for_testing_member` — a **warning**, and the Jenkins
stage fails on warnings. I had reported "0 errors, 0 warnings" because I checked with `flutter analyze … | grep -E '^\s+(error|warning)'`, which only matches
INDENTED lines — the warnings were printed unindented and slipped through.
**Rule violated:** the CI gate (`flutter analyze --no-fatal-infos`) and my own claim of having run it.
**File:** `frontend/lib/screens/no_ledger_screen.dart`, `frontend/lib/services/ledger_controller.dart` (fixed: the screen calls public `requestableLedgers()` /
`requestToJoin()`; the test hooks stay used only inside the controller).
**Caught by:** Jenkins (`feature/ledgers` build #1 ended "This commit cannot be built" = a failed build, after ~21 min). **Lesson:** verify a gate by its EXIT CODE
(`flutter analyze --no-fatal-infos; echo $?`), never by grepping its output. The backend half was independently re-verified in CI's own environment
(python:3.11 + pinned requirements: 677 passed), which also showed the 7 "environment" failures seen under local Python 3.14 do not occur there.


## 2026-10-02 — feature/ledgers (PR #90) — a themed button inside a Row silently never painted
**What was wrong:** `AppTheme` gives `FilledButton`/`ElevatedButton` a minimum width of `double.infinity` (full-width form buttons). The no-ledger screen put a
`FilledButton.tonal` in a `Row`; the unbounded width made the whole row fail layout, so the "Ask to join" list was blank — **no exception in logcat**, and the
widget test passed because it ran under the default Material theme, not `AppTheme`. Found only on a physical device.
**Rule violated:** none written down — now: never put a theme-styled `FilledButton`/`ElevatedButton` in a `Row`/`Wrap` without `styleFrom(minimumSize: Size(0, N))`,
and widget tests for screens with buttons must run under `AppTheme.darkTheme`.
**File:** `frontend/lib/screens/no_ledger_screen.dart` (fixed), `frontend/test/screens/no_ledger_screen_test.dart` (now themed). Related cosmetic: the empty-state
`AddRowButton` ran edge to edge (`widgets/empty_state.dart`, now padded to the 16px gutter).
**Caught by:** hand-testing on an Android phone. (The earlier Jenkins failures on this branch were the analyzer-warning entry above; build #3 is green.)

## 2026-10-05 — chore/prod-image-and-release-slimming — `pip --only-binary=:all:` guard on the production image
**What was wrong:** proposed (and first wrote) `--only-binary=:all:` in the Dockerfile after a dry run seemed to show every dependency had a wheel.
The dry run's output was only tailed, which hid an error: `plaid-python` is source-only (pure Python), so the real build failed with "No matching
distribution found for plaid-python==40.1.0".
**Rule violated:** none written down — verify a build claim with the real build, not a tailed dry run.
**File:** `backend/Dockerfile`. Guard removed: without a compiler a dependency that needs one fails the build by itself.
**Caught by:** manual verification (`docker build`).

## 2026-10-05 — feature/v0.11.0 — proposed a new "Hidden payments" category that already existed
**What was wrong:** the release plan and a first mockup proposed adding a "Hidden payments" system category (excluded from totals) for credit card payments. v0.10.3 had already shipped exactly that as the transaction kind `billpay` (card-payment wording is hidden by default, with a "Hidden payments" switch on the Uncategorized tab), and Paycheck already had a default payroll rule. The proposal came from not reading `.claude/context/decisions.md` and `features/uncategorized_tab.md` before designing.
**Rule violated:** CLAUDE.md "Project memory": read `.claude/context/` before a non-trivial change.
**File:** none changed; caught before any code was written.
**Caught by:** reading the 2026-10-04 decision entry while checking where card payments are categorized.

## 2026-10-05 — feature/v0.11.0 — three Flutter patterns that broke only under test or on a drag
**What was wrong:** (1) a `LayoutBuilder` inside an `IntrinsicHeight` (the goal progress bar in paired half-width cards) threw "LayoutBuilder does not support returning intrinsic dimensions" — use fractional sizing. (2) A dialog's `TextEditingController` disposed right after `showDialog` returned was still used by the dialog's closing animation ("used after being disposed") — the dialog widget must own and dispose its controller. (3) A tile dragged in a `SliverReorderableList` floats in the overlay with no `Material` ancestor, so a `ChoiceChip` in it threw — wrap the tile in `Material(type: transparency)`.
**Rule violated:** none written down; now: widget tests must run with the real Roboto font (`frontend/test/helpers/fonts.dart`), because the default test font is about 40% wider than a device's and both hides and invents overflows.
**File:** `frontend/lib/widgets/goal/goal_progress.dart`, `frontend/lib/screens/routing_screen.dart`, `frontend/lib/screens/dashboard_overview.dart`.
**Caught by:** widget tests written for each screen, including a real drag-to-reorder.

## 2026-10-05 — feature/v0.11.0 — Routing built an "Every deposit into <account>" stream next to the named incomes, counting deposits twice
**What was wrong:** `routing_service.build_streams` made one stream per income *and* one per account that had a rule naming no income. On an account that had named incomes, the no-income rules were already listed under each income as inherited rules, and the extra stream re-counted every deposit as income: Acme $5,200 + Side gig $900 + "Every deposit into Checking" $5,650 showed $11,750 a month, and a goal that takes 10% of every deposit was added once per stream. All 30 routing tests passed because none put a no-income rule on an account with named incomes next to a summary total.
**Rule now:** the account-wide stream exists only for an account with no income named; the app draws and sums each stream's own and inherited rules. `test_an_account_with_named_incomes_has_no_extra_every_deposit_stream_and_nothing_is_counted_twice` pins it.
**File:** `backend/services/routing_service.py`, `frontend/lib/core/flow_layout.dart`, `frontend/lib/screens/routing_screen.dart`.
**Caught by:** the first walk through the app on an Android emulator against seeded data (the summary read "$2,665 of $11,750").

## 2026-10-05 — feature/v0.11.0 — widget tests at one phone width missed layout bugs that showed on a device
**What was wrong:** 404 widget tests passed and the first emulator pass still found six defects: the Net worth card's title and six range chips overflowed a phone-width card (81 px under the test font, 29 px on the device); the Overview / Buckets / Accounts tabs overflowed a 360 px phone; the goal chart's first date label doubled and the last ran past the card; a long goal name pushed its dollar figure out of the Flow diagram; the Fix row lowercased income names; and the goal banner said "On pace for Aug 2027" next to "Projected Apr 2029".
**Rule now:** a layout that holds several things on one row (chips beside a title, a tab with an icon, a count and a name) gets a test at a 360 px width with the real font (`test/helpers/fonts.dart`), and a status line that quotes a date must be checked against the projection it sits beside. Run a release candidate on a device or emulator at 360 and ~410 px before tagging, with seeded data that has two incomes and two goals, not an empty ledger.
**File:** `frontend/lib/widgets/{net_worth_widgets,dashboard_tab_label}.dart`, `frontend/lib/widgets/goal/goal_history_chart.dart`, `frontend/lib/widgets/routing/flow_diagram.dart`, `frontend/lib/screens/{routing_screen,bucket_detail_screen}.dart`.
**Caught by:** hand-testing on an Android emulator (Pixel-size screen, then 360 px), reading screenshots, and a pixel scan for Flutter's overflow stripes.

## 2026-10-06 — feature/v0.11.0 — the migration stamped goals with SQLite's UTC date while the app uses the server's local date
**What was wrong:** migration `c7d8e9f0a1b2` backfilled `buckets.started_on` with `date('now')`, which is UTC. Everywhere else (pace, history, the tests) "today" is `date.today()`, the server's local day. Jenkins runs in a non-UTC time zone, so around the day boundary the two differ by a day: `test_upgrade_keeps_existing_buckets_and_rules_working_and_adds_history` failed there (05:19 UTC, still the previous day locally) and had passed on the dev machine earlier. On a real server the same gap would have stamped existing goals with tomorrow's date for part of the day, which shifts their pace line.
**Rule now:** a `Date` column that the app compares with `date.today()` is filled with `date.today()` in Python, never `date('now')`. Run date-sensitive tests under `TZ=Pacific/Kiritimati` (UTC+14) and `TZ=Pacific/Pago_Pago` (UTC-11), which between them differ from UTC on the date at every hour of the day.
**File:** `backend/alembic/versions/c7d8e9f0a1b2_v0_11_0_goals_income_dashboard_home.py`.
**Caught by:** the Jenkins run on PR #101 (the local suite had been green because the dev machine's local date and UTC date happened to agree at the time).

## 2026-12-03 — feature/v0.13.5 — readable names broke every bank sync that met a counterparty
**What was wrong:** `core/readable_name.plaid_display` (v0.13.0) checked `c.get("type") in {"merchant", ...}`. In a real Plaid response `type` is a `CounterpartyType` object, which is unhashable, so the set lookup raised `TypeError: unhashable type: 'CounterpartyType'`. The whole sync failed, the bank showed "UNKNOWN: unhashable type", and its cursor never advanced. It only happened for a transaction with no `merchant_name` but a counterparty list, so one bank (Chase) hit it and another did not.
**Rule violated:** invariant 18 (added with this fix).
**File:** `backend/core/readable_name.py` (`_plain`), regression test `test_plaid_display_handles_the_real_sdk_counterparty_objects`.
**Caught by:** a member's screenshot of the bank list. Every test fed plain dicts, so none could have.

## 2026-12-03 — feature/v0.13.5 — hardening approaches ruled out
**Rejected:** failing start-up on a short `JWT_SECRET_KEY` (an upgrade would lock out a server whose existing key is merely short; it logs a warning instead). Trusting `X-Forwarded-For` in the app's own limiter (anyone can send it; uvicorn's `FORWARDED_ALLOW_IPS` is the trusted-proxy switch). Treating any revoked refresh token being replayed as theft (a logged-out device retrying would sign out the account's newer sessions; only a token a refresh used up counts, via `rotated_at`, and only after a 15 s retry grace). Making the Android release key mandatory (it would strand every installed phone, since the in-app updater needs the same key; `key.properties` is optional and the one-time reinstall is documented). A hard `USER` line in the Dockerfile (existing installs' bind-mounted folders are owned by root and would stop being writable; the entrypoint chowns them, then drops privileges). Locking a sign-in out by IP alone (a household behind one address, or one proxy, shares it).

## 2026-12-03 — One-tap "Spread over N months" on a found charge (v0.14.0)
Found on the phone: the Recurring & spread "found" card spread the charge immediately with the suggested months, which contradicts "the app asks for start month and months, no hidden default". Now it opens the spread sheet pre-filled. Also found there: a fully refunded spread still showed as active, and one-off spread purchases showed under "Next to come up" (renewal needs the merchant to have charged more than once).

## 2026-12-07 — Test/seed scripts under `backend/` (v0.14.0 shipped them in the production image)
`backend/Dockerfile` does `COPY . .` from `./backend`, so `backend/scripts/seed_test_world.py` and `seed_plaid_sandbox.py` were in `ghcr.io/taisamaa/moneyman-backend:v0.14.0` and `:latest`. Inert, but `seed_test_world.py` would load a fake household into a real ledger if run by mistake. Moved to `scripts/testworld/` (outside the build context) and mounted read-only into the test container by `scripts/test_world.sh`. **Rule:** anything meant only for testing lives outside `backend/` and `frontend/`, or is excluded by `.dockerignore`; check the built image (`docker run --rm --entrypoint sh <image> -c 'ls /app/scripts'`) before a release.

## 2026-12-07 — Shipping artifacts nobody had looked inside (v0.14.1)
**Ruled out:** releasing from whatever happens to be on disk, with a blocklist `.dockerignore`. It shipped tests and seed scripts, and served a September web build for months.
**Found only by driving the current web build in a browser:** after signing in on the web, no menu or screen opened until a reload. The sign-in `Navigator` in `app_lock.dart` shared MaterialApp's `HeroController`; any second `Navigator` outside the app's own needs `HeroControllerScope.none`. A web release is not verified by a successful compile.
**Also ruled out:** letting a build host with a different signing key stage or publish an APK (releases are signed with this machine's debug key); `scripts/check_apk_signer.sh` stops it.

## 2026-12-11 — Floating action buttons on tall phones
Tried: keep the Expenses and Invest floating buttons and theme them. Ruled out: on a 1080x2340 phone they sit over the content people tap next (month arrow, account chips) and no scroll position clears them. Replaced by an app-bar action.

## 2026-12-11 — Bank detection by substring
Tried: `"chase" in text.lower()`. Ruled out: it matches "purchase", so Bank of America and Fidelity statements were labelled Chase. Detection uses word boundaries and is informational only; reading never depends on which bank it is.

## 2026-12-11 — Reading every dated line as a transaction
Tried: the old line reader took any line with a date and an amount. Ruled out: "Balance on Jan 15", check numbers and a date inside a wrapped description (ATM withdrawal - 04/16) became rows or split rows, and a brokerage statement produced 74 junk rows. Rows now come only from a recognised table, and anything that cannot be placed is listed in `skipped_lines`.

## 2026-12-19 — feature/statement-parser — the production image left out the statement reader
**What was wrong:** `backend/.dockerignore` is an allowlist (invariant 20) and `statement_reader/` was added as a new top-level package without being added to it, so the image had no `statement_reader` and the server crashed at import (`ModuleNotFoundError`). All 1475 backend tests passed, because tests run from the source tree.
**Rule violated:** invariant 20 ("a new run-time path is added deliberately"); the same list in `scripts/check_prod_image.sh`.
**File:** `backend/.dockerignore`, `scripts/check_prod_image.sh`
**Caught by:** manual verification (starting the test world from the real image). `check_prod_image.sh` would also have caught it by booting the image. A new top-level backend package must be added to both lists in the same commit.

## 2026-12-19 — feature/statement-parser — the import preview could show a stale month
**What was wrong:** `import_expenses_screen.dart` started a preview on every month step and applied whichever finished last; 21 quick taps left the answer for an earlier month on screen (0 transactions for March 2025 instead of 22).
**Rule violated:** none written; a general rule for any screen that fires a request on a control that can be tapped repeatedly: number the request and ignore answers that are not the newest.
**File:** `frontend/lib/screens/import_expenses_screen.dart` (`_previewSeq`)
**Caught by:** manual verification on a phone against the test world (the unit tests cannot reach this screen: it builds its own API client and file picker).

## 2026-12-31 — bugfix/walkthrough-findings — text scale measured on a large sample read as unscaled (#19)
**What was wrong:** The dashboard header grew with `MediaQuery.textScalerOf(context).scale(100) / 100`. Android 14+ scales
large sizes less than small ones, so this read about 1.0 at font scale 1.3 and the header still overflowed. Sample a small
size (`scale(12) / 12`) when sizing for body text.
**File:** `frontend/lib/screens/dashboard_screen.dart`
**Caught by:** manual verification on the emulator.

## 2026-12-31 — bugfix/loans-and-dashboard-links — loans recognised by words in their type (#21)
**What was wrong:** `is_cash_like_type` looked for "loan", "mortgage" and the like. Plaid's `auto`, `home equity` and other loan
subtypes have none, so what was owed was added to net worth. `DashboardOverview`'s optional callbacks also let the screen leave
"Review" and "See all" unwired without any error.
**File:** `backend/services/account_scope_service.py`, `frontend/lib/screens/dashboard_screen.dart`
**Caught by:** manual verification against a Plaid Sandbox bank with every account type.

## 2026-12-31 — Matching a second link's accounts by stored name alone

Accounts can be renamed, which removes the `••mask` the name carried. Ask the existing connection for masks and fall back to the name only
when it cannot answer (#23).
