# Room left to contribute (#10)

## Description

For each yearly IRS limit that applies to an account in the ledger, how much has gone in, how much room is left and by
when. Shown at the top of Invest > Retirement.

## Requirements & Test Cases

| # | Requirement | Test Case |
|---|---|---|
| R1 | No account with a limit means no section | `backend/tests/test_contribution_limits.py::test_no_accounts_means_no_cards`, `frontend/test/screens/invest/contribution_limits_test.dart` |
| R2 | Only limits for accounts the ledger has are returned | `test_contribution_limits.py::test_only_limits_for_accounts_the_ledger_has` |
| R3 | 401(k)/403(b)/TSP share one limit, IRAs share one, 457(b) is separate | `test_contribution_limits.py::test_accounts_that_share_a_limit_share_a_card` |
| R4 | SEP, SIMPLE, HSA and TSP each get their limit | `test_contribution_limits.py::test_each_account_type_gets_its_own_limit` |
| R5 | Age band changes the limits | `test_contribution_limits.py::test_age_band_changes_the_limits` |
| R6 | HSA family cover | `test_contribution_limits.py::test_family_hsa_cover` |
| R7 | An account nothing goes into has no card until asked | `test_contribution_limits.py::test_an_account_with_nothing_going_in_has_no_card_until_asked` |
| R8 | In December, next year's limits are offered and start at zero | `test_contribution_limits.py::test_next_year_starts_empty_for_an_account_paid_into_this_year` |
| R9 | A typed paystub figure replaces the bank's and can be removed | `test_contribution_limits.py::test_a_typed_figure_replaces_the_banks_and_can_be_removed` |
| R10 | An amount the bank does not report is unknown, not zero | `test_contribution_limits.py::test_an_account_the_bank_says_nothing_about_is_unknown_not_zero` |
| R11 | A limit can be corrected | `test_contribution_limits.py::test_a_limit_can_be_corrected` |
| R13 | Over a limit shows the amount over | `contribution_limits_test.dart` |
| R12 | Another ledger cannot write to an account | `test_contribution_limits.py::test_another_ledger_cannot_type_into_this_account`, `test_ledger_isolation_matrix.py` |

## Limitations

- Limits ship in `services/contribution_limits_service.LIMITS` (2026 and 2027). A new year needs a release; a member can
  correct a figure but not add a year.
- An employer match that Plaid labels as a contribution is counted against the member's limit. Typing the paystub figure
  fixes it. HSA employer money does count toward the limit.
- IRA and HSA money paid between January and the April deadline is counted in the year it was paid, even if it was meant
  for the year before. Type the figure to correct it.
- Accounts in the ledger are assumed to be the viewing member's own. Age and HSA cover are stored per member, typed
  figures per account.
- Roth IRA income limits, the SEP 25%-of-pay cap and one person's plans at two employers' catch-up rules are not checked.
