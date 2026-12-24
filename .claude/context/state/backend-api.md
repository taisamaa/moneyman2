# Backend: routes

Last regenerated: 2026-11-25. Thin handlers: marshal request and response and call a service (invariant 3). Every protected route depends on
`get_scope` (a `Scope(user_id, ledger_id)`) or `get_current_user` / `get_current_admin_user`. Paths and handlers below are read from the code.
Request and response shapes: `docs/API.md`.

## `backend/api/accounts.py` (prefix `/api/accounts`)

- `GET /api/accounts` -> `get_accounts`
- `POST /api/accounts` -> `create_account`
- `GET /api/accounts/net-worth-breakdown` -> `get_net_worth_breakdown`
- `GET /api/accounts/net-worth-history` -> `net_worth_history`
- `PUT /api/accounts/{account_id}` -> `update_account`
- `DELETE /api/accounts/{account_id}` -> `delete_account`
- `POST /api/accounts/{account_id}/deposit` -> `deposit_to_account`
- `GET /api/accounts/{account_id}/history` -> `account_history`
- `POST /api/accounts/{account_id}/history` -> `add_balance_history_entry`
- `PUT /api/accounts/{account_id}/history/{entry_id}` -> `update_balance_history_entry`
- `DELETE /api/accounts/{account_id}/history/{entry_id}` -> `delete_balance_history_entry`
- `GET /api/accounts/{account_id}/activity` -> `get_cash_activity`
- `GET /api/accounts/{account_id}/analysis` -> `account_analysis`

## `backend/api/buckets.py` (prefix `/api/buckets`)

- `GET /api/buckets` -> `get_buckets`
- `POST /api/buckets` -> `create_bucket`
- `PUT /api/buckets/{bucket_id}` -> `update_bucket`
- `DELETE /api/buckets/{bucket_id}` -> `delete_bucket`
- `GET /api/buckets/{bucket_id}/history` -> `get_bucket_history`
- `POST /api/buckets/{bucket_id}/payments` -> `record_bucket_payment`

## `backend/api/dashboard.py` (prefix `/api/dashboard`)

- `GET /api/dashboard/overview` -> `get_overview`
- `GET /api/dashboard/layout` -> `get_layout`
- `PUT /api/dashboard/layout` -> `save_layout`
- `DELETE /api/dashboard/layout` -> `reset_layout`

## `backend/api/expenses.py` (prefix `/api/expenses`)

- `POST /api/expenses/import` -> `import_expenses`
- `POST /api/expenses/transactions` -> `create_transaction`
- `GET /api/expenses/transactions` -> `get_transactions`
- `GET /api/expenses/export/count` -> `get_export_count`
- `GET /api/expenses/export` -> `export_transactions`
- `PATCH /api/expenses/transactions/{transaction_id}` -> `patch_transaction`
- `DELETE /api/expenses/transactions` -> `delete_transactions`
- `GET /api/expenses/summary` -> `get_summary`
- `GET /api/expenses/plaid-categories` -> `list_plaid_category_groups`
- `POST /api/expenses/plaid-categories` -> `apply_plaid_category_mappings`
- `GET /api/expenses/categories` -> `get_categories`
- `POST /api/expenses/categories` -> `create_category`
- `GET /api/expenses/category-rules` -> `list_category_rules`
- `POST /api/expenses/category-rules` -> `create_category_rule`
- `PUT /api/expenses/category-rules/{rule_id}` -> `update_category_rule`
- `DELETE /api/expenses/category-rules/{rule_id}` -> `delete_category_rule`
- `GET /api/expenses/description-rules` -> `list_description_rules`
- `GET /api/expenses/description-rules/preview` -> `preview_description_rule`
- `POST /api/expenses/description-rules` -> `create_description_rule`
- `PUT /api/expenses/description-rules/{rule_id}` -> `update_description_rule`
- `DELETE /api/expenses/description-rules/{rule_id}` -> `delete_description_rule`
- `GET /api/expenses/transactions/{transaction_id}/rules` -> `rules_for_transaction`
- `GET /api/expenses/recurring` -> `get_recurring`
- `POST /api/expenses/recurring/dismiss` -> `dismiss_recurring`
- `DELETE /api/expenses/recurring/dismiss` -> `undismiss_recurring`
- `GET /api/expenses/budgets` -> `get_budgets`
- `GET /api/expenses/budgets/snapshot` -> `get_budget_snapshot`
- `POST /api/expenses/budgets` -> `create_budget_category`
- `PUT /api/expenses/budgets/{budget_category_id}` -> `update_budget_category`
- `PUT /api/expenses/budgets/{budget_category_id}/amounts` -> `set_budget_amounts`
- `GET /api/expenses/ledger` -> `get_ledger`
- `PUT /api/expenses/ledger` -> `update_ledger`
- `GET /api/expenses/ledger/trip-bucket` -> `get_trip_bucket`
- `GET /api/expenses/ledger/trip-bucket/preview` -> `preview_trip_bucket`
- `PUT /api/expenses/ledger/trip-bucket` -> `set_trip_bucket`
- `DELETE /api/expenses/budgets/{budget_category_id}` -> `delete_budget_category`
- `POST /api/expenses/ignore-description` -> `ignore_description`

## `backend/api/home.py` (prefix `/api/home`)

- `GET /api/home/rates` -> `get_rates`
- `GET /api/home/prefill` -> `get_prefill`
- `GET /api/home/scenarios` -> `list_scenarios`
- `POST /api/home/scenarios` -> `create_scenario`
- `DELETE /api/home/scenarios/{scenario_id}` -> `delete_scenario`

## `backend/api/imports.py` (prefix `/api/import`)

- `POST /api/import/statement` -> `import_statement`

## `backend/api/income_sources.py` (prefix `/api/income-sources`)

- `GET /api/income-sources` -> `list_income_sources`
- `POST /api/income-sources` -> `create_income_source`
- `PUT /api/income-sources/{source_id}` -> `update_income_source`
- `DELETE /api/income-sources/{source_id}` -> `delete_income_source`

## `backend/api/investments.py` (prefix `/api/investments`)

- `GET /api/investments` -> `list_investments`
- `POST /api/investments/refresh-prices` -> `refresh_prices`
- `GET /api/investments/history` -> `portfolio_history`
- `GET /api/investments/performance` -> `portfolio_performance`
- `GET /api/investments/validate-ticker` -> `validate_ticker`
- `GET /api/investments/by-year` -> `portfolio_by_year`
- `GET /api/investments/insights` -> `auto_insights`
- `GET /api/investments/{account_id}` -> `get_investment_detail`
- `GET /api/investments/{account_id}/history` -> `account_history`
- `GET /api/investments/{account_id}/by-year` -> `account_by_year`
- `POST /api/investments/{account_id}/tracking` -> `set_tracking`
- `POST /api/investments/{account_id}/lot-driven` -> `set_lot_driven`
- `POST /api/investments/{account_id}/lots` -> `add_lot`
- `PUT /api/investments/lots/{lot_id}` -> `update_lot`
- `DELETE /api/investments/lots/{lot_id}` -> `delete_lot`
- `POST /api/investments/holdings/{holding_id}/manual-price` -> `set_manual_price`
- `POST /api/investments/holdings/{holding_id}/ticker` -> `rename_holding_ticker`
- `POST /api/investments/{account_id}/contributions` -> `add_contribution`
- `POST /api/investments/{account_id}/import` -> `import_positions`

## `backend/api/market.py` (prefix `/api/market`)

- `GET /api/market/indices` -> `get_indices`

## `backend/api/moneymap.py` (prefix `/api/moneymap`)

- `GET /api/moneymap` -> `get_moneymap`

## `backend/api/repayments.py` (prefix `/api/repayments`)

- `GET /api/repayments/expense/{expense_id}` -> `expense_repayments`
- `GET /api/repayments/credit/{credit_id}` -> `credit_repayments`
- `GET /api/repayments/credit/{credit_id}/suggestions` -> `credit_suggestions`
- `GET /api/repayments/credits/open` -> `open_credits`
- `POST /api/repayments` -> `create_repayment`
- `DELETE /api/repayments/{repayment_id}` -> `delete_repayment`

## `backend/api/routing.py` (prefix `/api/routing`)

- `GET /api/routing` -> `get_routing`
- `POST /api/routing/fix` -> `apply_routing_fix`

## `backend/api/settings.py` (prefix `/api/settings`)

- `GET /api/settings/prices` -> `get_price_settings`
- `GET /api/settings/prices/test` -> `test_price_settings`
- `PUT /api/settings/prices` -> `set_price_settings`
- `GET /api/settings/plaid-credentials` -> `get_plaid_credentials`

## `backend/api/trips.py` (prefix `/api/trips`)

- `GET /api/trips` -> `list_trips`
- `POST /api/trips` -> `create_trip`
- `GET /api/trips/{trip_id}` -> `get_trip`
- `GET /api/trips/{trip_id}/candidate-transactions` -> `get_candidate_transactions`
- `PUT /api/trips/{trip_id}` -> `update_trip`
- `DELETE /api/trips/{trip_id}` -> `delete_trip`

## `backend/routers/admin_ops_router.py` (prefix `/api/admin`)

- `GET /api/admin/health` -> `get_health`
- `GET /api/admin/logs` -> `get_logs`
- `GET /api/admin/backups` -> `get_backups`
- `POST /api/admin/backups` -> `create_backup`
- `POST /api/admin/backups/{filename}/restore` -> `restore_backup`
- `POST /api/admin/restart` -> `restart_backend`
- `GET /api/admin/email-settings` -> `get_email_settings`
- `PUT /api/admin/email-settings` -> `update_email_settings`
- `POST /api/admin/email-settings/test` -> `test_email_settings`

## `backend/routers/auth_router.py` (prefix `/api/auth`)

- `POST /api/auth/login/mfa` -> `login_mfa`
- `POST /api/auth/refresh` -> `refresh`
- `POST /api/auth/logout` -> `logout`
- `GET /api/auth/me` -> `me`
- `POST /api/auth/password` -> `change_password`
- `POST /api/auth/mfa/enroll` -> `mfa_enroll`
- `POST /api/auth/mfa/confirm` -> `mfa_confirm`
- `POST /api/auth/mfa/disable` -> `mfa_disable`
- `POST /api/auth/admin/users` -> `admin_create_user`
- `GET /api/auth/admin/users` -> `admin_list_users`
- `PATCH /api/auth/admin/users/{user_id}` -> `admin_update_user`
- `POST /api/auth/admin/transfer` -> `admin_transfer`
- `POST /api/auth/admin/invites` -> `admin_create_invite`
- `GET /api/auth/admin/invites` -> `admin_list_invites`
- `DELETE /api/auth/admin/invites/{invite_id}` -> `admin_revoke_invite`
- `POST /api/auth/forgot-password` -> `forgot_password`

## `backend/routers/ledger_router.py` (prefix `/api/ledgers`)

- `GET /api/ledgers` -> `my_ledgers`
- `GET /api/ledgers/requestable` -> `requestable`
- `POST /api/ledgers/{ledger_id}/activate` -> `activate`
- `POST /api/ledgers/{ledger_id}/join-requests` -> `request_join`

## `backend/routers/plaid_router.py` (prefix `/api/plaid`)

- `POST /api/plaid/create_link_token` -> `create_link_token`
- `POST /api/plaid/exchange_public_token` -> `exchange_public_token`
- `GET /api/plaid/items` -> `list_items`
- `GET /api/plaid/items/{item_id}/accounts` -> `list_available_accounts`
- `POST /api/plaid/items/{item_id}/accounts` -> `commit_accounts`
- `POST /api/plaid/items/{item_id}/sync` -> `sync_item`
- `POST /api/plaid/items/{item_id}/check` -> `check_item`
- `POST /api/plaid/items/{item_id}/repair-link-token` -> `repair_link_token`
- `POST /api/plaid/items/{item_id}/repaired` -> `repaired`
- `GET /api/plaid/items/{item_id}/events` -> `item_events`
- `POST /api/plaid/items/{item_id}/rescan-categories` -> `rescan_categories`
- `DELETE /api/plaid/items/{item_id}` -> `disconnect_item`
- `GET /api/plaid/expense-mode` -> `get_expense_mode`
- `PUT /api/plaid/expense-mode` -> `set_expense_mode`
- `GET /api/plaid/connection-status` -> `connection_status`

## `backend/main.py`

- `GET /api/version` -> `get_version`
- `GET /invite/{token}` -> `invite_redirect_page`
- `GET /reset-password/{token}` -> `reset_password_redirect_page`
