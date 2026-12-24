# In-app update

## Description

Settings -> About -> **Update the app** (Android) asks the member's own server which app version it carries. If that is newer than the app,
the sheet shows the release notes and **Download and install**; the app downloads the APK from the server, checks its SHA-256, and hands it to
Android's package installer, which asks "Do you want to update this app?" once. The update replaces the app in place, so the sign-in
(secure storage), the PIN and all settings are kept: nothing is re-entered. Once a day, when the app is opened and the setting is on, it checks
quietly and offers an "Update" action if there is one.

The server carries the app because the repository is private, and a phone on the home network should not need the internet to update. The
release step runs `scripts/stage_app_update.py <prod APK> <version> <notes>` before building the backend image, which puts `MoneyMan.apk` and
`update.json` in `backend/update/` (gitignored); `GET /api/app-update[/apk]` serves them to signed-in users. A server with nothing staged
offers nothing.

## Requirements & Test Cases

| # | Requirement | Test Case |
|---|---|---|
| R1 | A staged update is offered with notes, size and hash and can be downloaded; nothing staged or a damaged stage offers nothing | `backend/tests/test_app_update.py` |
| R2 | Only signed-in users can see or download it | `test_only_signed_in_users_can_see_or_download_it` |
| R3 | Versions compare numerically ("0.13.10" > "0.13.9") | `frontend/test/widgets/update_sheet_test.dart` |
| R4 | A newer version is offered; the same or older says up to date; an unreachable server says so and can retry | `update_sheet_test.dart` |
| R5 | Download, then verify, then install; a file whose hash does not match is deleted and never installed | `update_sheet_test.dart` |
| R6 | Without Android's install permission it asks first, and carries on when the member returns | `update_sheet_test.dart`; on a phone |
| R7 | The update keeps sign-in and PIN | on a phone: dev 0.13.2 -> 0.13.3 -> 0.13.5 and the real prod v0.13.1 release -> 0.13.5, each time no login and the existing PIN asked |
| R8 | An APK Android would refuse (signed with another key, or another package such as prod on the dev app, or unreadable) is checked before the installer opens, deleted and explained; nothing changes | `update_sheet_test.dart`; on a phone (wrong-key and prod-on-dev APKs) |
| R9 | The daily check runs once per 24 hours, never when switched off; the "Update" action opens the sheet | `update_sheet_test.dart`; on a phone |

Also exercised on a phone: the same or an older version and a damaged stage offer nothing; a server that is down (when checking and mid-download) says so and can retry; a download whose hash does not match is not installed; cancelling Android's prompt leaves the app unchanged and a retry installs; permission denied, then granted in Android's settings, carries on by itself.

## Limitations

- Android always shows its own confirmation; an app cannot install silently.
- The new APK must be signed with the same key as the installed one, or Android refuses it. Release APKs are signed with this project's
  debug key (`~/.android/debug.keystore`); build every release on the machine that holds it.
- The dev and prod apps are different installs (different package names); each updates from whatever APK the server carries, so a
  server carrying the prod APK is for prod installs.
- The first install of 0.13.1 is by hand (the updater arrives in it); every release after can be installed from the app.
- Adds about 73 MB to the backend image.
