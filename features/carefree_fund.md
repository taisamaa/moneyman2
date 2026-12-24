# Carefree fund

## Description

A ledger can have **Carefree funds** (Goals tab; one or several: v0.13.3 lets you add more, and the server can cap how many each member may make with `CAREFREE_MAX_FUNDS_PER_USER`): a set amount is added on the 1st of every month, and any expense the member tags
**Carefree** (a None / fund-name chooser on the transaction sheet and on Add transaction, next to the trip tag; an expense is in one fund at most) is taken out of it. It runs from the month it
is made until it is deleted and can go below zero, when the card and a banner on Goals turn orange and tagging says so on the spot.
The monthly amount can be changed at any time; the new amount applies from the 1st of **next** month, so a change on June 14 leaves June at
the old amount. Account balances never change: the fund is an earmark, like a goal.

The balance is never stored. It is the top-ups so far (one per month from `started_on`, each at the amount in force that month, from
`carefree_rates`) minus the tagged expenses, worked out on every read, so editing, deleting, importing or re-tagging a transaction cannot
leave it wrong. Deleting the fund clears the tag and keeps the transactions.

## Requirements & Test Cases

| # | Requirement | Test Case |
|---|---|---|
| R1 | The first month counts; each month adds one top-up; it runs across a year end | `backend/tests/test_carefree.py::test_first_month_counts_*`, `::test_it_runs_across_a_year_end` |
| R2 | A change made on June 14 starts in July; June keeps the old amount | `::test_a_change_made_on_june_14_starts_in_july`, `::test_service_dates_are_injectable` |
| R3 | A fund that starts next month has nothing yet; changing it before it starts changes its first month | `::test_a_fund_that_starts_next_month_*`, `::test_changing_the_amount_before_the_fund_starts_*` |
| R4 | A tagged expense comes out; untagged does not; tagging, untagging, editing and deleting keep the balance right | `::test_a_tagged_expense_*`, `::test_tagging_and_untagging_*`, `::test_editing_the_amount_or_deleting_*` |
| R5 | Below zero is reported (`negative`) and recovers | `::test_going_below_zero_is_reported_and_recovers`, `frontend/test/widgets/carefree_test.dart` (orange card, banner) |
| R6 | Tagging needs a fund and an expense | `::test_tagging_needs_a_fund_and_an_expense` |
| R7 | One fund per ledger; bad amounts refused; another ledger cannot see or tag this one's data | `::test_creating_a_fund_*`, `::test_a_bad_amount_is_refused`, `::test_another_ledger_has_its_own_fund_*` |
| R8 | Deleting clears the tag, keeps the transactions; account balances untouched | `::test_deleting_the_fund_*`, `::test_the_fund_never_touches_an_account_balance` |
| R9 | The migration adds the tables and the tag and downgrades cleanly | `backend/tests/test_v0_13_1_migration.py` |
| R10 | The sheet says what saving will do, shows the schedule, asks before deleting | `frontend/test/widgets/carefree_test.dart` |
| R11 | Several funds per ledger, each with its own balance, amount change and deletion; an expense is in one fund and can be moved; names unique; another ledger's fund is refused | `backend/tests/test_carefree_multi.py`, `test_ledger_isolation_matrix.py` |
| R12 | A server setting can limit funds per member, and the app shows the server's message | `test_the_per_user_limit_is_a_server_setting`, `carefree_test.dart` ("several funds") |
| R13 | Apps released before v0.13.3 keep working against several funds (the old routes mean the oldest fund) | `test_older_apps_*` |
| R14 | The migration drops the one-per-ledger rule, keeps existing funds and tags, and downgrades | `backend/tests/test_v0_13_1_migration.py::test_many_funds_migration_*` |
| R15 | Money can be added to a fund from an income stream, as dollars or a percentage of the month's deposits; it raises the balance and uses up the stream; bad amounts are refused | `backend/tests/test_carefree_add_money.py::test_adding_dollars_*`, `::test_a_percentage_*`, `::test_either_dollars_or_a_percentage_*` |
| R16 | Several funds share a stream until it has nothing left; a stream with no deposits this month, or another ledger's stream or fund, is refused | `::test_several_funds_share_a_stream_*`, `::test_a_stream_with_no_deposits_*`, `::test_another_ledgers_*`, `test_ledger_isolation_matrix.py` |
| R17 | A stream with an income category counts only that category's deposits; an income category with deposits is itself a stream (so bank-synced paychecks work), unless an income source already owns it | `::test_a_stream_with_an_income_category_*`, `::test_an_income_category_with_deposits_*`, `::test_a_category_that_belongs_*`, `::test_a_stream_is_either_*`, `::test_another_ledgers_category_*` |
| R18 | An addition can be edited or deleted (the stream is freed, the balance follows); the history survives a deleted stream; this month's income or an earlier month's (R24) | `::test_deleting_or_editing_*`, `::test_the_history_lists_*`, `::test_a_month_before_the_fund_counts_*` |
| R19 | What is set aside each month (top-up plus additions) is a "Carefree" expense in the budget snapshot and reduces Net saved; the year view adds the months | `::test_money_set_aside_is_a_carefree_expense_*`, `::test_two_funds_add_up_*`, `::test_the_year_view_*` |
| R20 | Spending paid from a fund leaves its category and is not counted twice; spending beyond what was set aside is charged and falls away as it is recouped; earlier months are unchanged | `::test_spending_paid_from_a_fund_*`, `::test_spending_beyond_*`, `::test_earlier_months_*`, `::test_a_fund_that_counts_from_a_later_month_*` |
| R21 | The Money Map shows Carefree as a bar and a slice and the slices still add up to money in | `::test_the_money_map_shows_carefree_*` |
| R22 | The migration adds the table and `budget_from` (existing funds count from the upgrade month) and downgrades | `backend/tests/test_v0_16_0_migration.py` |
| R23 | The Add money sheet lists streams with what is left, sends dollars or a percent, refuses more than is left before asking, lists and removes additions; the card has its own Add money button | `frontend/test/widgets/carefree_add_money_test.dart` |
| R24 | Money can be taken from this month's income or any earlier month's: the stream list can be asked for a month, every income stream is listed (with nothing left when it had no deposits), a percentage is of that month's deposits, each month's stream is shared between funds separately, and the addition is an expense in the budget of the month it was added (earlier months' budgets are unchanged); a future month and one before 2000 are refused | `backend/tests/test_carefree_add_money.py::test_money_can_be_taken_from_an_earlier_months_income_*`, `::test_the_stream_list_can_be_asked_*`, `::test_a_percentage_is_taken_of_the_earlier_*`, `::test_an_earlier_months_pool_*`, `::test_an_earlier_month_with_no_deposits_*`, `::test_editing_an_addition_from_an_earlier_*`, `::test_an_addition_made_before_v0_16_2_*`, `::test_a_future_month_*` |
| R25 | The migration adds `income_month` (old rows read as their own month) and downgrades, keeping an earlier month's money in that month | `backend/tests/test_v0_16_0_migration.py::test_income_month_*` |
| R26 | The Add money sheet steps back through earlier months (never past this one), lists that month's streams, sends the month, refuses a stream with no deposits that month, and shows "from <month> income" in the history | `frontend/test/widgets/carefree_add_money_test.dart` |

## Limitations

- Tagging only applies to expenses (not credits or income), and to one fund each. The limit on funds is per member (the one who created them) within a ledger; unset means no limit.
- The alert is in the app (a banner, the orange card, a message when tagging). There is no push notification.
- **From v0.16.0 the fund is part of the monthly budget.** Each month what is set aside (the monthly top-up plus money added from an income stream) is a "Carefree" expense in the budget table, the Money Map and the budget progress total, and an expense tagged to the fund no longer counts in its category (its cost was counted when the money was set aside). Spending beyond what was set aside since the fund began counting is charged to the month it happens in and falls away as later top-ups cover it, so what has been charged in all is the larger of what was set aside and what was spent. This applies from each fund's `budget_from` month (the upgrade month for funds that already existed); earlier months are unchanged. The Expenses list and summary and the Dashboard cash flow still show every purchase, so their spending total can differ from the budget's by the Carefree line.
- An income stream is an income source (only hand-entered accounts can have one) or an income category (all income categories are listed, with nothing left when they had no deposits in the chosen month) (which works for bank-synced accounts). A source's money for a month is the income deposits in its account that month, narrowed to its income category when it has one; a category's is every income deposit in that category. A category that is a source's own is not offered twice, but a source with no category and a category stream on the same account can each be offered the same deposit. A refund of an expense paid from a fund counts as an ordinary credit, and spending is counted on the day it was made even when spread over months.
- **From v0.16.2 the income can be from an earlier month**, not only this one (`income_month`); it is always an expense in the budget of the month it was added, so earlier budgets never change. Each month's income of a stream is its own pool.
- Months are calendar months, added on the 1st; there is no per-day proration.
