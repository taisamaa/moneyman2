# Backend: services

Last regenerated: 2026-11-25. Business logic lives here (invariant 3); services take a `Scope` and never import FastAPI request objects (they may
raise `HTTPException`). Each entry is the module's own docstring plus its public functions.

## `account_scope_service.py` (109 lines)

Which accounts count toward the Ledger and net worth. Investment accounts — manual (hand-entered) and synced (Plaid) — always

Public: `is_cash_like_type`, `get_expense_mode`, `is_ledger_visible`, `annotate_ledger_visibility`, `ledger_visible_account_ids`

## `account_service.py` (495 lines)

_No module docstring._

Public: `list_accounts`, `create_account`, `recompute_liability_balance`, `update_account`, `delete_account`, `get_balance_history`, `add_balance_history_entry`, `update_balance_history_entry`, `delete_balance_history_entry`, `get_net_worth_breakdown`, `get_net_worth_history`, `get_account_analysis`, `deposit_to_account`

## `admin_ops_service.py` (169 lines)

Admin-only operational endpoints: backups, log viewing, health, restart. Backup/restore logic is imported straight from scripts/backup_db.py and

Public: `list_backups`, `trigger_backup`, `restore_backup`, `health`, `read_recent_logs`, `restart`

## `auth_service.py` (235 lines)

Registration is admin-gated: only admin_create_user creates rows in UserModel — there is no public self-signup endpoint. See auth_router.py.

Public: `authenticate_user`, `issue_tokens`, `login`, `verify_mfa_challenge`, `refresh_access_token`, `logout`, `change_password`, `enroll_mfa`, `confirm_mfa`, `disable_mfa`, `admin_create_user`, `admin_update_user`, `transfer_admin`

## `bucket_history_service.py` (25 lines)

The contribution history of a bucket (v0.11.0): one row per change to its balance. Callers change `bucket.balance` and then call `log_change` in the same transaction; nothing here commits.

Public: `log_change`, `list_history`

## `bucket_service.py` (566 lines)

_No module docstring._

Public: `require_income_source`, `validate_percent_caps`, `allocation_snapshot`, `bucket_response`, `list_buckets`, `get_history`, `create_bucket`, `delete_bucket`, `record_bucket_payment`, `process_account_deposit`, `update_bucket`

## `budget_service.py` (549 lines)

Budget categories: a ledger-defined spending bucket (e.g. "Food") with a per-month budget, rolling up spend from one or more of the ledger members'

Public: `month_start`, `add_months`, `parse_month`, `month_key`, `load_amounts`, `effective_amount`, `set_amount`, `load_membership`, `members_at`, `set_members`, `excluded_category_ids`, `ledger_expense_categories`, `list_budget_categories`, `create_budget_category` (+3 more)

## `budget_snapshot_service.py` (286 lines)

The budget snapshot: the tabular budget-vs-actual comparison. - view="month": one calendar month — every budget category's budget (the

Public: `snapshot`

## `dashboard_service.py` (226 lines)

The Dashboard Overview (v0.11.0): each member's own widget layout, and the few aggregates the widgets need that no existing endpoint gives (cash flow by month, runway, what needs attention). Everything else on the Overview is read from endpoints that

Public: `default_layout`, `get_layout`, `save_layout`, `reset_layout`, `cash_flow`, `runway`, `attention`, `spending_trend`, `overview`

## `description_rule_service.py` (235 lines)

Rename rules (v0.10.3): "when the bank says `COT*HTL`, call it Capital One Travel - Hotel". Matching is a literal, case-insensitive "contains" on the transaction's ORIGINAL description (whitespace collapsed), so

Public: `find_rule`, `rename_for_new`, `conflicts_for`, `rule_dict`, `list_rules`, `create_rule`, `update_rule`, `delete_rule`, `matching_transactions`, `preview`, `apply_rule_to_existing`, `rules_matching_transaction`

## `email_service.py` (158 lines)

Outbound email — invite/reset links and the annual password-change reminder. Plain stdlib smtplib against whatever SMTP relay the admin

Classes: `EmailNotConfiguredError`, `EmailSendError`

Public: `send_email`, `send_test_email`, `send_invite_email`, `send_password_reset_email`, `send_password_reminder_email`, `run_password_reminder_check`, `send_annual_password_reminders`

## `expense_import_service.py` (412 lines)

Import expense/income transactions from a bank or credit-card statement. Design goals (kept deliberately modular so any one piece can be swapped

Public: `is_p2p`, `is_duplicate_external_id`, `import_expenses`

## `expense_seed_service.py` (136 lines)

Seeds the starter category set + starter categorization rules on first run. MCC data (`static_data/mcc_codes.csv`) is a curated subset of the

Public: `seed_expense_categories`

## `expense_service.py` (556 lines)

Transaction CRUD (manual entry + category correction), summary aggregation, and category listing — everything the Expenses tab API needs

Public: `create_manual_transaction`, `update_transaction`, `list_transactions`, `delete_transactions`, `get_summary`, `list_categories`, `create_category`, `list_category_rules`, `create_category_rule`, `update_category_rule`, `delete_category_rule`

## `export_service.py` (107 lines)

Export the user's own transactions as CSV — self-hosted, so "it's your data" includes being able to get it back out, not just view it in the app.

Public: `count_export`, `export_transactions_csv`

## `goal_service.py` (88 lines)

Goal maths for a bucket (v0.11.0): progress, pace against the target date, the monthly amount still needed, and a projected finish. Pure functions over a bucket's own fields and its history; nothing here writes.

Public: `starting_balance`, `average_monthly_saving`, `pace_info`

## `home_service.py` (95 lines)

Support for the Home planner (v0.11.0). The planner's maths runs in the app; the server provides what the app cannot know on its own: figures from the ledger to prefill, and storage for saved scenarios.

Public: `prefill`, `list_scenarios`, `create_scenario`, `delete_scenario`

## `import_service.py` (353 lines)

Statement import: parse OFX/QFX and CSV files and update account balances. The parsers here are intentionally dependency-free and *tolerant*. Real-world

Classes: `ParsedStatement`

Public: `import_statement`

## `income_source_service.py` (155 lines)

Income sources (v0.11.0): a named income that arrives in one of the ledger's manual accounts. See models/income_source.py.

Public: `paycheck_net`, `list_sources`, `create_source`, `update_source`, `delete_source`

## `instance_settings_service.py` (82 lines)

Instance-wide runtime settings (key/value) — currently just SMTP. See models/instance_setting.py for why this is a separate store from the

Classes: `SmtpSettings`

Public: `get_setting`, `set_setting`, `get_smtp_settings`, `is_email_configured`, `set_smtp_settings`

## `investment_import_service.py` (399 lines)

Import investment positions from Fidelity exports. Two file types are supported, both tolerant of the messy real-world formats:

Classes: `ParsedPosition`, `ParsedPortfolio`

Public: `parse_fidelity_csv`, `parse_positions_from_text`, `import_positions`

## `investment_service.py` (1006 lines)

Investment tracking: holdings, purchase lots, and gain computation. An investment account (``AccountModel.is_investment == True``) owns a set of

Public: `reject_if_plaid_synced`, `scoped_investment_accounts`, `summarize_account`, `build_price_map`, `build_price_and_timestamp_maps`, `list_investment_accounts`, `value_history`, `get_account_detail`, `rename_ticker`, `year_breakdown`, `set_lot_driven`, `refresh_prices`, `add_lot`, `update_lot` (+5 more)

## `invite_service.py` (140 lines)

Self-service account creation via one-time invite tokens an admin generates (see models/user_invite.py for the storage model + design notes).

Public: `create_invite`, `list_invites`, `revoke_invite`, `get_invite_status`, `accept_invite`, `issue_tokens_for_new_user`

## `ledger_service.py` (371 lines)

Ledgers — the unit of data ownership and access (v0.10.2, docs/LEDGERS.md). A ledger owns everything financial; a user sees it only by being a MEMBER.

Public: `get_default_ledger`, `ensure_default_ledger`, `get_ledger`, `member_ledger_ids`, `member_user_ids`, `is_member`, `list_user_ledgers`, `resolve_scope`, `scope_for_user`, `activate`, `my_ledgers`, `ledger_account_ids`, `account_ids`, `has_account` (+14 more)

## `market_index_service.py` (147 lines)

S&P 500, Dow and Nasdaq daily closes to compare a portfolio against (v0.11.1). Source: the Federal Reserve Bank of St. Louis' FRED, which republishes the three indexes as the series SP500, DJIA and NASDAQCOM and

Public: `parse_series`, `refresh`, `get_indices`

## `moneymap_service.py` (208 lines)

The Money Map (v0.12.0): where one period's money went, and each budget category against its budget. Built on the budget snapshot, so the numbers always agree with it. One response holds:

Public: `moneymap`

## `mortgage_rate_service.py` (114 lines)

Weekly average mortgage rates for the Home planner (v0.11.0). Source: Freddie Mac's Primary Mortgage Market Survey, published weekly (Thursdays) and mirrored by FRED as the series

Public: `parse_latest`, `refresh`, `get_rates`

## `password_reset_service.py` (107 lines)

Self-service "forgot password" — a short-lived, one-time token emailed to the account's own address. Same token-hashing primitive as invite_service.py

Public: `request_password_reset`, `create_reset_token`, `get_reset_token_status`, `reset_password`

## `plaid_category_service.py` (286 lines)

The "Auto-categorize" flow: let the user say, once per Plaid category, which of THEIR categories it belongs in.

Public: `list_groups`, `apply_mappings`

## `plaid_credential_service.py` (113 lines)

Admin-managed Plaid credential sets (v0.10.2). A ledger points at one; two ledgers on the same set share Plaid keys, separate sets are separate keys.

Public: `list_credentials`, `create`, `update`, `delete`, `assign_to_ledger`

## `plaid_health_service.py` (349 lines)

Keeps every bank link healthy, and says so honestly when it is not. What this does, in the order a bank experiences it:

Public: `utcnow`, `add_event`, `record_success`, `record_failure`, `probe`, `should_act`, `sync_item_tracked`, `run_due_items`, `describe`, `item_view`, `list_events`, `event_view`

## `plaid_investment_sync_service.py` (474 lines)

Pull brokerage / 401k / IRA holdings from a linked Plaid Item into the app's investment tables (HoldingModel + InvestmentLotModel), so they show up

Public: `is_investment_plaid_type`, `account_type_label`, `convert_investment_accounts`, `cash_account_plaid_id`, `is_carved_cash_account`, `sync_item_investments`

## `plaid_service.py` (604 lines)

Plaid Item lifecycle: link token creation, exchange, account selection, and disconnect. Transaction sync lives in services/plaid_sync_service.py —

Public: `get_expense_mode`, `set_expense_mode`, `get_connection_status`, `get_item_for_scope`, `create_link_token`, `exchange_public_token`, `list_items`, `list_available_accounts`, `commit_accounts`, `manual_sync`, `check_item`, `repair_link_token`, `complete_repair`, `rescan_categories` (+2 more)

## `plaid_sync_service.py` (458 lines)

Pull expense transactions from a linked Plaid Item into TransactionModel. Uses the modern cursor-based /transactions/sync (NOT the deprecated

Public: `sync_item`, `description_of`, `run_plaid_sync_all`

## `portfolio_performance_service.py` (153 lines)

A portfolio's return with the member's own deposits taken out, so it can honestly be set beside an index (v0.11.1). Why this exists: a portfolio's *value* goes up whenever money is added to it, so drawing "value since January" next to the S&P 500 would

Public: `adjusted_returns`, `performance`

## `recurring_service.py` (171 lines)

Detect recurring charges (subscriptions, bills, paychecks) from the user's own transaction history — no new data entry, purely a read over what's

Public: `detect_recurring`, `dismiss_recurring`, `undismiss_recurring`

## `repayment_service.py` (217 lines)

Shared expenses and the repayments that match them (v0.12.0). An expense can be flagged shared (others will pay part of it back). A credit (a Venmo/Zelle payment received) can then repay part of

Public: `repaid_for_expense`, `allocated_for_credit`, `repaid_map`, `allocated_map`, `open_credits`, `share_status`, `outstanding`, `expense_view`, `credit_view`, `get_expense_view`, `get_credit_view`, `create_or_update`, `delete`, `remove_for_transaction` (+1 more)

## `routing_service.py` (300 lines)

Routing (v0.11.0): how each income is split between goals, what that adds up to per month, and what to change when a goal is short. An *income stream* is the deposits that go through the same rules:

Public: `deposit_base`, `source_base`, `rule_active`, `rule_monthly`, `sources_monthly`, `build_streams`, `fix_options`, `build_routing`, `apply_fix`

## `settings_service.py` (58 lines)

Runtime app settings (key/value), incl. the market-price API credentials. The price API provider + key are entered in-app (prompted on first use) and

Public: `get_setting`, `set_setting`, `get_price_credentials`, `price_api_configured`, `set_price_credentials`

## `trip_bucket_service.py` (207 lines)

Tie a bucket (e.g. "Travel") to trip spend: every expense tagged to a trip is deducted from the linked bucket's balance, so the bucket shows what's

Public: `reconcile_ledger`, `reconcile_all`, `deducted_total`, `link_view`, `preview`, `set_link`, `snapshot_info`

## `trip_service.py` (477 lines)

Trip CRUD, auto-association of transactions by date+account scope (or, once a trip has a location set, by location too — see find_active_trip_for below),

Public: `user_can_access_trip`, `find_active_trip_for`, `create_trip`, `update_trip`, `delete_trip`, `list_trips`, `default_candidate_window`, `list_candidate_transactions`, `get_trip_detail`
