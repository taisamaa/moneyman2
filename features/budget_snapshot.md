# Budget snapshot

## Description

A table comparing each budget category's budget with its actual spend, for one month or for the ledger's budget
year up to a chosen month (`Budget snapshot` in the drawer). Budgets are **effective-dated**: every change is
either "only this month" or "this month onwards", so any past month shows what was budgeted then. Category
membership is dated the same way (a Costco category can join Groceries from September without rewriting August).
Trips get their own row (actuals only), spend no budget category covers lands in Unbudgeted, and categories can
be tagged Fixed or Variable for subtotals. Budgets belong to a **ledger** — a group of users who share them —
and the budget year's start month is per ledger (Jan–Dec by default, e.g. Jul–Jun if preferred).

## Requirements & Test Cases

All backend tests are in `backend/tests/test_budget_snapshot.py` unless noted.

| # | Requirement | Test Case |
|---|---|---|
| R1 | A category with no budget shows "not set" but still shows its actual spend | `test_unset_budget_shows_not_set_but_still_shows_actual` |
| R2 | Over-budget is flagged; remaining = budget − actual | `test_budget_over_flag_and_remaining` |
| R3 | A budget of 0 (or blank) counts as not set | `test_zero_budget_is_treated_as_unset` |
| R4 | Negative budgets and malformed months are rejected | `test_negative_budget_rejected`, `test_bad_month_rejected` |
| R5 | A budget carries forward to later months and is never backfilled to earlier ones | `test_budget_carries_forward_and_never_backfills` |
| R6 | "Onwards" applies from that month; "only this month" doesn't leak into the next | `test_onwards_change_applies_from_that_month`, `test_this_month_change_only_touches_that_month` |
| R7 | "Only this month" before any budget leaves the next month missing, not dragged along | `test_this_month_on_a_month_before_any_budget_leaves_next_month_missing` |
| R8 | An "onwards" edit doesn't overwrite later explicit entries | `test_onwards_change_keeps_later_explicit_entries` |
| R9 | Clearing a budget onwards stops the carry-forward | `test_clearing_a_budget_onwards_stops_the_carry_forward` |
| R10 | Setting the value already in force writes no redundant row | `test_setting_the_value_already_in_force_writes_nothing_new` |
| R11 | Year view: budget-to-date vs actual-to-date, full-year budget, remaining, months left; later months excluded | `test_year_view_budget_to_date_vs_annual_and_remaining` |
| R12 | Months with no budget (before the first entry) are listed as missing, per category and overall | `test_year_view_flags_missing_months_before_the_first_entry` |
| R13 | Filling in missing months clears them; filling one leaves the others missing | `test_filling_in_missing_months_clears_them`, `test_filling_one_month_leaves_the_others_missing` |
| R14 | A category with no budget anywhere in the year is "not set", not "missing" | `test_category_with_no_budget_anywhere_in_the_year_is_not_flagged_missing` |
| R15 | Budget year defaults to Jan–Dec and can start in any month; calculations follow the window | `test_default_budget_year_is_calendar_year`, `test_configurable_budget_year_window_and_calculation`, `test_invalid_budget_year_start_month_rejected` |
| R16 | A category joining a budget category from month M only affects M onwards | `test_category_joining_a_budget_category_from_september_leaves_august_alone` |
| R17 | Membership can be changed for one month only, or removed from a month onwards, keeping history | `test_membership_this_month_only_reverts_the_next_month`, `test_removing_a_category_from_a_month_onwards_keeps_earlier_history` |
| R18 | A category is in at most one budget category per month, but can move between them across months | `test_same_category_cannot_be_in_two_budget_categories_in_the_same_month`, `test_same_category_can_move_between_budget_categories_across_months`, `test_overlap_in_a_later_month_is_rejected` |
| R19 | Trip expenses count under Trips, not their category; nothing is counted twice | `test_trip_expenses_count_under_trips_not_their_category` |
| R20 | Unassigned and uncategorized spend lands in Unbudgeted so the total is the real total | `test_unbudgeted_row_includes_unassigned_and_uncategorized_so_the_total_is_real` |
| R21 | Income and net saved; Ignored-category spend excluded; other months don't leak in | `test_income_and_net_saved`, `test_ignored_category_spend_is_excluded`, `test_other_months_spend_does_not_leak_into_a_month` |
| R22 | Fixed / variable / unclassified subtotals; tag can be changed, cleared, validated | `test_fixed_and_variable_totals`, `test_fixed_variable_can_be_changed_and_cleared_and_validated`, `test_year_view_totals_and_trips` |
| R23 | Users in different ledgers never see or edit each other's budgets | `test_users_in_different_ledgers_never_see_each_others_budgets` |
| R24 | Ledger members see/edit the same budgets, and spend from all members' accounts counts | `test_ledger_members_see_and_edit_the_same_budgets_and_spend` |
| R25 | Budget-year setting is per ledger | `test_budget_year_setting_is_per_ledger` |
| R26 | *(superseded in v0.10.2)* Adding/removing/leaving a ledger is now admin-managed and fully covered by `features/ledgers.md` (R13–R18) | `backend/tests/test_ledgers.py` |
| R27 | Deleting a budget category removes its dated amounts and membership | `test_deleting_a_budget_category_removes_its_history` |
| R28 | The v0.10.1 migrations (ledgers backfilled from account sharing, no amounts invented, round-trips) still hold at that revision; v0.10.2 then collapses them (see `features/ledgers.md` R21) | `backend/tests/test_budget_ledger_migration.py` |
| R29 | The original "Budgets" progress view keeps working (reads the current month's amount) | `backend/tests/test_budgets_api.py` (unchanged, still passing) |

The Flutter screens (`budget_snapshot_screen.dart`, the scope prompt and Fixed/Variable chips in
`budget_categories_screen.dart`) are covered by `flutter analyze` only — there are no widget tests for them.

## Limitations

- **Existing budget limits are not migrated.** `budget_categories.monthly_limit` is kept but unused; budgets are
  entered fresh with real start months once this ships (per the owner's decision). Until then every month
  shows "Budget not set".
- **Ledgers (v0.10.2).** Budgets belong to the *ledger* now (see `docs/LEDGERS.md`): every member of the active
  ledger sees and edits the same budgets, categories are the ledger's own (no per-member categories), and the admin —
  not members — manages who is in a ledger. The v0.10.1 notes about per-account sharing, one-ledger-per-user and
  member-managed membership no longer apply.
- **Fixed/Variable is a plain tag, not dated** — changing it changes past months' subtotals too.
- **0 = not set:** a deliberate zero budget can't be expressed. A cleared month inside an otherwise-budgeted year
  is reported as missing.
- **Moving a category between budget categories is dated, but renaming/deleting a budget category is not** —
  deleting removes its whole history.
- Local test runs used relaxed dependency pins on Python 3.14 (no `python3-venv` on the dev machine); 7
  pre-existing tests (`test_password_reset.py` ×6, `test_admin_ops.py::test_restore_rejects_path_traversal_filename`)
  fail identically on plain `dev` in that environment — CI's pinned versions are the authority.
