# Rename rules

## Description

A **rename rule** turns cryptic bank text into a name you recognise: when a transaction's *original* description contains the
match text (e.g. `COT*HTL`, a Capital One Travel hotel booking) it is shown as the new name ("Capital One Travel - Hotel"),
optionally filed under a category too. Matching is a **literal, case-insensitive "contains"** (so the `*` is just a
character). A rule always applies to **future** syncs/imports; applying it to **existing** transactions is an opt-in checkbox.
The bank's wording is kept (`transactions.original_description`), so renames never hide what classification (HYSA, Zelle…)
and later rules match on. Tapping a transaction offers Delete, **New rename rule from this**, and **Edit rule** for any rule
that already matches. Overlapping rules that would name things differently are never resolved silently — the user must
replace the old one or change theirs. Plan: `docs/planned/v0.10.3.md` item 4.

## Requirements & Test Cases

All in `backend/tests/test_description_rules.py` unless noted.

| # | Requirement | Test Case |
|---|---|---|
| R1 | Match is literal, case-insensitive contains (`*` is not a wildcard) | `test_matching_is_literal_case_insensitive_contains` |
| R2 | The original text is kept and returned | `test_the_original_text_is_kept_and_listed` |
| R3 | Existing transactions change only when asked; the preview counts them | `test_existing_transactions_are_untouched_unless_asked` |
| R4 | Future syncs (added and modified) are renamed and keep their original | `test_future_syncs_are_renamed_and_keep_their_original` |
| R5 | A rename never changes classification (a renamed `FID BKG SVC` is still a HYSA move) | `test_a_rename_never_changes_the_hysa_classification` |
| R6 | Editing a rule can re-apply to what it already renamed | `test_editing_a_rule_can_reapply_to_what_it_already_renamed` |
| R7 | Deleting a rule keeps past renames and stops future ones | `test_deleting_a_rule_keeps_past_renames_and_stops_future_ones` |
| R8 | A hand edit also remembers the original | `test_a_hand_edit_remembers_the_original` |
| R9 | The sheet can find the rules matching a transaction (even once renamed) | `test_the_sheet_can_find_the_rules_that_match_a_transaction` |
| R10 | Overlapping rules with different names ask the user (409 + the conflicts); replace resolves; identical text is a duplicate; same-name overlap is fine; editing into a conflict is refused | `test_overlapping_rules_with_different_names_ask_the_user`, `test_replacing_the_conflicting_rule_resolves_it`, `test_same_text_is_a_conflict_even_with_the_same_name_but_an_overlap_with_the_same_name_is_fine`, `test_editing_into_a_conflict_is_also_refused` |
| R11 | If overlapping rules exist anyway, the more specific (longer) one wins | `test_if_overlapping_rules_exist_anyway_the_more_specific_one_wins` |
| R12 | A rule can also set a category — only where it fits the transaction's kind | `test_a_rule_can_also_set_the_category` |
| R13 | Validation; unknown category 404 | `test_validation_and_unknown_category` |
| R14 | Rules belong to a ledger; another ledger can't see or touch them | `test_rules_belong_to_their_ledger`, `test_ledger_isolation_matrix.py` (3 new routes) |
| R15 | Migration adds the table; downgrade restores the bank's original wording | `test_migration_adds_the_table_and_downgrade_restores_original_wording` |

Flutter: `test/widgets/rename_rule_sheet_test.dart` (match-text suggestion); hand-tested on an Android phone (new rule from a
transaction with category + apply-to-existing, edit-rule row, conflict dialog).

## Known limits

- Matching is "contains" only (no regex, no "starts with"). A short match text can catch more than intended — the live
  "N existing transactions match" count is the guard.
- The category a rule sets overrides an existing category on the transactions it is applied to (explicit opt-in).
- Not applied to transactions typed in by hand (manual entry), only to synced and imported ones.
- Same-name overlapping rules are allowed; a user can't set an explicit priority.
