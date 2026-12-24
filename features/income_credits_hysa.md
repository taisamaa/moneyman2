# Income, credits and the HYSA

## Description

Inbound money is no longer hidden. A Plaid-synced bank line labelled `TRANSFER_IN` (an ACH from an employer, an ATM/cash
deposit) was stored as `billpay` ("saved but invisible") and appeared in no tab or total; it is now **income**. Inbound
**Zelle/Venmo** are **credits** (offset spend in Net saved, not income). **`FID BKG SVC`** lines (Fidelity, the user's HYSA)
are **From HYSA** / **To HYSA** (kinds `hysa_from` / `hysa_to`), never income or expense. Budget snapshot:
`Net saved = income + credits − expenses`; separately `Next month starts with = Net saved + From HYSA − To HYSA`. The
Expenses screen gets a fourth tab, **HYSA**, with a From/To toggle. Plan: `docs/planned/v0.10.3.md`.

## Requirements & Test Cases

All in `backend/tests/test_income_credits_hysa.py` unless noted.

| # | Requirement | Test Case |
|---|---|---|
| R1 | Bank account: `FID BKG SVC` inbound = From HYSA, outbound = To HYSA (case/spacing insensitive) | `test_bank_account_kinds` |
| R2 | Inbound Zelle/Venmo = credit; outbound Zelle/Venmo stays an expense | `test_bank_account_kinds` |
| R3 | Inbound ACH / ATM deposit = income | `test_bank_account_kinds`, `test_plaid_classification` |
| R4 | Credit-card statements/accounts are unaffected by the bank rules; card payments stay hidden `billpay` | `test_card_statements_are_unaffected_by_the_bank_rules`, `test_plaid_classification` |
| R5 | Plaid `TRANSFER_IN` → income, but our wording (HYSA, Zelle) beats Plaid's generic label; `TRANSFER_OUT` / `LOAN_PAYMENTS` stay hidden | `test_plaid_classification` |
| R6 | A real sync stores each new kind end to end | `test_sync_stores_the_new_kinds_end_to_end` |
| R7 | Expense summary: net includes credits; HYSA reported separately, billpay excluded | `test_expense_summary_net_includes_credits_and_reports_hysa_separately` |
| R8 | Snapshot: Net saved = income + credits − expenses; next-month start = saved + from − to HYSA; months don't leak | `test_budget_snapshot_net_saved_and_next_month_start`, `test_hysa_lines_are_listed_by_kind_and_other_months_do_not_leak` |
| R9 | A transaction can be re-kinded to/from the new kinds; bogus kinds rejected | `test_a_transaction_can_be_moved_into_and_out_of_the_new_kinds` |
| R10 | Migration reclassifies existing synced rows (bank accounts only, manual rows untouched, category dropped) and downgrades | `test_migration_reclassifies_existing_rows_and_downgrades` |

Flutter: static analysis; hand-tested on an Android phone (Expenses → HYSA both directions, 4-column net strip, budget
snapshot totals incl. amounts ≥ $1,000 not wrapping).

## Known limits

- The patterns live in two constants (`HYSA_PATTERNS`, `P2P_CREDIT_PATTERNS` in `services/expense_import_service.py`); not
  user-editable yet. Any Fidelity brokerage move (not only the HYSA) matches `FID BKG SVC`.
- An own-account transfer that is not Fidelity and not Zelle/Venmo counts as income (use ignore on that transaction).
- Next-month start is a per-month figure, not a running balance across months.
- The Fidelity side of a move stays an investment transaction in the Invest tab; only the checking-side line feeds HYSA.
