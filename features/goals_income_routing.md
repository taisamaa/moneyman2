# Goals, income sources and Routing (v0.11.0)

## Description

A bucket can now be a **goal**: it may have a target amount and date, an icon and a colour, and the server reports whether it is ahead of, on
track for, or behind the pace needed to reach the target on time. Every change to its balance is kept as history, and it can be completed,
archived and restored. A bucket with none of these behaves exactly as before.

An **income source** is a named income that arrives in one manual account ("Sam paycheck" = Paycheck deposits into Checking). A goal rule can be tied
to one, and a deposit is recorded as an income source. Several incomes can feed one goal, and one income can feed several goals.

**Routing** (replaces the Map tab) shows how each income is split between goals, what that adds up to per month, and what to fix when a goal is short of its
pace. *Fix* applies the best option at once and offers Undo.

Routing still runs when a deposit is **recorded by hand**. Deposits that arrive through Plaid are not routed automatically (see Limitations).

## Requirements & Test Cases

| # | Requirement | Test Case |
|---|---|---|
| R1 | A bucket without goal fields is unchanged | `backend/tests/test_goals.py::test_a_plain_bucket_is_unchanged_and_has_no_goal_fields_set` |
| R2 | Pace is a straight line from the starting balance to the target on the date; more than 5% off it is ahead or behind | `test_goals.py::test_on_the_line_is_on_track_above_it_is_ahead_below_it_is_behind`, `::test_pace_starts_from_the_balance_the_bucket_began_with` |
| R3 | Monthly amount needed, projection and the saving average ignore the starting balance | `test_goals.py::test_monthly_amount_needed_is_the_remainder_over_the_months_left`, `::test_average_saving_ignores_the_starting_balance_and_old_history` |
| R4 | A goal can be completed, archived and restored, and a non-active goal receives no deposits | `test_goals.py::test_complete_archive_and_restore`, `::test_a_completed_goal_stops_receiving_deposits` |
| R5 | Every balance change is recorded in order, including trip spend and its refund | `test_goals.py::test_deposits_payments_and_manual_edits_are_all_recorded_in_order`, `::test_trip_spend_and_its_refund_are_recorded_in_the_linked_buckets_history` |
| R6 | An income source is created, validated (manual cash account, income category, unique name) and cannot be deleted while a rule uses it | `backend/tests/test_income_sources.py::test_a_source_in_use_cannot_be_deleted_until_its_rules_are_removed`, `::test_income_cannot_arrive_in_a_liability_account` |
| R7 | A deposit recorded as a source uses that source's rules plus the no-source rules; with no source, only the no-source rules | `test_income_sources.py::test_a_deposit_with_a_source_also_uses_the_no_source_rules`, `::test_a_deposit_with_no_source_only_uses_rules_with_no_source` |
| R8 | The 100% cap holds per income | `test_income_sources.py::test_the_cap_is_per_income_so_two_incomes_can_each_use_all_of_theirs`, `::test_no_source_rules_count_against_every_income` |
| R9 | An income's monthly amount comes from its typical amount, else the last 90 days of recorded deposits, else it is unknown | `backend/tests/test_routing.py::test_without_a_monthly_amount_the_deposits_of_the_last_90_days_decide`, `::test_with_no_amount_and_no_deposits_a_percentage_has_no_dollar_figure` |
| R10 | A goal short of its pace is flagged with fix options that never push an income past 100% | `test_routing.py::test_a_goal_short_of_its_pace_is_flagged_with_the_gap`, `::test_a_fix_never_pushes_an_income_past_100_percent` |
| R11 | Applying a fix returns the previous rules so the app can Undo | `test_routing.py::test_the_undo_payload_restores_the_previous_rules` |
| R12 | Existing buckets and rules survive the upgrade and get an opening history row | `backend/tests/test_v0_11_0_migration.py::test_upgrade_keeps_existing_buckets_and_rules_working_and_adds_history` |
| R13 | A new id-addressed route cannot be reached from another ledger | `backend/tests/test_ledger_isolation_matrix.py` |
| R14 | The goal screen shows progress, pace guidance, funding sources with monthly amounts, and the actions | `frontend/test/screens/bucket_detail_screen_test.dart` |
| R15 | The goal editor creates and edits goals with income-tied rules, and checks the cap before saving | `frontend/test/screens/goal_editor_screen_test.dart`, `frontend/test/core/rule_draft_test.dart` |
| R16 | Routing shows each income's split, offers Fix with Undo, and edits a rule in place | `frontend/test/screens/routing_screen_test.dart` |
| R17 | Recording a balance increase asks which income it was whenever the account has income sources | `frontend/test/screens/update_balances_income_test.dart` |

## Limitations

- Routing only runs on deposits recorded by hand into a manual account. Income that arrives through a synced (Plaid) account is not routed, because those
  balances belong to the bank and a hand-recorded deposit into them is refused.
- Percentage rules have no dollar amount until the income has a typical monthly amount or recorded deposits. Goals whose amounts are unknown are not flagged as short.
- The percentage cap compares percentages, not dollars: fixed-amount rules count towards "over-committed" in Routing but are not blocked at save time.
- A goal that existed before v0.11.0 measures its pace from the day of the upgrade (no earlier start date exists).
- Fix suggests raising a rule or starting one on an income that has room; it never lowers another goal's rule.
