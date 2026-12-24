# Money Map (v0.12.0)

## Description

The **MoneyMap** tab sits between Expenses and Routing. **Overview** shows where a period's money went (a donut) and each budget category against its budget (bars). **Budgets** sets the amounts. Periods: Month (default), Year to date, Year, with a year picker. Shared expenses and paycheck details feed it. Design record: `.claude/context/decisions.md`, 2026-11-25. Plan: `docs/planned/v0.12.0.md`.

## Requirements & Test Cases

| # | Requirement | Test |
|---|---|---|
| R1 | The donut (v0.13.3): one slice per budget category that has spending (fixed bills first, then flexible, each biggest first), Trips, one Unbudgeted slice, and Left over (money in minus spent, = Net saved, only when above zero). Each spending slice equals its bar; the slices add up to money in, or to spent when overspent (`over_by`, no Left over). No Taxes, Savings, Fronted or Planned slices; money in is deposits that arrived, never gross pay | `backend/tests/test_moneymap.py` (`test_slices_add_up_*`, `test_every_slice_has_a_bar_*`, `test_the_donut_shows_*`, `test_savings_moves_are_not_slices_*`, `test_funded_from_savings_*`, `test_fronted_for_others_is_not_carved_out_*`) |
| R2 | Month, Year to date and Year use the right budget; a finished year is complete; the year list starts at the first year with data | `test_moneymap.py` (periods, finished year, years list, validation) |
| R3 | Over a category budget but within the overall budget is `covered`; unbudgeted spending counts toward the overall | `test_moneymap.py` (covered, unbudgeted) |
| R4 | Paycheck details add taxes and pre-tax savings that never arrived; impossible figures are refused | `test_moneymap.py` (paycheck tests) |
| R5 | Savings holds HYSA moves and goal deposits (capped); Funded from savings counts as money in; trips are flexible spending | `test_moneymap.py` |
| R6 | Fronted for others is its own layer, carved out of its category, and stops when repaid or written off | `test_moneymap.py` |
| R7 | One credit can repay several months; two credits one dinner; Net saved is unchanged by matching; attribution moves between months | `backend/tests/test_repayments.py` |
| R8 | Guard rails: amounts, kinds, un-sharing, kind changes, deleting either side, other ledgers | `test_repayments.py`, `test_ledger_isolation_matrix.py` |
| R8b | Every total (Expenses summary and hero, Dashboard cash flow and budget card, budget progress, snapshot, Money Map) is net of repayments and agrees | `test_repayments.py` (agreement tests), `frontend/test/widgets/share_badge_test.dart` |
| R9 | The migration is additive, enforces one match per pair and downgrades cleanly | `backend/tests/test_v0_12_0_migration.py` |
| R10 | The app: donut, layers, periods, year picker, filter, covered vs over wording, empty/error/360 px/wide | `frontend/test/widgets/moneymap/money_map_screen_test.dart`, `frontend/test/core/money_map_test.dart` |
| R11 | Budgets section: overall budget, edit an amount from this month onward, fixed/flexible, Not in any budget | `frontend/test/widgets/moneymap/budgets_section_test.dart` |
| R12 | Shared-expense controls on an expense and a credit; suggestions never match on their own | `frontend/test/widgets/shared_expense_section_test.dart` |
| R13 | Paycheck details when adding and editing an income source | `frontend/test/widgets/paycheck_details_test.dart` |
| R14 | Five tabs, MoneyMap after Expenses; other screens can ask for a tab | `frontend/test/screens/navigation_shell_test.dart`, `frontend/test/widgets/nav_drawer_test.dart` |

## Limitations

- Not run on a phone yet. The demo data on the test instance is seeded, not real.
- Repayments adjust the budget snapshot and Money Map, not `/api/expenses/summary` (its net is unchanged either way).
- "Fronted for others" only counts a share the member gave an amount for.
- Only one income source per income category may carry paycheck details (the server refuses a second, saying which source has them), because the map cannot tell two sources apart inside one category.
- The Dashboard strip and PNG/SVG export from the plan are not built.
- The old Budgets progress screen was removed; the month-by-month table (`BudgetSnapshotScreen`) and `BudgetCategoriesScreen` stay, opened from the Budgets section.
