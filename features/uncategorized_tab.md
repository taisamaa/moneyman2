# Uncategorized tab — nothing real is hidden

## Description

Before this, a bank line the app couldn't place could vanish: a Plaid `TRANSFER_OUT` / `LOAN_PAYMENTS` on a bank account was
stored as the invisible `billpay`, and an ATM withdrawal went in as an uncategorized expense nobody was prompted about. Now such
lines get kind **`uncategorized`** and appear in a new **Uncategorized** tab on Expenses (next to Spending / Income / Credits /
HYSA), counted on the tab, in no total. Tap any line and **"Treat this as"** Spending, Income, Credit, From/To HYSA, a Hidden
payment, or leave it Uncategorized (choosing Spending/Income then shows the category chips). A **Hidden payments** switch in the
tab lists the card payments hidden by design (kind `billpay`) so they can be reviewed and re-kinded too. Plan:
`docs/planned/v0.10.3.md`.

## UI (Material 3)

The Expenses view switcher is a row of **scrollable primary tabs** (`widgets/kind_tabs.dart`: Spending / Income / Credits / HYSA /
Uncategorized, accent-coloured indicator, count `Badge` on Uncategorized) — the M3 pattern for several peer views of one list. The
two-way switches under them (From/To HYSA, To sort/Hidden payments) are M3 `SegmentedButton`s (`SubSegments`). Because the
Uncategorized tab can sit off the edge of a phone-width bar, a tonal banner ("N lines need a decision · Review") on the other views
opens it. Widget tests: `test/widgets/kind_tabs_test.dart` (narrow width, app theme, badge, tap, scroll, external change).

## Rules (bank accounts)

- `ATM DEBIT` / `ATM WITHDRAWAL` / `ATM W/D` going out → **uncategorized** (it may be spending or just cash on hand; not guessed).
- `ATM CASH DEPOSIT` and an inbound `TRANSFER_IN` (e.g. an ACH from a work account) → **income**.
- Outbound Zelle/Venmo → **expense**. Card-payment wording (autopay, crcardpmt…) stays hidden **billpay**.
- Any other Plaid `TRANSFER_OUT` / `LOAN_PAYMENTS` the app can't place → **uncategorized**.
- Credit-card accounts are unchanged (a payment into a card is a hidden `billpay`).

## Requirements & Test Cases

`backend/tests/test_uncategorized.py` unless noted.

| # | Requirement | Test Case |
|---|---|---|
| R1 | ATM withdrawals and unplaced transfers surface as uncategorized; ATM deposits are income; card payments stay hidden | `test_sync_surfaces_what_it_cannot_place_and_still_hides_card_payments`, `test_income_credits_hysa.py::test_bank_account_kinds`, `::test_plaid_classification` |
| R2 | Uncategorized is counted but is in no total (summary, budget snapshot) | `test_uncategorized_is_counted_but_never_in_the_totals` |
| R3 | The user can turn an uncategorized line into any kind | `test_the_user_can_turn_an_uncategorized_line_into_any_kind` |
| R4 | A kind change drops a category that no longer fits, or takes a fitting one in the same request; a wrong-kind category is refused | `test_a_kind_change_drops_a_category_that_no_longer_fits_or_takes_a_fitting_one` |
| R5 | Migration surfaces already-buried rows (bank accounts only; manual, categorized and card rows untouched) and downgrades | `test_migration_surfaces_buried_rows_and_downgrades` |

Flutter: static analysis + widget/unit tests. **Hand-tested on an Android phone (2026-10-04):** the five-tab row with the count badge,
To sort / Hidden payments switch, an ATM debit re-kinded to Spending + a category (tab count, expenses and Net all updated), and a
hidden card payment listed under Hidden payments.

## Known limits

- It can only show what Plaid/imports actually deliver: a transaction that never syncs won't appear anywhere.
- The ATM patterns live in one constant (`ATM_WITHDRAWAL_PATTERNS`); other bank wording needs adding there.
- Re-kinding a line is per transaction (no "apply to all like this" yet).
