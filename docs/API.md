# API reference

A running backend serves interactive docs at `/docs` (Swagger) and `/redoc`. This page covers how the API behaves; the exact request and response fields are there.

Bodies are JSON unless noted. Dates are ISO 8601. Everything is under `/api`, and all routes except `/api/version`, login, refresh, forgot/reset password and the invite pages need a bearer token.

## Ledgers and every data request

A **ledger** owns everything financial, and a user sees it only as a member (see [LEDGERS.md](LEDGERS.md)). Data endpoints run inside one ledger, named by the `X-Ledger-Id` header. The server checks membership; it never trusts the header.

| Situation | Result |
|---|---|
| Header names a ledger the caller is in | The request runs in it |
| No header | The last ledger chosen with `POST /api/ledgers/{id}/activate`, else the default ledger if the caller is a member, else their first |
| Header names a ledger the caller is not in, or one that doesn't exist | `403 {"detail": {"code": "not_a_member"}}` |
| Caller is in no ledger | `403 {"detail": {"code": "no_ledger"}}` from any data endpoint. Login, `/api/auth/*`, `/api/ledgers*` and per-user settings still work |

A row in another ledger looks the same as a missing one: lookups by id return `404`.

## Sign-in and sessions

| Situation | Result |
|---|---|
| Account is on a temporary password (`must_change_password`) | `403 {"detail": {"code": "password_change_required"}}` everywhere except `GET /api/auth/me` and `POST /api/auth/password` |
| 10 wrong passwords, or 10 wrong authenticator codes, for one account | `429` with `Retry-After`, for 15 minutes. A per-address limit applies as well |
| An authenticator code used twice | The second use is `401` |
| A refresh token used again after it was rotated | `401`, and every refresh token of that account is revoked. A repeat within 15 seconds is only refused |
| Import upload larger than `MAX_UPLOAD_MB` (default 10) | `413` |

### Auth (`/api/auth`)

| Method | Path | Notes |
|---|---|---|
| POST | `/login` | `{username, password}`. Returns tokens, or `{challenge_token}` when the account has two-factor on |
| POST | `/login/mfa` | `{challenge_token, totp_code}`. Returns tokens |
| POST | `/refresh` | `{refresh_token}`. Rotates the refresh token |
| POST | `/logout` | `{refresh_token}` |
| GET | `/me` | The signed-in user, including `is_admin`, `mfa_enabled`, `must_change_password` and `plaid_configured` (for the active ledger) |
| POST | `/password` | `{current_password, new_password, keep_refresh_token?}`. Signs out every other session; `keep_refresh_token` (the caller's own) stays valid. `422` with a readable reason for a weak password (too common, same as the username, one repeated character). `401` for a wrong current password, `429` if repeated |
| POST | `/mfa/enroll` | Returns `{provisioning_uri, recovery_codes}`. `409` if two-factor is already on |
| POST | `/mfa/confirm` | `{totp_code}`. Turns two-factor on |
| POST | `/mfa/disable` | `{password}` |
| POST | `/forgot-password` | `{email}`. Always answers `{"ok": true}`. The email is sent only if SMTP and `PUBLIC_BASE_URL` are set |
| GET | `/reset-password/{token}` | `{valid}` |
| POST | `/reset-password` | `{token, new_password}` |
| GET | `/invites/{token}` | `{valid, reason?, expires_at?}` |
| POST | `/invites/{token}/accept` | `{username, password}`. Returns tokens |

Invite, forgot-password and reset-password calls have their own rate limits, separate from sign-in.

## Meta

| Method | Path | Notes |
|---|---|---|
| GET | `/api/version` | `api_version` (the contract, currently `4.0.0`), `app_version` (the product release), `min_frontend`, `env`, `timezone` and `server_date`. No sign-in needed |

## Accounts (`/api/accounts`)

| Method | Path | Notes |
|---|---|---|
| GET | `/` | Every account in the ledger |
| POST | `/` | Create one. Names are unique per ledger |
| PUT | `/{id}` | Rename, or change the balance or opening balance |
| DELETE | `/{id}` | Delete |
| POST | `/{id}/deposit` | `{amount, income_source_id?}`. Records a deposit and routes it into goals. With a source, that source's rules and the rules that name no source apply; without one, only the no-source rules |
| GET | `/{id}/history` | Balance history |
| POST / PUT / DELETE | `/{id}/history`, `/{id}/history/{entry_id}` | Add, edit or remove a history point |
| GET | `/{id}/analysis` | Percent change over month, year to date, year and total. `?year=` |
| GET | `/{id}/activity` | Deposits and withdrawals of a HYSA carved out of a brokerage's cash sweep |
| POST | `/{id}/sync/pause` | Switch a bank-linked account to **By hand**: the link and history stay, syncing skips it, and you can edit it like a hand-kept account. `400` if it isn't linked to a bank |
| GET | `/{id}/sync/resume-preview` | What switching back would do, without writing anything. Asks the bank for lines since a week before the pause; `502` if the bank can't be reached |
| POST | `/{id}/sync/resume` | Switch back to **Synced**. `{decisions: {typed_transaction_id: "merge" \| "keep"}}`, merge by default. Merging turns your typed line into the bank's, keeping your name, category and notes |
| GET | `/net-worth-breakdown` | Net worth split into `cash`, `investments` and `debt` |
| GET | `/net-worth-history` | Net worth over time |

Account responses include `sync_enabled`, `sync_paused_at`, `is_actively_synced` (linked and syncing), `is_plaid_synced` (linked, even if paused), `institution_name`, `last_synced_at` and `ledger_visible`. `ledger_visible` says whether the account counts toward net worth: hand-kept accounts and synced cash and investment accounts do; synced credit cards and loans don't.

## Buckets (goals) (`/api/buckets`)

| Method | Path | Notes |
|---|---|---|
| GET / POST | `/` | List, or create a bucket with its account allocations |
| PUT / DELETE | `/{id}` | Update or delete |
| POST | `/{id}/payments` | `{amount, source_account_name?}`. Record a debit from the bucket and its source account |
| GET | `/{id}/history?limit=` | Every change to the balance, newest first (`opening`, `seed`, `deposit`, `payment`, `manual`, `trip`, `accounts`) |

A bucket can have `target_amount`, `target_date`, `icon`, `color` and a `status` (`active`, `completed` or `archived`). On `PUT`, a field changes only when sent, and `null` clears it. Only `active` buckets receive routed deposits. Each response has a `pace` block worked out by the server: `pace` (`complete`, `ahead`, `on_track`, `behind`, `past_due`, `no_date` or `no_target`), `progress_pct`, `remaining`, `expected_amount`, `needed_per_month`, `months_left`, `avg_monthly`, `projected_date`. An allocation can name an `income_source_id`; `null` means every deposit into the account.

A **retirement goal** is created with `kind: "retirement"` and `linked_accounts: [{account_name, counted_amount?}]`, with no allocations. Its balance is the live total of those accounts (each in full, or only `counted_amount`). Nothing is routed into it, so payments, hand-edited balances and routing rules get `400`. Cards and loans can't be linked.

## Income sources and routing

**Income sources** (`/api/income-sources`): `GET` lists them, `POST` creates `{name, account_id, income_category_id?, monthly_amount?}` (a hand-kept cash account; names are unique per ledger), `PUT /{id}` edits them and `DELETE /{id}` removes one, refused while a goal rule uses it. `PUT` also takes the paycheck details `gross_pay`, `tax_withheld` and `pretax_savings` (per paycheck; `null` clears; net must stay above zero; only one source per income category can carry them).

**Routing** (`/api/routing`): `GET` shows how each income is split between goals: `streams`, `issues` (a goal short of its pace with up to three fix options, a goal with no rule, an over-committed income) and a `summary`. `POST /fix` applies one fix, `{bucket_id, option_index?}`, and returns `undo`, the goal's previous rules, ready to `PUT` back.

An income's dollar figure is its typical monthly amount if set, otherwise its deposits over the last 90 days, per month. With neither, percentage rules have no dollar amount. The 100% cap applies per income.

## Dashboard and Home planner

`GET /api/dashboard/overview` returns the numbers behind the Overview widgets. `GET`, `PUT` and `DELETE /api/dashboard/layout` read, save (`{widgets: [{id, size, hidden}]}`) and reset the caller's own layout. Layouts are per member per ledger and private.

`/api/home` backs the Home planner: `GET /rates` (weekly average 30, 20 and 15-year mortgage rates from the Freddie Mac survey via FRED; `null` when they can't be loaded; the 20-year figure is an estimate), `GET /prefill` (figures from the ledger), and `GET`/`POST /scenarios` and `DELETE /scenarios/{id}` for saved scenarios (up to 10 per member, private). The planner's maths runs in the app, so the server only stores inputs.

## Expenses (`/api/expenses`)

| Method | Path | Notes |
|---|---|---|
| POST | `/import` | Import expense transactions from a file (form upload). `apply=false` previews without writing; the default is `true` |
| GET / POST | `/transactions` | List with filters (`account_id`, `category_id`, `kind`, `start`, `end`, `search`, `limit`, `offset`), or create one |
| PATCH | `/transactions/{id}` | Edit: category, `kind`, description, trip, carefree fund, shared-expense fields |
| DELETE | `/transactions` | Bulk delete, `{ids}` |
| GET | `/summary` | Totals and per-category breakdowns |
| GET / POST | `/categories` | List (`?kind=`) or create |
| POST | `/ignore-description` | Skip a description pattern on import |
| GET / POST | `/category-rules` | Merchant-pattern rules, in priority order. A new rule gets top priority |
| PUT / DELETE | `/category-rules/{id}` | Edit or remove a rule. Removing never touches transactions it already categorized |
| GET / POST | `/description-rules` | Rename rules |
| PUT / DELETE | `/description-rules/{id}` | Edit or delete. Deleting never un-renames past transactions |
| GET | `/description-rules/preview?match_text=` | `{count, samples}`: how many transactions a rule would rename |
| GET | `/transactions/{id}/rules` | The rename rules that match a transaction's original wording |
| GET | `/tidy-names/preview` | How many untouched lines would get a readable name. Writes nothing |
| POST | `/tidy-names` | Rename those lines, keeping the bank's wording in `original_description` |
| GET | `/export`, `/export/count` | Transactions as CSV (same filters as the list, no limit), and how many rows that is |
| GET | `/recurring` | Recurring charges found in the history. `?kind=` |
| POST / DELETE | `/recurring/dismiss` | Mark a merchant as not recurring, or undo it |

- `date` on a transaction is the day of the purchase: for a bank-synced line, Plaid's `authorized_date` when the bank sends one, else the posted date. `posted_date` is the day it settled, and is `null` when it matches `date`.
- Transaction `kind` is `expense`, `income`, `credit` (money back, such as a refund or a Zelle or Venmo payment in), `hysa_from` / `hysa_to` (moves to and from a HYSA), `uncategorized` (couldn't be placed; shown in its own tab and left out of every total) or `billpay` (a card payment; hidden). Patching `kind` drops a category that no longer fits.
- `POST /description-rules` takes `{match_text, new_name, category_id?, apply_to_existing?, replace_conflicts?}` and returns the rule with `updated_count`. It answers `409 {"detail": {"code": "rule_conflict", "conflicts": [...]}}` when an overlapping rule would name things differently.
- A category rule's `pattern` must be a valid regex, and a rule can only point at a category of the same `kind`.
- Recurring detection reads the history: same merchant, a steady amount, a regular interval, at least two occurrences. A charge more than 2.5 intervals overdue counts as lapsed and is left out. Nothing is stored except dismissals.

### Plaid category mapping

`GET /api/expenses/plaid-categories` lists the Plaid categories found in your synced transactions, with counts and a suggested category for each. `POST` with `{choices: [{kind, plaid_key, category_id | new_category_name}]}` saves the mapping and files matching **uncategorized** transactions at once. It is all-or-nothing and never overwrites an existing category. Later syncs categorize in this order: your merchant rules, this mapping, built-in name-based defaults, then MCC.

## Statement import

`POST /api/import/statement` takes a CSV, OFX or PDF bank or brokerage statement (form upload with `account_id` and `file`). `apply=false` previews; the default is `true`.

## Budgets

A **budget category** (say "Food") has a monthly limit and rolls up one or more expense categories (Groceries, Eating Out). An expense category belongs to at most one budget category. Ones not yet assigned appear under `unassigned_categories` and still count in `total_spent`.

| Method | Path | Notes |
|---|---|---|
| GET | `/api/expenses/budgets` | Every budget category with spend, limit and status, plus `unassigned_categories`. `?account_id=` |
| POST | `/api/expenses/budgets` | `{name, icon?, color?, monthly_limit?, category_ids?}` |
| PUT | `/api/expenses/budgets/{id}` | Rename, change the limit, replace `category_ids`, set `expense_type` (`fixed` or `variable`) |
| DELETE | `/api/expenses/budgets/{id}` | Delete. Its categories become unassigned; spend is untouched |
| GET | `/api/expenses/budgets/snapshot?month=YYYY-MM&view=month\|year` | Budget against actual. `view=year` covers the ledger's budget year up to and including `month`, and lists `missing_months` |
| PUT | `/api/expenses/budgets/{id}/amounts` | `{entries: [{month, amount, scope}]}`: set amounts for one or more months |
| GET / PUT | `/api/expenses/ledger` | The active ledger's settings: members (read-only) and `budget_year_start_month` (1 to 12) |
| GET | `/api/expenses/ledger/trip-bucket` | The bucket trip spending is deducted from, and the buckets you could link |
| GET | `/api/expenses/ledger/trip-bucket/preview?bucket_id=` | What linking (or unlinking, if omitted) would do to the balance. Changes nothing |
| PUT | `/api/expenses/ledger/trip-bucket` | `{bucket_id}`: link, which deducts all existing trip spend now and later trip spend as it's recorded; `null` unlinks and refunds it |

Budgets belong to the active ledger and are effective-dated: an amount applies from its month until the next entry, and `0` or `null` means "not set". Edits take a `scope` of `this_month` or `onwards`; category membership changes are dated the same way. `status` is `ok`, `warning` (85% of the limit or more) or `over`, and is `null` until a limit is set. There is no rollover. `total_spent` counts every expense in scope that month, not only the budgeted ones.

## MoneyMap (`/api/moneymap`)

`GET /api/moneymap?period=month|ytd|year&month=YYYY-MM&year=YYYY` shows where one period's money went and how each budget category did. `month` is the default period. `ytd` runs from the start of the budget year to today. `year` is the whole budget year, named by the calendar year it starts in.

The response has `layers` (the donut), `money_in` (`total`, `income`, `credits`, `funded_from_savings`), `spent`, `over_by`, `strip` (`net_saved`, `next_month_start`, `hysa_from`, `hysa_to`), `years`, `months` and `bars`. Each spending slice equals the amount its bar shows. The slices add up to money in or, when more went out than came in, to `spent`; `over_by` is the excess and there is no "Left over" slice.

## Shared expenses (`/api/repayments`)

Flag an expense as shared with `PATCH /api/expenses/transactions/{id}` (`is_shared`, `others_share`, `clear_others_share`, `share_written_off`). A credit, meaning money you received, is then matched to the expenses it repays. Nothing is matched automatically.

| Method | Path | Notes |
|---|---|---|
| GET | `/expense/{id}` | What was repaid, what is still owed, the net spend and a `status` (`open`, `partly`, `settled` or `written_off`) |
| GET | `/credit/{id}` | The expenses the credit is matched to, and how much of it is unmatched |
| GET | `/credit/{id}/suggestions` | Open shared expenses it could repay: `exact` matches and `combos` that add up. Proposals only |
| GET | `/credits/open` | Credits with money left to match |
| POST | `/` | `{expense_id, credit_id, amount?}`. Without `amount`, it matches as much as fits. Refused beyond what the credit holds or the expense cost |
| DELETE | `/{id}` | Unmatch |

A repayment moves its amount out of the credit's own month and off the expense's own month and category.

## Spread expenses (`/api/spreads`)

An expense can be shown as equal monthly shares over the months it covers. The transaction and balance are untouched; lists, budgets, MoneyMap and the summary show the share. Shares are whole cents and the last month takes the odd cents. A refund matched to the charge removes the spread from every month, past ones included (a partial refund shrinks it).

| Method | Path | Notes |
|---|---|---|
| GET | `/overview` | Recurring and spread: totals, the recurring and spread lists, finished spreads, `found` (yearly, half-yearly and quarterly charges offered for spreading) and `next_up` |
| GET | `/refund-suggestions/{credit_id}` | Spread charges a credit could refund. Proposals only |
| GET | `/{transaction_id}` | One spread, with its `status` (`upcoming`, `active`, `finished` or `refunded`) |
| PUT | `/{transaction_id}` | `{start_month: "YYYY-MM", months}`: spread an expense or change its spread. Both fields are required |
| DELETE | `/{transaction_id}` | Stop spreading |
| POST | `/{transaction_id}/refund` | `{credit_id, amount?}`: match a credit as a refund of this charge |

## Investments (`/api/investments`)

| Method | Path | Notes |
|---|---|---|
| GET | `/` | Every investment account, hand-kept and synced together |
| GET | `/{id}`, `/{id}/history`, `/{id}/by-year` | One account's holdings and gains, value history, and yearly performance |
| GET | `/history`, `/by-year` | The same for the whole portfolio |
| GET | `/performance?start&end` | Portfolio return with your deposits taken out (chained Modified Dietz). Accounts whose deposits are unknown are `excluded`; if none are known, `adjusted` is `false` and the series is the plain change in value |
| GET | `/insights` | Allocation, dividends and net contributions for synced accounts. Empty, not an error, when nothing is synced |
| POST | `/refresh-prices` | Refresh cached prices |
| GET | `/validate-ticker?symbol=` | Check a ticker with the price provider |
| POST | `/{id}/tracking`, `/{id}/lot-driven` | Turn tracking, or lot-driven cost basis, on or off |
| POST | `/{id}/lots` | Add a purchase lot |
| PUT / DELETE | `/lots/{id}` | Edit or delete a lot |
| POST | `/holdings/{id}/manual-price`, `/holdings/{id}/ticker` | Override a holding's price, or change its ticker |
| POST | `/{id}/contributions` | Record a contribution |
| POST | `/{id}/import` | Import positions or lots from a file |

An account that is actively synced from a brokerage is read-only: lots, contributions, the tracking toggles, position import, manual prices, ticker changes and renames all return `400`. Switch it to **By hand** first.

## Invest tab (`/api/invest`)

| Method | Path | Notes |
|---|---|---|
| GET | `/savings` | HYSA & cash and Investments, each with its items, plus `total`, `to_decide`, `hidden`, `rule`, `moved` (from checking this year) and `earned` (dividends and interest this year) |
| PUT | `/tags` | `{account_id, ticker?, group, kind?}`. Tag an account, or one position in it, as `cash`, `invest`, `retirement` or `hidden` (`null` clears). A position's tag beats its account's, and retirement is for whole accounts only |
| PUT | `/rules` | `{new_holdings: "ask" \| "cash"}`: where new money-market holdings go |
| GET | `/retirement?period=` | Per retirement account: started, put in, converted, growth, and what is still needed. `period` is a year such as `y2026`, or `l` for since linking |
| PUT | `/retirement/anchors` | `{account_id, year, start_balance?, contributions?}`: balances you type where Plaid has no data. An explicit `null` clears one |
| GET | `/flow` | What moved from checking into brokerages, what was bought, what is still cash, pairs waiting for a yes, and deposits with no matching payment |
| POST | `/flow/links` | `{out_txn_id, inv_txn_id}`: confirm a bank payment as money into a brokerage |
| GET | `/transfers/suggestions` | Bank-to-bank pairs that match by amount and date, never by wording |
| POST | `/transfers/links` | `{out_txn_id, in_txn_id}`: confirm a transfer between two of your own accounts |
| POST | `/transfers/reject` | Reject a suggested pair so it isn't offered again |
| DELETE | `/transfers/links/{id}` | Unlink. The bank line counts as spending again |

## Trips (`/api/trips`)

| Method | Path | Notes |
|---|---|---|
| GET / POST | `/` | List trips, or create one: `{name, location?, start_date, end_date, account_ids}`. It needs at least one account, and the end can't be before the start |
| GET / PUT / DELETE | `/{id}` | Read, change or delete a trip |
| GET | `/{id}/candidate-transactions` | Transactions the "add transaction" picker can offer: on one of the trip's accounts and not on a trip yet. Defaults to the trip's dates plus or minus three days. `start`, `end`, `search` and `account_ids` narrow or widen it |

## Settings (`/api/settings`)

| Method | Path | Notes |
|---|---|---|
| GET / PUT | `/prices` | The price-provider API key (per user, not per ledger) |
| GET | `/prices/test` | Test the saved key |
| GET | `/plaid-credentials` | Whether the active ledger can link a bank right now: `configured`, `env`, `instance_fallback_available` and `instance_locked`. Read-only; never returns a secret. `instance_locked` is true while the server holds a passphrase-locked `PLAID_SECRET_ENC` that no admin has unlocked since the last restart |

## Ledgers (`/api/ledgers`)

None of these need `X-Ledger-Id`.

| Method | Path | Notes |
|---|---|---|
| GET | `/` | `{ledgers: [{id, name, is_default}], active_ledger_id, pending_requests}`. An empty `ledgers` list means the user is in no ledger |
| POST | `/{id}/activate` | Remember it as the ledger to open next time. `403` if not a member |
| GET | `/requestable` | Names (`{id, name}`) a user in no ledger can ask to join. Empty for everyone else |
| POST | `/{id}/join-requests` | Ask to join. Only for a user in no ledger; asking twice is harmless; `404` for an unknown ledger |

## Administration

Admin only (`403` for anyone else). The admin manages ledgers, membership, Plaid keys and the server, not the contents of a ledger, and isn't automatically a member of the ledgers they create.

### Ledgers, members and Plaid keys (`/api/admin`)

| Method | Path | Notes |
|---|---|---|
| GET / POST | `/ledgers` | List every ledger (members, which Plaid keys it uses, pending requests), or create an empty one with `{name}`. Names are unique, ignoring case |
| PATCH / DELETE | `/ledgers/{id}` | Rename with `{name}`, or delete with `{confirm_name}` (the ledger's own name). Deleting removes the ledger and everything in it, and asks Plaid to drop its bank links. The default ledger can't be deleted |
| POST | `/ledgers/{id}/members` | `{user_id}`: add an active user. This also settles any pending request |
| DELETE | `/ledgers/{id}/members/{user_id}` | Remove a member, effective on their next request |
| PUT | `/ledgers/{id}/plaid-credential` | `{credential_id}`: the keys new bank links use. `null` means the environment keys (default ledger) or no Plaid (any other) |
| GET | `/join-requests` | Pending requests |
| POST | `/join-requests/{id}/approve`, `/deny` | Resolve one |
| GET / POST | `/plaid-credentials` | List credential sets (`{id, name, env, ledgers, linked_banks}`, never the secret), or create one with `{name, client_id, secret, env}`. They are encrypted at rest |
| PATCH / DELETE | `/plaid-credentials/{id}` | Edit any of `name`, `client_id`, `secret`, `env`, or delete. `409` while a ledger or a linked bank still uses it |
| GET | `/plaid-instance` | The Plaid keys from the compose file: `{state: none \| locked \| ready, env, passphrase_locked}` |
| POST | `/plaid-instance/unlock` | `{passphrase}`: open `PLAID_SECRET_ENC` in memory until the next restart. `400` for a wrong passphrase, `404` if nothing is locked, `429` for a minute after five wrong ones in a row |

### Users and invites (`/api/auth/admin`)

| Method | Path | Notes |
|---|---|---|
| GET | `/users` | Every user |
| POST | `/users` | `{username, email?, password?, ledger_ids?}`: create a regular user. Without a password, a temporary one is returned in `temp_password`. `ledger_ids` default to the default ledger. The user must change the password at first sign-in |
| PATCH | `/users/{id}` | `{is_active?, reset_password?}`. A reset returns a new `temp_password`. You can't deactivate yourself |
| POST | `/transfer` | `{user_id}`: hand the admin role to another active user. There is only ever one admin; the caller becomes a regular user |
| GET / POST | `/invites` | List invites, or create a one-time invite with `{email?, ledger_ids?}`. It expires after 72 hours and is emailed if you give an address and email is set up. The response has the `token` and `deep_link` |
| DELETE | `/invites/{id}` | Revoke |

### Server (`/api/admin`)

| Method | Path | Notes |
|---|---|---|
| GET | `/health` | `db_ok`, free and total disk space, uptime, and how many production Plaid banks are linked against the free limit |
| GET | `/logs?lines=&level=` | Recent log lines (default 200) |
| GET / POST | `/backups` | List backups, or take one now (`201`). `409` when the database isn't SQLite |
| POST | `/backups/{filename}/restore` | Restore a backup, then restart the server. A safety copy of the current database is taken first. `404` for an unknown file |
| POST | `/restart` | Restart the server (`202`) |
| GET / PUT | `/email-settings` | The SMTP settings (`smtp_host`, `smtp_port`, `smtp_username`, `smtp_password`, `smtp_from_address`, `smtp_encryption`). The password is stored encrypted and never returned |
| POST | `/email-settings/test` | `{to}`: send a test email. `400` if email isn't set up, `502` if sending fails |

## Market indices (`/api/market`)

`GET /api/market/indices?start&end` returns daily closes of the S&P 500, Dow and Nasdaq Composite from FRED (`SP500`, `DJIA`, `NASDAQCOM`), cached on the server. `series` is `null` when no data can be loaded; nothing is ever invented.

## Plaid (`/api/plaid`)

| Method | Path | Notes |
|---|---|---|
| POST | `/create_link_token` | A Plaid Link token for a new bank. `?purpose=expenses` (default) uses the Transactions product with up to 730 days of history; `?purpose=investments` uses Investments. With `?item_id=` it returns an update-mode token that grants an already-linked bank investments access |
| POST | `/exchange_public_token` | `{public_token, institution_id?, institution_name?, purpose?}` |
| GET | `/connection-status` | Whether Plaid Link would work right now (it tries to create a link token) |
| GET | `/items` | The ledger's banks, with their health (below) |
| DELETE | `/items/{id}` | Disconnect a bank |
| GET / POST | `/items/{id}/accounts` | The bank's accounts you can add, then add some with `{plaid_account_ids, adopt?}`. `adopt` maps a new Plaid account to an existing local account it takes over after a re-link; the account keeps its history and the first sync skips transactions already stored |
| POST | `/items/{id}/sync` | Sync now |
| POST | `/items/{id}/rescan-categories` | Re-sync to fill in Plaid categories on older transactions |
| POST | `/items/{id}/check` | "Try again now": probe and sync, ignoring the retry delay. Bank trouble comes back as state, not an error |
| POST | `/items/{id}/recheck` | "Ask the bank to re-check": asks Plaid to fetch from the bank, syncs at once, and syncs again about 60 and 180 seconds later. One ask per bank per 2 minutes (`429` with `Retry-After`). `400` for an investments bank, or one that needs you to sign in again |
| POST | `/items/{id}/repair-link-token` | An update-mode Link token that recovers the same connection. `400` for a removed or revoked link |
| POST | `/items/{id}/repaired` | After Link's update mode succeeds: verify, sync, and return the new state |
| GET | `/items/{id}/events` | What happened to the bank, newest first, latest 50 |
| GET / PUT | `/expense-mode` | Legacy. `GET` reports `"plaid"` when a bank-linked expense account is syncing, else `"manual"`. `PUT` always returns `400`, because syncing is chosen per account |

**Bank health.** Each item has `health` (`healthy`, `delayed`, `needs_login`, `expiring`, `revoked`, `config` or `disconnected`), with `health_title`, `health_what` and `health_steps` in plain words, the `action` the app should offer (`none`, `retry`, `repair`, `relink` or `admin`), and `auto_retry`, `attention`, `stale`, `error_code`, `failure_count`, `next_retry_at`, `last_success_at` and `consent_expires_at`.

**Purpose.** An item's `purpose` (`expenses` or `investments`) is set when its token is exchanged. Expenses items pull transactions. Investments items pull balances, holdings and investment transactions, and only offer brokerage-type accounts. Their status is tracked apart from the bank's (`investments_status`: `ok`, `needs_consent`, `unsupported`, `error` or `null` for never tried), so a holdings problem never marks the bank itself as failing.

**Investment accounts.** A Plaid account of type investment or brokerage (401k, IRA, Roth, brokerage) becomes a normal investment account and counts toward net worth. Its balance and holdings belong to Plaid and are a snapshot per sync, priced by Plaid.

## App update (`/api/app-update`)

The app updates itself from the server it talks to. The release step puts the production APK in the backend image (`scripts/stage_app_update.py`); a server with none staged answers `available: false`. Both routes need a signed-in user.

| Method | Path | Notes |
|---|---|---|
| GET | `/` | `{available, version, notes, sha256, size}` |
| GET | `/apk` | The APK (`application/vnd.android.package-archive`). `404` when none is staged |

## Carefree funds (`/api/carefree`)

A ledger can have several funds. Each gets a set amount on the 1st of every month from the month it starts, and every expense tagged to it comes out. The balance is worked out on every read, never stored. Names are unique per ledger, ignoring case. `CAREFREE_MAX_FUNDS_PER_USER` (default `0`, no limit) caps how many funds one member can create in a ledger; going over is `409`.

| Method | Path | Notes |
|---|---|---|
| GET / POST | `/funds` | Every fund, oldest first, with its balance and monthly schedule; or create one with `{name?, monthly_amount, start: "this_month" \| "next_month"}`. `409` for a name in use or the limit |
| GET / PUT / DELETE | `/funds/{id}` | Read, change or delete. `PUT {name?, monthly_amount?}`: a new amount applies from the 1st of next month (or the start month, if it hasn't started); months already added keep theirs, and a second change before then replaces the first. Deleting clears the tag from its transactions, which stay. `404` for another ledger's fund |
| GET | `/funds/{id}/transactions?limit=` | The tagged expenses, newest first |
| GET | `/streams?month=YYYY-MM` | The income streams money can be set aside from, with `deposits`, `set_aside` and `available` for that month (this month by default; earlier months are allowed). A stream is an income source, or an income category that isn't an income source's category (this covers bank-synced accounts) |
| GET / POST | `/funds/{id}/additions` | The money set aside for a fund, newest first, or set some aside: `{income_source_id \| income_category_id, amount \| percent, note?, month?}`. `month` is the month whose income it's taken from. `400` for more than the stream has left, a month with no deposits, a future month or one before 2000 |
| PUT / DELETE | `/funds/{id}/additions/{addition_id}` | Change the amount, percentage or note, or remove it |

Fund details also have `extra_added`, `additions_count` and `budget_from` (the month the fund starts counting in the monthly budget). `balance` is monthly top-ups plus `extra_added` minus tagged spending. The budget snapshot, `GET /api/expenses/budgets` and MoneyMap each carry a `carefree` block, and spending tagged to a fund is left out of its category in those views from `budget_from` on.

`GET`, `PUT` and `DELETE /api/carefree`, and `GET /api/carefree/transactions`, act on the ledger's oldest fund. `POST /api/carefree` creates one, but answers `409` if the ledger already has one.

To tag spending, send `carefree_fund_id` (or `carefree: true` for the oldest fund) to `POST /api/expenses/transactions`, or to `PATCH /api/expenses/transactions/{id}`, where `carefree: false` clears the tag. Only an expense can be tagged (`400` otherwise, and `400` if the ledger has no fund; `404` for another ledger's fund). Transactions carry `carefree`, `carefree_fund_id` and `carefree_fund_name`.
