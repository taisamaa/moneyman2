# Backend: tables and migrations

Last regenerated: 2026-11-25. Tables and columns are read from the SQLAlchemy models; the chain from the Alembic files. Notes:
- Ledger-owned tables carry `ledger_id` (CASCADE) and keep `user_id` as the creator. Filter by `ledger_id`.
- `accounts.plaid_item_id` is SET NULL on purpose: disconnecting a bank keeps its history.
- `plaid_items.status` (`active`/`error`/`disconnected`) is the old coarse flag; `health` is the real state (v0.11.1).
- A bucket's `started_on` and goal columns, `income_sources`, `account_deposits`, `bucket_history`, `dashboard_layouts`, `home_scenarios` came with v0.11.0.
- Every migration must be additive and reversible where it can be; a test seeds the previous head and checks the upgrade and downgrade.

## `account_access`

- `id`: INTEGER, PK
- `account_id`: INTEGER, not null, -> accounts.id CASCADE
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `created_at`: DATETIME
- unique together: account_id, user_id

## `account_deposits`

- `id`: INTEGER, PK
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `account_id`: INTEGER, not null, -> accounts.id CASCADE
- `income_source_id`: INTEGER, -> income_sources.id SET NULL
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `amount`: FLOAT, not null
- `created_at`: DATETIME

## `accounts`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `name`: VARCHAR, not null
- `type`: VARCHAR, not null
- `balance`: FLOAT
- `is_investment`: BOOLEAN
- `lot_driven`: BOOLEAN
- `is_liability`: BOOLEAN
- `opening_balance`: FLOAT
- `is_plaid_linked`: BOOLEAN
- `plaid_item_id`: INTEGER, -> plaid_items.id SET NULL
- `plaid_account_id`: VARCHAR, unique
- `plaid_adopt_dedup`: BOOLEAN, not null
- unique together: ledger_id, name

## `app_settings`

- `user_id`: INTEGER, PK, -> users.id CASCADE
- `key`: VARCHAR, PK
- `value`: VARCHAR

## `balance_history`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `account_id`: INTEGER, not null, -> accounts.id CASCADE
- `balance`: FLOAT, not null
- `recorded_at`: DATETIME, not null
- `source`: VARCHAR, not null

## `bucket_allocations`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `bucket_id`: INTEGER, not null, -> buckets.id CASCADE
- `account_id`: INTEGER, not null, -> accounts.id CASCADE
- `percentage`: INTEGER
- `fixed_amount`: FLOAT
- `start_date`: DATE
- `end_date`: DATE
- `income_source_id`: INTEGER, -> income_sources.id SET NULL

## `bucket_history`

- `id`: INTEGER, PK
- `bucket_id`: INTEGER, not null, -> buckets.id CASCADE
- `kind`: VARCHAR, not null
- `amount`: FLOAT, not null
- `balance_after`: FLOAT, not null
- `note`: VARCHAR
- `created_at`: DATETIME

## `bucket_seeds`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `bucket_id`: INTEGER, not null, -> buckets.id CASCADE
- `account_id`: INTEGER, not null, -> accounts.id CASCADE
- `amount`: FLOAT, not null

## `buckets`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `name`: VARCHAR, not null
- `is_split_routing`: BOOLEAN
- `global_weight`: INTEGER
- `balance`: FLOAT
- `max_limit`: FLOAT
- `target_amount`: FLOAT
- `target_date`: DATE
- `icon`: VARCHAR
- `color`: VARCHAR
- `status`: VARCHAR, not null
- `completed_at`: DATE
- `started_on`: DATE
- unique together: ledger_id, name

## `budget_amounts`

- `id`: INTEGER, PK
- `budget_category_id`: INTEGER, not null, -> budget_categories.id CASCADE
- `effective_month`: DATE, not null
- `amount`: FLOAT
- unique together: budget_category_id, effective_month

## `budget_categories`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `name`: VARCHAR, not null
- `icon`: VARCHAR
- `color`: VARCHAR
- `monthly_limit`: FLOAT
- `expense_type`: VARCHAR
- `created_at`: DATETIME
- `updated_at`: DATETIME
- unique together: ledger_id, name

## `budget_category_members`

- `id`: INTEGER, PK
- `budget_category_id`: INTEGER, not null, -> budget_categories.id CASCADE
- `category_id`: INTEGER, not null, -> categories.id CASCADE
- `start_month`: DATE
- `end_month`: DATE

## `categories`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `name`: VARCHAR, not null
- `kind`: VARCHAR, not null
- `icon`: VARCHAR
- `color`: VARCHAR
- `is_system`: BOOLEAN
- `is_excluded_from_totals`: BOOLEAN, not null
- `created_at`: DATETIME
- unique together: ledger_id, name

## `category_rules`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `pattern`: VARCHAR, not null
- `category_id`: INTEGER, not null, -> categories.id CASCADE
- `priority`: INTEGER, not null
- `is_user_defined`: BOOLEAN
- `created_at`: DATETIME

## `dashboard_layouts`

- `id`: INTEGER, PK
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `layout`: TEXT, not null
- `updated_at`: DATETIME
- unique together: ledger_id, user_id

## `description_rules`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `match_text`: VARCHAR, not null
- `new_name`: VARCHAR, not null
- `category_id`: INTEGER, -> categories.id SET NULL
- `created_at`: DATETIME

## `expense_repayments`

- `id`: INTEGER, PK
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `expense_id`: INTEGER, not null, -> transactions.id CASCADE
- `credit_id`: INTEGER, not null, -> transactions.id CASCADE
- `amount`: FLOAT, not null
- `created_at`: DATETIME
- unique together: expense_id, credit_id

## `holdings`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `account_id`: INTEGER, not null, -> accounts.id CASCADE
- `ticker`: VARCHAR, not null
- `name`: VARCHAR
- `security_type`: VARCHAR
- `unpriceable`: BOOLEAN
- `manual_price`: FLOAT
- `manual_price_at`: DATETIME

## `home_scenarios`

- `id`: INTEGER, PK
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `name`: VARCHAR, not null
- `data`: TEXT, not null
- `created_at`: DATETIME

## `ignore_rules`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `pattern`: VARCHAR, not null
- `created_at`: DATETIME

## `income_sources`

- `id`: INTEGER, PK
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `name`: VARCHAR, not null
- `account_id`: INTEGER, not null, -> accounts.id CASCADE
- `income_category_id`: INTEGER, -> categories.id SET NULL
- `monthly_amount`: FLOAT
- `gross_pay`: FLOAT
- `tax_withheld`: FLOAT
- `pretax_savings`: FLOAT
- `created_at`: DATETIME
- unique together: ledger_id, name

## `instance_settings`

- `key`: VARCHAR, PK
- `value`: VARCHAR

## `investment_lots`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `holding_id`: INTEGER, not null, -> holdings.id CASCADE
- `shares`: FLOAT, not null
- `price_per_share`: FLOAT, not null
- `acquired_on`: DATE
- `source`: VARCHAR, not null

## `investment_transactions`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `account_id`: INTEGER, not null, -> accounts.id CASCADE
- `plaid_transaction_id`: VARCHAR, not null
- `date`: DATE, not null
- `name`: VARCHAR
- `type`: VARCHAR
- `subtype`: VARCHAR
- `ticker`: VARCHAR
- `quantity`: FLOAT
- `price`: FLOAT
- `amount`: FLOAT, not null
- `created_at`: DATETIME
- unique together: account_id, plaid_transaction_id

## `ledger_join_requests`

- `id`: INTEGER, PK
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `status`: VARCHAR, not null
- `created_at`: DATETIME
- `resolved_at`: DATETIME

## `ledger_members`

- `id`: INTEGER, PK
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `created_at`: DATETIME
- unique together: ledger_id, user_id

## `ledgers`

- `id`: INTEGER, PK
- `name`: VARCHAR, not null
- `is_default`: BOOLEAN, not null
- `budget_year_start_month`: INTEGER, not null
- `expense_mode`: VARCHAR, not null
- `trip_bucket_id`: INTEGER, -> buckets.id SET NULL
- `plaid_credential_id`: INTEGER, -> plaid_credentials.id SET NULL
- `created_at`: DATETIME

## `mfa_recovery_codes`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `code_hash`: VARCHAR, not null
- `used_at`: DATETIME
- `created_at`: DATETIME

## `password_reset_tokens`

- `id`: INTEGER, PK
- `token_hash`: VARCHAR, not null, unique
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `expires_at`: DATETIME, not null
- `used_at`: DATETIME
- `created_at`: DATETIME

## `plaid_category_map`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `kind`: VARCHAR, not null
- `plaid_key`: VARCHAR, not null
- `category_id`: INTEGER, not null, -> categories.id CASCADE
- `created_at`: DATETIME
- unique together: ledger_id, kind, plaid_key

## `plaid_credentials`

- `id`: INTEGER, PK
- `name`: VARCHAR, not null, unique
- `client_id_encrypted`: VARCHAR, not null
- `secret_encrypted`: VARCHAR, not null
- `env`: VARCHAR, not null
- `created_at`: DATETIME

## `plaid_excluded_transactions`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `account_id`: INTEGER, not null
- `plaid_transaction_id`: VARCHAR, not null
- `created_at`: DATETIME
- unique together: account_id, plaid_transaction_id

## `plaid_item_events`

- `id`: INTEGER, PK
- `item_id`: INTEGER, not null, -> plaid_items.id CASCADE
- `created_at`: DATETIME, not null
- `kind`: VARCHAR, not null
- `code`: VARCHAR
- `message`: VARCHAR

## `plaid_items`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `credential_id`: INTEGER, -> plaid_credentials.id SET NULL
- `item_id`: VARCHAR, not null, unique
- `access_token_encrypted`: VARCHAR
- `institution_id`: VARCHAR
- `institution_name`: VARCHAR
- `cursor`: VARCHAR
- `status`: VARCHAR, not null
- `last_sync_at`: DATETIME
- `last_error`: VARCHAR
- `purpose`: VARCHAR, not null
- `investments_status`: VARCHAR
- `investments_error`: VARCHAR
- `last_investments_sync_at`: DATETIME
- `health`: VARCHAR, not null
- `error_code`: VARCHAR
- `failure_count`: INTEGER, not null
- `first_failed_at`: DATETIME
- `last_success_at`: DATETIME
- `next_retry_at`: DATETIME
- `last_checked_at`: DATETIME
- `consent_expires_at`: DATETIME
- `created_at`: DATETIME
- `updated_at`: DATETIME

## `recurring_dismissals`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `merchant_normalized`: VARCHAR, not null
- `kind`: VARCHAR, not null
- `created_at`: DATETIME
- unique together: ledger_id, merchant_normalized, kind

## `refresh_tokens`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `token_hash`: VARCHAR, not null, unique
- `expires_at`: DATETIME, not null
- `revoked_at`: DATETIME
- `created_at`: DATETIME

## `security_prices`

- `id`: INTEGER, PK
- `ticker`: VARCHAR, not null
- `price`: FLOAT, not null
- `as_of`: DATE, not null
- `kind`: VARCHAR, not null
- `source`: VARCHAR
- `fetched_at`: DATETIME
- unique together: ticker, as_of, kind

## `transactions`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `account_id`: INTEGER, not null, -> accounts.id CASCADE
- `date`: DATE, not null
- `description`: VARCHAR, not null
- `original_description`: VARCHAR
- `amount`: FLOAT, not null
- `kind`: VARCHAR, not null
- `category_id`: INTEGER, -> categories.id SET NULL
- `merchant_normalized`: VARCHAR
- `source`: VARCHAR, not null
- `external_id`: VARCHAR
- `raw_mcc`: VARCHAR
- `plaid_category_primary`: VARCHAR
- `plaid_category_detailed`: VARCHAR
- `location_city`: VARCHAR
- `location_region`: VARCHAR
- `created_at`: DATETIME
- `trip_id`: INTEGER, -> trips.id SET NULL
- `is_shared`: BOOLEAN, not null
- `others_share`: FLOAT
- `share_written_off`: BOOLEAN, not null
- unique together: account_id, external_id

## `trip_accounts`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `trip_id`: INTEGER, not null, -> trips.id CASCADE
- `account_id`: INTEGER, not null, -> accounts.id CASCADE
- unique together: trip_id, account_id

## `trip_bucket_deductions`

- `id`: INTEGER, PK
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `transaction_id`: INTEGER, not null, unique
- `bucket_id`: INTEGER, not null
- `amount`: FLOAT, not null

## `trips`

- `id`: INTEGER, PK
- `user_id`: INTEGER, not null, -> users.id CASCADE
- `ledger_id`: INTEGER, not null, -> ledgers.id CASCADE
- `name`: VARCHAR, not null
- `location`: VARCHAR
- `start_date`: DATE, not null
- `end_date`: DATE, not null
- `created_at`: DATETIME

## `user_invites`

- `id`: INTEGER, PK
- `token_hash`: VARCHAR, not null, unique
- `created_by_user_id`: INTEGER, -> users.id SET NULL
- `is_admin`: BOOLEAN, not null
- `ledger_ids`: VARCHAR
- `expires_at`: DATETIME, not null
- `revoked_at`: DATETIME
- `used_at`: DATETIME
- `used_by_user_id`: INTEGER, -> users.id SET NULL
- `created_at`: DATETIME

## `users`

- `id`: INTEGER, PK
- `username`: VARCHAR, not null, unique
- `email`: VARCHAR, unique
- `hashed_password`: VARCHAR, not null
- `is_admin`: BOOLEAN, not null
- `is_active`: BOOLEAN, not null
- `must_change_password`: BOOLEAN, not null
- `password_changed_at`: DATETIME
- `password_reminder_sent_at`: DATETIME
- `mfa_secret_encrypted`: VARCHAR
- `mfa_enabled`: BOOLEAN, not null
- `plaid_client_id_encrypted`: VARCHAR
- `plaid_secret_encrypted`: VARCHAR
- `plaid_env`: VARCHAR, not null
- `last_ledger_id`: INTEGER, -> ledgers.id SET NULL
- `created_at`: DATETIME
- `updated_at`: DATETIME

## Migration chain (38 revisions, head `e1f2a3b4c5d6`)

1. `8f1948da9ff1`: baseline schema
2. `d7c0ede93695`: investment tracking: holdings, lots, prices, is_investment
3. `d23e7a63bfb7`: app_settings key-value store
4. `ecdd55c338e2`: add accounts.lot_driven
5. `cbc785e9a24b`: expense tracking: categories, transactions, category_rules
6. `a0d10316164a`: accounts: is_liability + opening_balance
7. `9ed6dc534fc5`: ignore rules for mis-parsed statement lines
8. `b1e2f3a4c5d6`: transactions.category_id FK ondelete SET NULL
9. `df8a520bf9b7`: plaid items + account links + excluded transactions
10. `a1b2c3d4e5f6`: users, refresh_tokens, mfa_recovery_codes
11. `b2c3d4e5f6a7`: bootstrap the first admin user (data migration)
12. `c3d4e5f6a7b8`: add nullable user_id columns (+ bucket account_id) to owned tables
13. `d4e5f6a7b8c9`: backfill user_id (+ bucket account_id) onto the bootstrap admin (data migration)
14. `e5f6a7b8c9d0`: restructure app_settings to a per-user (user_id, key) primary key
15. `f6a7b8c9d0e1`: tighten user_id to NOT NULL, fix bucket account_id/account_name, rebuild
16. `a9b8c7d6e5f4`: add categories.is_excluded_from_totals + backfill "Ignored" category
17. `b1c2d3e4f5a6`: add user_invites table
18. `c2d3e4f5a6b7`: add trips, trip_accounts, transactions.trip_id
19. `d8e9f0a1b2c3`: add transactions.location_city / location_region
20. `c4d5e6f7a8b9`: backfill expense_mode from the old plaid_display_enabled setting
21. `e5f6a7b8c9d1`: shared account access — account_access junction table, auto-migrate
22. `f7a8b9c0d1e2`: plaid investments sync state on plaid_items
23. `a9b0c1d2e3f4`: plaid item purpose (expenses|investments), holding security_type,
24. `b0c1d2e3f4a5`: store Plaid's category on transactions; per-user Plaid-category -> own-category map
25. `c1d2e3f4a5b6`: recurring_dismissals table (Recurring feature's "not recurring" marker)
26. `d2e3f4a5b6c7`: category_budgets table
27. `e0f1a2b3c4d5`: budget_categories + budget_category_members — replaces category_budgets
28. `f1a2b3c4d5e6`: backfill starter categories/rules onto any user missing them (data migration)
29. `a2b3c4d5e6f7`: email support: instance_settings, password_reset_tokens, user password-timestamp columns
30. `a3b4c5d6e7f8`: ledgers + effective-dated budgets (v0.10.1 budget snapshot)
31. `b4c5d6e7f8a9`: ledger -> bucket link for trip spend (v0.10.1)
32. `c5d6e7f8a9b0`: ledgers own everything (v0.10.2): ledger_id on every root table, multi-ledger
33. `d6e7f8a9b0c1`: v0.10.3: stop hiding real money — reclassify already-synced transfers, Zelle/Venmo and HYSA moves
34. `e7f8a9b0c1d2`: v0.10.3: rename rules (description_rules) and transactions.original_description
35. `f8a9b0c1d2e3`: v0.10.3: nothing is hidden any more unless it is a card payment — surface what the old rules buried
36. `c7d8e9f0a1b2`: v0.11.0: goals (target/date/status on buckets), income sources, bucket history, dashboard layouts, saved home scenarios
37. `d9e0f1a2b3c4`: v0.11.1: connection health for Plaid items (state, retry schedule, consent expiry) and a per-bank event timeline
38. `e1f2a3b4c5d6`: v0.12.0: Money Map. Paycheck details on income sources, shared expenses and the repayments that match them
