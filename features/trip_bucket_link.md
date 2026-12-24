# Trips ↔ bucket link

## Description

Link one bucket (e.g. "Travel") to a ledger so every expense added to a trip is deducted from that bucket's
balance — the bucket then shows what's left to spend on travel, and the budget snapshot's Trips row shows it
("Travel bucket · $420 left"). All trip spend counts, all time. Linking deducts existing trip spend immediately
(after a preview); unlinking gives it all back. Only the bucket's balance moves; account balances never do.

The deduction is not applied per write. The set of deductions that should exist is a pure function of the data
(expense transactions with a `trip_id` on the ledger's accounts, Ignored-style categories excluded), and an
idempotent `reconcile` diffs it against a per-transaction record (`trip_bucket_deductions`) and moves the bucket
by the difference. It runs whenever bucket balances are read or changed (list, payment, deposit, update), on the
snapshot, and on link/unlink — so edits, deletes, un-tags, re-tags, bulk trip backfills, imports and Plaid syncs
can't leave the balance wrong, and reading repeatedly can't double-deduct.

## Requirements & Test Cases

All tests are in `backend/tests/test_trip_bucket_link.py` unless noted.

| # | Requirement | Test Case |
|---|---|---|
| R1 | Nothing is deducted until a bucket is linked | `test_nothing_is_deducted_until_a_bucket_is_linked` |
| R2 | Linking deducts all existing trip spend (and only trip spend) | `test_linking_deducts_all_existing_trip_spend` |
| R3 | New trip expenses are deducted as recorded | `test_new_trip_expenses_are_deducted_as_they_are_recorded` |
| R4 | Account balances are never touched | `test_account_balance_is_never_touched_by_the_deduction` |
| R5 | Repeated reads / snapshots never double-deduct | `test_reading_repeatedly_never_double_deducts` |
| R6 | Reclassifying a trip expense (kind or Ignored category) refunds; restoring it deducts again | `test_reclassifying_a_trip_expense_as_income_refunds_the_bucket`, `test_recategorizing_a_trip_expense_into_ignored_refunds_the_bucket` |
| R7 | Deleting a trip transaction refunds exactly that one | `test_deleting_a_trip_transaction_refunds_the_bucket` |
| R8 | Un-tagging from / re-tagging to a trip refunds / deducts | `test_untagging_a_transaction_from_its_trip_refunds_and_retagging_deducts_again` |
| R9 | Deleting a trip refunds everything on it | `test_deleting_the_trip_refunds_everything` |
| R10 | A trip created later sweeps existing transactions in (bulk update) and they're deducted | `test_creating_a_trip_later_sweeps_existing_transactions_and_deducts` |
| R11 | Unlinking refunds everything; later spend isn't deducted | `test_unlinking_refunds_everything_that_was_deducted` |
| R12 | Switching buckets moves the deduction; relinking the same bucket is a no-op | `test_switching_the_link_moves_the_deduction_between_buckets`, `test_relinking_the_same_bucket_is_a_noop` |
| R13 | Balance may go negative (shown as "over") | `test_balance_can_go_negative_when_trips_exceed_the_bucket` |
| R14 | Deposits top the bucket up on top of deductions | `test_deposits_top_the_bucket_up_on_top_of_the_deductions` |
| R15 | Ignored-category trip spend isn't deducted | `test_ignored_category_trip_spend_is_not_deducted` |
| R16 | Deleting the linked bucket clears the link without breaking anything | `test_deleting_the_linked_bucket_clears_the_link_safely` |
| R17 | Preview reports the effect and changes nothing | `test_preview_reports_the_effect_without_changing_anything` |
| R18 | Snapshot Trips row carries the bucket's remaining balance (all-time, same in any month) | `test_snapshot_trips_row_carries_the_bucket_remaining` |
| R19 | Ledger members share the link regardless of who created the bucket | `test_ledger_members_share_the_link_regardless_of_who_created_the_bucket` |
| R20 | Other ledgers can't see, preview or link my ledger's bucket | `test_other_ledgers_cannot_link_or_see_my_bucket` |
| R21 | A removed member's accounts stay with the ledger, so their trip spend keeps counting (accounts belong to the ledger, not their creator) | `test_a_removed_members_accounts_stay_with_the_ledger_and_their_trip_spend_still_counts` |
| R22 | Downgrading the migration refunds every recorded deduction | `backend/tests/test_budget_ledger_migration.py::test_downgrading_past_the_trip_bucket_link_refunds_the_bucket` |

The Flutter pieces (bucket line on the Trips row, the link sheet with preview and unlink confirmation) are covered
by `flutter analyze` only.

## Limitations

- **Not real-time.** Balances are corrected the next time bucket balances are read or changed (or the snapshot
  loads), not at the instant a transaction changes. Nothing reads a bucket balance without going through that
  path today; a future feature that does must call `trip_bucket_service.reconcile_all` first.
- **Don't also record a bucket payment for a trip expense** — that deducts twice; the two are independent.
- **All-time, not windowed:** every trip expense ever counts, including trips from before the bucket existed
  (linking deducts them all at once, previewed first). The snapshot's Trips *actual* is period-scoped; the
  bucket balance is not.
- **One linked bucket per ledger.** Any member can link, switch or unlink.
- **Buckets belong to the ledger (v0.10.2),** so every member sees every bucket in the Buckets screen and can
  link any of them — the v0.10.1 limitation that a non-creator couldn't see the bucket no longer applies.
- **A deleted linked bucket** simply drops the link (nothing to refund into); its deduction records are removed.
- The bucket's `max_limit` gate sees the post-deduction balance, so a heavily-spent Travel bucket keeps
  accepting deposits as designed.
