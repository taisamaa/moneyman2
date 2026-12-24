# Ledgers

## Description

A **ledger** owns everything financial (accounts and their history, categories and rules, buckets, trips, budgets, Plaid
links); a person sees a ledger only by being a **member**. One backend hosts many ledgers; a user is in one, several or none
and switches between them; one **admin** per instance creates/deletes ledgers, decides membership and Plaid keys, and has no
implicit access to a ledger's contents. Full definition, rules, upgrade behavior and limits: `docs/LEDGERS.md`.

## Requirements & Test Cases

Backend tests are in `backend/tests/test_ledgers.py` unless noted; `test_ledger_isolation_matrix.py` and
`test_ledger_ownership_migration.py` are the other two core files.

| # | Requirement | Test Case |
|---|---|---|
| R1 | A fresh install is one admin and one default ledger the admin is in | `test_fresh_install_has_one_default_ledger_with_the_admin_in_it`, `test_ledger_ownership_migration.py::test_fresh_install_has_an_admin_and_one_default_ledger_with_the_admin_in_it` |
| R2 | While there is one ledger every new user joins it; after more exist, new users still join the default unless told otherwise | `test_while_there_is_one_ledger_every_new_user_joins_it`, `test_a_new_user_joins_the_default_ledger_even_after_more_ledgers_exist` |
| R3 | `X-Ledger-Id` picks the ledger; each ledger has its own data | `test_the_header_picks_the_ledger_and_each_ledger_has_its_own_data` |
| R4 | A ledger you aren't in is refused and never trusted (unknown id looks identical) | `test_a_header_for_a_ledger_you_are_not_in_is_refused_and_never_trusted` |
| R5 | Activating a ledger sets the fallback; another device's switch never redirects a request that names its ledger | `test_activating_a_ledger_sets_the_fallback_for_requests_that_name_none`, `test_another_devices_activation_never_redirects_a_request_that_names_its_ledger`, `test_activating_a_ledger_you_are_not_in_is_403` |
| R6 | A user in no ledger gets `no_ledger` on data endpoints but can sign in and ask | `test_a_user_in_no_ledger_gets_the_no_ledger_error_but_can_still_log_in_and_ask` |
| R7 | Members share accounts, transactions, history, investments, trips, categories, rules, buckets, budgets, spend | `test_members_of_a_ledger_see_each_others_accounts_and_can_edit_their_transactions`, `test_balance_history_investments_and_trips_follow_ledger_membership`, `test_categories_and_rules_belong_to_the_ledger_not_the_member`, `test_buckets_belong_to_the_ledger_and_are_shared_by_its_members`, `test_budgets_api.py::test_members_of_one_ledger_share_categories_budgets_and_spend` |
| R8 | A non-member sees and touches nothing of another ledger | `test_a_non_member_sees_and_touches_nothing_of_another_ledger`, `test_multi_user_isolation.py` |
| R9 | Every id-addressed route (all 41) refuses a user from another ledger; bulk delete deletes nothing of another ledger's | `test_ledger_isolation_matrix.py` (incl. `test_the_matrix_covers_every_id_route_the_app_exposes`) |
| R10 | Categories/rules/names are per ledger; names unique per ledger, reusable across ledgers | `test_a_category_in_one_ledger_does_not_exist_in_another_and_names_can_repeat`, `test_account_names_are_unique_per_ledger_not_per_instance`, `test_rules_are_per_ledger`, `test_mapping_is_per_kind_and_per_ledger` |
| R11 | Per-account sharing is gone | `test_per_account_sharing_is_gone` |
| R12 | Expense mode, budget year and Plaid keys are per ledger | `test_expense_mode_is_a_ledger_setting`, `test_the_budget_year_is_a_member_setting_per_ledger`, `test_plaid_credentials_settings.py` |
| R13 | Admin creates an EMPTY ledger (own starter categories); the admin is not auto-added and can't see in until added; existing users don't move | `test_admin_creates_an_empty_ledger_with_its_own_starter_categories`, `test_creating_a_ledger_does_not_move_existing_users` |
| R14 | Ledger names validated/unique; only the admin manages ledgers, membership, requests | `test_ledger_names_are_validated_and_unique`, `test_only_the_admin_can_manage_ledgers` |
| R15 | Admin adds/removes members; removal revokes access at once and clears last-used | `test_admin_adds_and_removes_members`, `test_removing_a_member_revokes_access_immediately_and_clears_their_last_used` |
| R16 | Delete needs the exact name; default undeletable; cascade leaves no orphans and touches no other ledger; Plaid links revoked best-effort | `test_deleting_a_ledger_needs_its_exact_name_and_removes_everything_in_it`, `test_the_default_ledger_cannot_be_deleted`, `test_deleting_a_ledger_clears_everyones_last_used_pointer`, `test_deleting_a_ledger_leaves_no_orphans_anywhere_and_touches_nothing_in_other_ledgers`, `test_deleting_a_ledger_revokes_its_plaid_links_at_plaid`, `test_deleting_a_ledger_still_works_when_plaid_revocation_fails` |
| R17 | Users/invites can name their ledgers; none → default | `test_admin_can_create_a_user_straight_into_named_ledgers`, `test_an_invite_carries_its_ledgers_and_the_invitee_joins_them`, `test_an_invite_without_ledgers_lands_in_the_default_ledger`, `test_invites.py` |
| R18 | Join requests: only a user in no ledger is offered names; request → approve/deny; direct add clears it; only admin resolves | `test_only_a_user_in_no_ledger_is_offered_ledger_names_to_request`, `test_request_then_admin_approves_and_the_user_gets_in`, `test_admin_can_deny_a_request`, `test_adding_a_member_directly_also_clears_their_pending_request`, `test_a_user_who_is_already_in_a_ledger_cannot_request_another`, `test_requesting_a_missing_ledger_is_404`, `test_only_the_admin_resolves_requests` |
| R19 | Exactly one admin; transfer hands it over; can't create/invite an admin; only the admin transfers | `test_transfer_hands_the_admin_role_over_and_demotes_the_old_admin`, `test_there_is_always_exactly_one_admin`, `test_transfer_rejects_self_unknown_and_inactive_targets`, `test_only_the_admin_can_transfer`, `test_a_user_cannot_be_created_or_invited_as_an_admin`, `test_ledger_ownership_migration.py::test_a_second_admin_is_now_rejected_by_the_database` |
| R20 | Plaid: credential sets (secrets never returned, encrypted), per-ledger keys, env keys for the default ledger only, banks keep their keys, safe deletion | `test_plaid_credentials_settings.py` (19 tests) |
| R21 | Upgrade collapses v0.10.1 into one default ledger, merging/suffixing duplicates, carrying Plaid keys, demoting extra admins; reversible | `test_ledger_ownership_migration.py` (6), `test_budget_ledger_migration.py` (v0.10.1 migrations still pass), `test_multi_user_migration.py` |
| R22 | A removed member's accounts stay with the ledger (and keep feeding its trip-bucket link) | `test_trip_bucket_link.py::test_a_removed_members_accounts_stay_with_the_ledger_and_their_trip_spend_still_counts` |
| R23 | App: no-ledger screen lists names, sends requests, shows pending; gate shows the app only with a ledger and rebuilds it on switch; choice remembered and cleared on session end | `frontend/test/screens/no_ledger_screen_test.dart`, `frontend/test/widgets/ledger_gate_test.dart`, `frontend/test/widgets/ledger_picker_test.dart` |

## Limitations

See `docs/LEDGERS.md` § Known limits. The ones that matter most day to day: no cross-ledger view, no moving an account
between ledgers, no per-ledger roles, ledger names visible to a user in no ledger, the price-API key stays per user, and the
new Flutter screens were hand-tested on an Android phone except create-user/invite with ledgers, Make admin and the web build.
