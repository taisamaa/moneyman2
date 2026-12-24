# Per-account syncing

## Description

Since v0.13.0 syncing is chosen per account. A bank-linked account is **Synced** (the bank feeds it) or **By hand** (`accounts.sync_enabled`
false): nothing syncs into it and the app lets the member edit it, type into it and import to it like a hand-kept account. The switch is in
Settings -> Accounts & syncing, with the state written next to it. There is no ledger-wide Manual/Auto mode and no toggle on the Expenses
screen; Expenses lists every spending account together and shows a banner for any account that is by hand.

Pausing is instant and reversible (Undo is offered); the bank connection and history stay. Resuming asks the bank for what happened meanwhile
(a date-range fetch from a week before the pause: the sync cursor belongs to the whole bank login and has moved on without this account),
offers each of the member's typed lines that looks like a bank line (same amount within 3 days) as **Merge into one** (the default: the
typed line becomes the bank's, keeping the member's name, category and notes) or **Keep both**, and only flips back once the bank answered.
Investment accounts have no transactions to backfill; resuming just turns syncing back on.

## Requirements & Test Cases

| # | Requirement | Test Case |
|---|---|---|
| R1 | Pausing is instant and idempotent; the account is still linked but no longer actively synced; unlinked accounts cannot be paused | `backend/tests/test_account_sync.py::test_pausing_*`, `::test_an_account_with_no_bank_link_*` |
| R2 | The sync job skips a paused account and keeps feeding the others on the same login | `::test_the_sync_skips_a_paused_account_but_keeps_feeding_the_others` |
| R3 | A paused account can be typed into, renamed and imported to; a synced one cannot, and the message says how to change that | `::test_a_paused_account_can_be_typed_into_*`, `::test_a_paused_account_can_be_renamed_and_imported_into`, `backend/tests/test_plaid_lockdown.py` |
| R4 | Preview shows the bank's lines and the likely matches, writes nothing, and asks the bank only for this account | `::test_preview_shows_what_the_bank_recorded_*` |
| R5 | Resume merges matches by default (keeping name, category, bank wording) and adds the rest; keep-both keeps both | `::test_resuming_merges_*`, `::test_keep_both_*`, `::test_a_merge_keeps_the_members_category` |
| R6 | Only same amount within a few days matches; one bank line is never matched twice; stored and previously deleted lines are not brought back | `::test_only_same_amount_*`, `::test_one_bank_line_*`, `::test_lines_already_stored_*` |
| R7 | Resume is idempotent and the next sync does not duplicate; a bank that cannot be reached leaves the account by hand and says so in plain words | `::test_resuming_is_idempotent_*`, `::test_a_bank_that_cannot_be_reached_*` |
| R8 | Investment accounts resume without fetching; a removed bank connection cannot resume; ledgers are isolated | `::test_an_investment_account_*`, `::test_a_removed_bank_connection_*`, `test_ledger_isolation_matrix.py` |
| R9 | No global mode: hand accounts, trips and net worth do not depend on it; the old endpoints are deprecated | `::test_there_is_no_global_mode_any_more`, `test_plaid_items.py`, `test_trips_api.py`, `test_v06_modes_hysa.py` |
| R10 | The migration pauses linked expense accounts of Manual-mode ledgers only, and downgrades | `::test_migration_pauses_linked_expense_accounts_of_manual_ledgers_only` |
| R11 | The screen groups accounts, shows each switch with its state in words, pauses with Undo, resumes with or without a review, handles failure, and keeps the switches when Plaid keys are missing | `frontend/test/screens/accounts_sync_screen_test.dart` |

## Limitations

- Never run against the Plaid sandbox: resume is tested against a faked bank (and on a phone against a stand-in one).
- Manual-mode ledgers that had linked accounts and also hand-kept copies of them could now count both toward net worth (the linked cash
  account counts like any other). The release notes say to delete the duplicate copy or leave the linked one by hand.
- Matching is by amount and date only; two typed lines with the same amount on the same day are matched one-to-one in date order.
- Pausing does not stop Plaid billing for the connection; disconnecting the bank (Settings -> Bank accounts) does.
