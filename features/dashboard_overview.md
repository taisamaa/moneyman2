# Dashboard Overview and the menu (v0.11.0)

## Description

The Ledger tab is renamed **Dashboard**. Its first tab, **Overview**, is a set of widgets (net worth with year to date, goals, cash flow, budget, coming up, where it
went, recent transactions, investments, trips, needs attention, runway, savings rate). Every member of a ledger starts from one MoneyMan default layout and
customizes their own copy: reorder, resize, hide, add back, reset. A layout belongs to one member in one ledger and nobody else can read or change it.

In the menu, Budget snapshot, Budgets and Budget categories move into a **Budget** group, with Recurring, Trips and the Home planner beside it. Settings shows the app
version and the server version.

## Requirements & Test Cases

| # | Requirement | Test Case |
|---|---|---|
| R1 | A member with no saved layout sees the default; saving, reordering, resizing, hiding and resetting work | `backend/tests/test_dashboard.py::test_a_new_member_sees_the_moneyman_default`, `::test_saving_a_layout_reorders_resizes_and_hides`, `::test_reset_returns_to_the_default` |
| R2 | Invalid layouts (unknown widget, unsupported size, duplicate) are refused | `test_dashboard.py::test_invalid_layouts_are_rejected` |
| R3 | Layouts are private per member and separate per ledger | `test_dashboard.py::test_layouts_are_private_to_each_member_of_the_same_ledger`, `::test_a_member_has_a_separate_layout_in_each_ledger` |
| R4 | A widget added in a later release appears hidden without moving the rest | `test_dashboard.py::test_a_widget_added_in_a_later_release_appears_hidden_without_moving_the_rest` |
| R5 | Cash flow, savings rate, runway, spending trend and attention are computed from the ledger's own data | `test_dashboard.py::test_cash_flow_sums_income_and_spending_by_month`, `::test_runway_is_the_emergency_fund_over_monthly_spending`, `::test_attention_lists_manual_balances_not_updated_for_30_days` |
| R6 | The Overview shows widgets in the saved order, loads only what is visible, and survives a failing widget | `frontend/test/screens/dashboard_overview_test.dart` |
| R7 | Customize reorders by dragging, resizes, hides, adds back, saves, cancels and resets | `dashboard_overview_test.dart::dragging a handle reorders the widgets`, `::hiding a widget moves it to the add list; Done saves the layout and returns to the view` |
| R8 | Each widget shows its data, empty state and fits a narrow card | `frontend/test/widgets/overview_widgets_test.dart` |
| R9 | Net worth has a year-to-date range and a past month / YTD / 12-month strip | `frontend/test/screens/dashboard_net_worth_filter_test.dart`, `frontend/test/core/*` |
| R10 | The menu groups the three budget screens and lists the Home planner | `frontend/test/widgets/nav_drawer_test.dart` |
| R11 | Settings shows the app and server versions and flags a mismatch; the three version sources agree | `frontend/test/widgets/version_rows_test.dart`, `frontend/test/core/app_version_test.dart`, `backend/tests/test_home.py::test_the_server_reports_its_release_version` |

## Limitations

- Customizing edits a simplified view of each widget (name and description), not a live preview.
- "Ledger activity" and "Safe to spend" widgets are not included.
- The Investments widget shows total value, the change this year and the largest accounts; there is no daily movers list because the API has no daily price change.
- The Review / Fix actions in Needs attention open the matching existing screens rather than a pre-filtered view.
