# Home planner (v0.11.0)

## Description

A mortgage planner for any buyer (first-time buyer is an option), in the menu next to Budget. It turns a price into a monthly payment (principal and interest, tax, insurance,
HOA, mortgage insurance), the cash needed to close, how the payment fits lender limits for the income, the cost over the life of the loan with extra payments, and what-if
changes. A second tab works backward from income, debts and savings to a price range, and a third compares saved scenarios.

It starts empty. **Prefill from my ledger** fills income (estimated from Paycheck deposits) and savings from the goal being saved for the home. The interest rate starts at the weekly
national average and can be changed; one tap returns to the average. Conventional, FHA and VA loans are supported.

## Requirements & Test Cases

| # | Requirement | Test Case |
|---|---|---|
| R1 | The payment, PMI, FHA and VA costs, the fit against limits and the cash needed match independent calculations | `frontend/test/core/mortgage_math_test.dart` |
| R2 | The affordable price range is solved so the full payment fits each limit level | `mortgage_math_test.dart::the price found really produces the payment cap` |
| R3 | The screen starts empty, calculates once a price and rate exist, and asks for income rather than judging without it | `frontend/test/screens/home_planner_screen_test.dart::starting empty` |
| R4 | The rate starts at the weekly average, is marked "your rate" when changed, and the average can be restored; changing the term follows the average only until the rate was changed by hand | `home_planner_screen_test.dart::the interest rate` |
| R5 | If the average cannot be loaded the planner says so and waits for a rate; nothing is invented | `home_planner_screen_test.dart::if the average cannot be loaded...`, `backend/tests/test_home.py::test_with_no_cache_and_no_network_there_are_no_rates_and_nothing_is_invented` |
| R6 | The server caches the weekly rates, retries sparingly, and falls back to the last good values | `backend/tests/test_home.py::test_rates_are_cached_so_the_survey_is_not_asked_on_every_request`, `::test_a_failed_attempt_is_not_repeated_on_every_request` |
| R7 | Prefill fills income and savings, and says income is an estimate; it does not guess monthly debts | `home_planner_screen_test.dart::prefill`, `backend/tests/test_home.py::test_prefill_reports_what_is_owed_but_does_not_guess_monthly_payments` |
| R8 | The planner can set the home goal's target to the cash needed | `home_planner_screen_test.dart::Set my goal target updates the goal with a rounded-up figure` |
| R9 | Scenarios are saved, listed, compared, opened and removed, and are private to the member | `home_planner_screen_test.dart::Scenarios`, `backend/tests/test_home.py::test_scenarios_are_private_to_the_member_who_saved_them` |

## Limitations

- Estimates only. PMI, closing costs, taxes and insurance use common national assumptions and are editable.
- The 20-year rate is the midpoint of the published 30- and 15-year averages, not a published figure. FHA and VA rates are not published separately; the conventional average is used.
- Income from Paycheck deposits is take-home pay, so gross income is estimated by dividing by 0.75. The screen says so and the field is editable.
- Monthly debts are not read from the ledger (loan payments are not tracked); the member enters them.
- Selling a current home, USDA and jumbo loans are not included.
- Rates need the server to reach `fred.stlouisfed.org` over HTTPS. Without that the cached value is used, or the member types a rate.
