# Bank connection health, self-repair and re-linking (v0.11.1)

## Description
A linked bank can stop syncing for four very different reasons, and each now has its own state, its own words and its own fix:
- **Delayed** (the bank or Plaid is down or slow, or this server's network blipped). The server retries by itself, 5 minutes doubling to 6 hours with jitter. The member is told calmly, and only flagged as needing attention if it lasts a day.
- **Needs sign-in** (`ITEM_LOGIN_REQUIRED` and relatives, new consent). Plaid does not allow a silent re-login, so the server stops syncing the bank (that only hammers it) and **probes** it every six hours with `item/get`. If Plaid reports it healthy again, a sync runs and the bank recovers with nobody doing anything. Otherwise the member taps **Fix now**: Plaid Link opens in *update mode on the same connection*, so no new connection is used and nothing is re-imported.
- **Expiring** (the bank's access to the login ends within 14 days). Shown as a warning while syncing continues, with the same one-tap repair.
- **Removed** (`USER_PERMISSION_REVOKED`, `ITEM_NOT_FOUND`). Cannot be repaired. **Connect again** creates a new link, and the picker offers to *take over* the existing accounts (matched by institution and last digits). The first sync matches stored transactions (same account, amount, wording, date within two days) instead of importing 730 days again, and keeps the member's renames and categories.
- **Configuration** (bad Plaid keys on the server). Only the admin can fix it, and the app says so.

The app shows a coloured state and one plain line per bank (Settings), a **repair sheet** (cause in plain English, numbered steps, the button that applies), a per-bank **timeline**, and Dashboard "Needs attention" entries that open the same sheet. Raw Plaid codes are never the main text.

## Requirements and test cases
| # | Requirement | Test |
|---|---|---|
| 1 | Every Plaid error code maps to a state, plain title, cause, steps and one action; unknown codes are retried, never fatal | `backend/tests/test_plaid_errors.py` (every code in the table) |
| 2 | Wrapped errors, missing bodies, HTTP statuses and network failures are classified | `test_plaid_errors.py` |
| 3 | Backoff doubles from 5 minutes to a 6-hour cap with jitter | `test_plaid_errors.py::test_backoff_*`, `test_plaid_health.py::test_repeated_failures_back_off...` |
| 4 | A transient failure marks the bank delayed, schedules a retry and logs one timeline entry; the scheduler leaves it alone until due | `test_plaid_health.py` |
| 5 | A bank waiting on the member is probed, never synced, and heals itself when Plaid stops reporting the problem; an unreachable probe changes nothing | `test_plaid_health.py::test_a_login_required_*` |
| 6 | A revoked link is never touched again; config errors go to the admin | `test_plaid_health.py` |
| 7 | Consent ending within 14 days flags the bank but it keeps syncing; re-confirming clears it | `test_plaid_health.py::test_a_bank_whose_access_ends...` |
| 8 | Repair uses the same Item, update mode, no new products; completing it syncs and recovers; a still-broken bank is reported, not hidden | `test_plaid_health.py` (API tests) |
| 9 | Re-link adopts existing accounts, matches stored transactions without duplicates (identical same-day charges, a one-day date shift, edits kept), refuses accounts of a live link | `backend/tests/test_plaid_relink.py` |
| 10 | The migration queues a bank that was in error for a retry and is reversible | `backend/tests/test_v0_11_1_migration.py` |
| 11 | One bank's crash never stops the others; two runs never overlap | `test_plaid_health.py` |
| 12 | The app words each state, shows the right button, runs the repair, handles back-out and failure | `frontend/test/core/bank_health_test.dart`, `frontend/test/widgets/bank_widgets_test.dart` |

## Limitations
- A password or MFA re-login cannot be done by the server: Plaid requires the member (this is a rule, not a gap).
- No webhooks, so a problem is noticed at the next check (within the sync interval, and within about six hours for a bank waiting on the member), not instantly.
- Transaction matching on re-link is by amount, wording and date. A genuinely identical charge on the same day that the old link never had could be matched to an old row, and a bank that changed its wording between links imports that charge again.
- Re-link matching of accounts uses the last digits, so two accounts with the same digits at one bank need to be chosen by hand.
- Not exercised against the live Plaid sandbox in this release (no sandbox keys were available); Plaid is faked in every test, and the app screens were checked on an emulator against seeded states.
