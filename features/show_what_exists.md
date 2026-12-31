# Show only what the ledger has

Sections for things nobody has are noise, so a section appears when the ledger has something to put in it (issue #9). Accounts linked
through a bank and accounts entered by hand count the same.

| # | Requirement | Test |
|---|---|---|
| R1 | Invest offers Savings only with a savings, investment or tagged account; Retirement only with a retirement account | `test_invest.py`, `invest_screens_test.dart` |
| R2 | All accounts is always offered, because it is where an account is added | `invest_screens_test.dart` |
| R3 | With one section there is no switcher | not covered by a test |
| R4 | Expenses offers Income, Credits, HYSA and Uncategorized only if the ledger has ever had such a line (Uncategorized also for hidden payments) | `test_invest.py` (summary `kinds_present`) |
| R5 | A server that does not answer either question gets every section, as before | code path in both screens |

Contribution-limit cards follow their own rules: see `contribution_limits.md`.
