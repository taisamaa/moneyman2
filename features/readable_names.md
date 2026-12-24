# Readable transaction names

## Description

A bank describes a purchase as `WHOLEFDS MKT #10289 SEATTLE WA` or `SQ *BLUE BOTTLE COFFEE 8005551234`. Since v0.13.0 a new
transaction is shown with a readable name, and the bank's own wording is kept (as `original_description`, shown in the app as
"Bank wording"). The name comes from, in order: the member's own rename rule, Plaid's own name for the merchant when the line came
from a bank link (`merchant_name`, else a confident merchant counterparty; Plaid calls the older `name` field "legacy ... not
actively maintained"), then a local clean-up of the bank's text (`core/readable_name.py`). Lines already stored can be tidied by the
member on the Category rules screen ("Readable names").

Classification (Zelle/Venmo, transfers, HYSA), categorizing, trip detection and recurring-charge grouping (`merchant_normalized`) keep
reading the bank's wording, so a readable name never changes what a line is or splits an existing recurring group.

Not built, on purpose: merchant logos (Plaid's `logo_url`), and Plaid's paid Enrich API for imported files.

## Requirements & Test Cases

| # | Requirement | Test Case |
|---|---|---|
| R1 | Bank boilerplate, processor prefixes, store/reference/phone numbers are removed and SHOUTING capitals fixed | `backend/tests/test_readable_names.py::test_tidy` |
| R2 | Text that is already readable, check numbers and empty input are left alone; the result is never empty and is idempotent | `test_readable_names.py::test_tidy`, `::test_tidy_never_returns_less_than_something_readable`, `::test_tidy_is_idempotent` |
| R3 | A known city and state let a trailing location be removed; without them nothing is guessed | `::test_tidy_uses_the_known_city_and_state_to_cut_a_trailing_location` |
| R4 | Plaid's `merchant_name`, else a HIGH/VERY_HIGH merchant, marketplace or income-source counterparty, is the readable name; payment apps and low confidence are not | `::test_plaid_display_*` |
| R5 | A synced line shows Plaid's name and keeps the bank wording; grouping stays on the bank wording | `::test_a_synced_line_shows_plaids_merchant_name_and_keeps_the_bank_wording` |
| R6 | A synced line without a merchant is tidied locally, using Plaid's city/state | `::test_a_synced_line_without_a_merchant_is_tidied_locally_using_plaids_city` |
| R7 | An already readable line is stored unchanged with no original | `::test_an_already_readable_line_is_left_alone_and_has_no_original` |
| R8 | Classification still reads the bank's wording (Zelle payment stays an expense) | `::test_classification_still_reads_the_banks_wording` |
| R9 | A rename rule beats Plaid's name and still renames the group | `::test_a_rename_rule_beats_plaids_name` |
| R10 | A modified line is renamed the same way | `::test_a_modified_line_is_renamed_the_same_way` |
| R11 | Imported lines are tidied, the import preview shows the saved name, and re-importing never duplicates | `::test_an_imported_line_is_tidied_*`, `::test_importing_the_same_file_again_*` |
| R12 | "Tidy existing" previews without writing, then renames only untouched lines (not hand-typed, not already renamed, not covered by a rule), is idempotent, keeps grouping | `::test_preview_then_apply_renames_untouched_lines_only` |
| R13 | A tidied line is still found by searching the bank's wording | `::test_a_tidied_line_is_still_found_by_searching_the_banks_wording` |
| R14 | Tidying never touches another ledger and needs a login | `::test_tidy_names_never_touches_another_ledger`, `::test_tidy_names_needs_a_login` |
| R15 | The card shows the count and examples, asks before renaming, reports the result, and handles empty, failed and singular cases | `frontend/test/widgets/tidy_names_card_test.dart` |

## Limitations

- The built-in alias list (about 20 names, `_ALIASES` in `core/readable_name.py`) is not a merchant database. Anything it does not
  recognise is only cleaned, never guessed at. Imports and old history without a known city keep their trailing "SEATTLE WA".
- Existing lines are tidied locally only: the Plaid fields are not stored, so history cannot get Plaid's name until Plaid sends the
  line again (a "modified" event). Plaid's Enrich API could fill this in, but it is a paid product (billed per transaction sent, and
  not on the free Trial plan), so it is left out.
- `merchant_normalized` deliberately stays made from the bank's wording, so recurring charges never regroup. The cost is that two
  different raw strings for one merchant stay separate groups, exactly as before.
- A Plaid `modified` event still resets a hand-edited description (existing behaviour, unchanged).
