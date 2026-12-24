# Frontend: services and core logic

Last regenerated: 2026-11-25. `lib/services/` is the app's contact with the outside (HTTP, storage, lock, backend choice). `lib/core/` is pure
Dart logic with its own tests: money and date formatting, the mortgage maths, dashboard layout registry, routing rules, bank health wording,
benchmark rebasing, error text. Prefer adding logic to `core/` over a screen.

## `lib/services/`

- `api_service.dart` (1708 lines): Flips to false whenever the session is force-cleared (refresh failed, or explicit logout). The app root listens to this to route back to login. Starts true so app startup logic (which checks storage directly) isn't short-circuited before it Types: `ApiService`
- `auth_token_storage.dart` (70 lines): Storage for the backend auth session (access + refresh tokens). Native (Android/iOS): [FlutterSecureStorage], same pattern as `lock_service.dart` — this is a *separate* store, though: the PIN lock gates local UI access, this gates whether w Types: `AuthTokenStorage`
- `backend_config.dart` (140 lines): The API contract version this frontend build speaks. A backend is considered compatible when its reported `api_version` shares the same major version. Bump the major here whenever the app starts relying on a breaking backend change. 4.0.0 ( Types: `BackendConfig`, `BackendProbe`, `SwitchDecision`
- `file_download.dart` (11 lines): Saves [content] (UTF-8 text) as a file named [filename] to the device — a browser download on web, the OS's native save-file picker (via file_picker's `saveFile`, which only implements this on native — it throws on web) elsewhere. No new de
- `file_download_io.dart` (16 lines): _no doc comment_
- `file_download_web.dart` (13 lines): _no doc comment_
- `ledger_controller.dart` (136 lines): Which ledger the app is working in, and the ledgers the signed-in user can switch between. A ledger owns everything financial (accounts, categories, buckets, trips, budgets, Plaid links); the user is a member of one or more, or of none (the Types: `LedgerController`
- `lock_service.dart` (128 lines): App-lock backend: a single shared 4-digit PIN (stored only as a salted hash in the OS secure store) plus optional biometric convenience unlock on mobile. This is a local lock on the app UI — it does not secure the backend API. Types: `LockService`
- `pin_lockout_mixin.dart` (79 lines): Shared PIN-attempt/lockout state machine used by any screen that gates on a 4-digit PIN entry (lock screen, re-auth verification, change-PIN flow). Mix this into a `State<T>` and provide [maxAttempts] / [cooldown] (screens typically just fo Types: `PinLockoutMixin`

## `lib/core/`

- `app_version.dart` (8 lines): The product release this build of the app belongs to. Shown in Settings and the menu footer. Three places carry the release and must agree: this constant, `version:` in pubspec.yaml, and APP_VERSION in backend/main.py. test/core/app_version
- `bank_health.dart` (134 lines): How a bank connection is doing, as the server describes it (`services/plaid_health_service.describe`), and the words the app uses for it. Pure Dart so the wording is tested without a screen. Types: `BankHealth`, `BankAction`, `BankStatus`
- `benchmark.dart` (116 lines): Putting a portfolio beside the S&P 500, Dow and Nasdaq. Pure Dart so the arithmetic is tested without a screen. Every line is drawn as "percent change since the first date of the chart" so they start together at 0%. The portfolio's own line Types: `SeriesPoint`, `Comparison`
- `bucket_payload.dart` (15 lines): The rules of a bucket (as the server returns them) in the shape `PUT /buckets/{id}` accepts. Updating a bucket always sends its rules, so a change that is not about the rules (completing a goal, say) resends them unchanged.
- `category_icons.dart` (61 lines): Maps a category's stored Material icon-name string (e.g. `shopping_cart`) to the concrete [IconData] used to render it. The name strings come straight from the backend seed data — see `STARTER_EXPENSE_CATEGORIES` / `STARTER_INCOME_CATEGORIE
- `dashboard_layout.dart` (139 lines): The Dashboard Overview's widgets and a member's layout of them (v0.11.0). The server owns the list of valid widgets and their sizes (services/dashboard_service.py); this file mirrors it so the app can show titles and descriptions and edit a Types: `WidgetSize`, `WidgetSpec`, `Placement`, `OverviewLayout`
- `error_text.dart` (39 lines): A sentence a person can read for an error from the API: the server's own plain `detail` when it sent one, a clear line for "cannot reach the server" and "took too long", and otherwise [fallback]. Never a stack of Dio's internals ("RequestOp
- `flow_layout.dart` (91 lines): Layout of the Routing flow diagram: incomes on the left, goals on the right, a ribbon for each rule whose thickness is the dollars a month it sends. Pure geometry (no drawing), so it can be tested: nodes are stacked with a gap, and every ri Types: `FlowNode`, `FlowRibbon`, `FlowLayout`
- `goal_style.dart` (53 lines): How a goal (bucket) looks: its colour and icon from the keys the server stores, and the label and colour for each pace status. Types: `PaceStyle`
- `money.dart` (36 lines): Money formatting shared by the Dashboard, goals, Routing and the Home planner.
- `money_map.dart` (121 lines): How a donut slice (and its swatch) is drawn besides its colour, so the chart never depends on colour alone. Types: `LayerPattern`, `LayerStyle`, `MoneyMapLayer`, `MoneyMapPeriod`, `CategoryState`
- `mortgage_math.dart` (392 lines): The Home planner's maths (v0.11.0). Pure functions, no UI and no network: everything the planner shows is computed here from the inputs, so it can be tested against independent calculations. Estimates only. Real quotes depend on the lender, Types: `LoanType`, `CreditBand`, `Verdict`, `HomeInputs`, `LenderLimits`, `HomeResult`
- `routing_rules.dart` (43 lines): Percentage caps for routing rules, mirroring the server (services/bucket_service.py: validate_percent_caps) so the app can warn before a save is refused. A deposit recorded as income source S is split by S's rules plus the rules that name n
- `rule_draft.dart` (84 lines): One routing rule while a goal is being edited: which deposits it applies to, how much of them goes to the goal, and when. Kept apart from the screen so the validation and the JSON the server expects can be tested on their own. Types: `RuleDraft`
- `shell_nav.dart` (26 lines): The bottom-bar (and web top-bar) tabs, in order. Types: `ShellTab`, `ShellNav`, `ShellRequest`
- `spend_total.dart` (9 lines): The big number above a list of transactions: the listed lines added up, with the repaid part of a shared expense and the matched part of a credit taken off (v0.12.0), so it agrees with the summary strip, the Money Map and the Dashboard.
- `theme.dart` (252 lines): _no doc comment_ Types: `AppTheme`
