# Web App + Admin Panel Retirement

## Description

Ships the existing Flutter app (`frontend/lib/main.dart`) as a web build, served by the backend
at `/`, as an MVP-scope replacement for a native desktop/iOS build. At the same time, retires the
separate browser-based admin panel (`main_admin.dart`, formerly mounted at `/admin`): admin users
now reach the same admin screens (user management, instance ops) through a new "Instance" tile in
`settings_screen.dart`'s existing "Administration" section, on mobile or web, with no separate
build or entry point — modeled on how Immich folds admin access into the regular account.

## Requirements & Test Cases

| # | Requirement | Test Case |
|---|---|---|
| R1 | The same app (not a separate build) is servable as a web app at the backend's `/` | Manual: `flutter build web -t lib/main.dart`, copy to `backend/web_app/`, `GET /` returns 200 with the app shell |
| R2 | The web build is baked into every published Docker image automatically | The `Jenkinsfile`'s "Build web app" + "Build and push backend image" stages (previously `.github/workflows/full-build.yml`, retired — see CONTRIBUTING.md's CI section) |
| R3 | An invite link still works when opened in a browser (no app installed) | Manual: `/invite/{token}` page's "continue in your browser" link → `/?invite_token=...` |
| R4 | Admin users see a "Manage users" and an "Instance" tile in Settings → Administration | Manual, on-device: both tiles present and functional for an `is_admin=true` user, on mobile and web |
| R5 | Non-admin users see no Administration section at all | Manual, on-device: verified with a freshly created non-admin user, on web |
| R6 | `/admin` no longer resolves to anything | Manual: `GET /admin` → 404 |
| R7 | The 768px `NavigationRail` responsive breakpoint holds up in landscape/wide browser windows | Manual, on-device: rotated to landscape, no overflow/clipping |
| R8 | Plaid Link still works when the app is loaded in a browser | `plaid_flutter` 5.1.1 declares real web support (verified via its `pubspec.yaml`); `frontend/web/index.html` loads the required Plaid Link JS SDK script tag |

No new automated tests were added — this is a build/deployment/navigation change, not new business
logic; existing `flutter analyze` (0 errors) and the full backend `pytest` suite (302 passed) were
re-run as regression checks.

## Limitations

- Location matching, file uploads, and biometric-hiding on web were verified by code inspection
  (`kIsWeb` guards, `.bytes`-based file pickers) rather than a real end-to-end upload/biometric
  flow through a browser during this session.
- The responsive/landscape pass is a polish pass over existing screens at the existing 768px
  breakpoint, not a redesign — only genuine breakage (overflow, unusable controls) was fixed.
- Plaid Link on web is gated on nothing beyond loading the SDK script; no dedicated fallback UI
  exists for the case where Plaid's own JS SDK fails to load (matches how every other optional
  integration in this app already degrades — best-effort, not blocking).
