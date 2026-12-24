# Backend: core

Last regenerated: 2026-11-25. Cross-cutting pieces: database session, config, auth dependencies, the `Scope`, crypto, categorization, pricing,
and the Plaid client and error table.

## `auth_deps.py` (49 lines)

_No module docstring._

Public: `get_current_user`, `get_current_admin_user`, `get_scope`

## `categorize.py` (170 lines)

Merchant -> category resolution: rules first, MCC fallback, else Uncategorized. Order: user/starter merchant rules, then Plaid's own category (core/

Classes: `MerchantFamily`

Public: `normalize_merchant`, `categorize`, `merchant_family`, `learn_from_correction`

## `config.py` (77 lines)

_No module docstring._

## `crypto.py` (36 lines)

Generic encrypt/decrypt for secrets at rest. Backs Plaid access tokens, per-user Plaid client_id/secret, and TOTP MFA

Classes: `EncryptionKeyMissing`

Public: `encrypt`, `decrypt`

## `database.py` (32 lines)

_No module docstring._

Public: `set_sqlite_pragma`, `get_db`

## `ignore_rules.py` (57 lines)

User-taught "this isn't a real transaction" rules — the reactive half of keeping mis-parsed statement boilerplate (summary/header lines that happen

Public: `get_patterns`, `matches_any`, `is_ignored`, `add_ignore_rule`

## `plaid_categories.py` (98 lines)

Plaid's own transaction categories -> the user's categories. Two ways a Plaid category finds a home, tried in this order (see

Public: `humanize`, `suggested_category_name`, `plaid_category_name`

## `plaid_client.py` (123 lines)

Plaid API client factory — credentials belong to the LEDGER (v0.10.2). The instance admin manages named Plaid credential sets

Public: `ledger_credentials`, `item_credentials`, `ledger_has_plaid_configured`, `get_plaid_client_for_ledger`, `get_plaid_client_for_item`

## `plaid_crypto.py` (18 lines)

Encrypt/decrypt Plaid access tokens at rest. Thin wrapper over core/crypto.py's generic encrypt/decrypt, kept as its own

Public: `encrypt_token`, `decrypt_token`

## `plaid_errors.py` (287 lines)

What a Plaid failure means, and what to do about it. Every failure on a bank link (a sync, a balance refresh, an ``item/get`` check) ends up here to be classified, so the app can say something

Classes: `Guidance`, `Classified`

Public: `guidance_for`, `classify`, `backoff`

## `prices.py` (416 lines)

Market-price service for investment holdings. Fetches current and historical closing prices for tickers from a free provider

Public: `latest_cached_current`, `get_price_timestamps`, `get_current_prices`, `probe_quotes`, `get_historical_close`

## `rate_limit.py` (55 lines)

Minimal in-process rate limiters for this app's unauthenticated routes: the invite routes (GET/POST /api/auth/invites/{token}...) and the login

Classes: `SlidingWindowLimiter`

Public: `rate_limit_invite_routes`, `rate_limit_login_routes`

## `scope.py` (17 lines)

Who is acting, and in which ledger. Every request that touches financial data runs against exactly one LEDGER the

Classes: `Scope`

## `security.py` (125 lines)

Password hashing, JWT issuance/verification, and TOTP helpers. Centralizes every primitive backend/services/auth_service.py needs so that

Classes: `TokenError`

Public: `hash_password`, `verify_password`, `generate_temp_password`, `create_access_token`, `create_mfa_challenge_token`, `create_refresh_token_value`, `hash_refresh_token`, `decode_token`, `generate_totp_secret`, `build_provisioning_uri`, `verify_totp_code`, `generate_recovery_codes`, `hash_recovery_code`, `verify_recovery_code`

## `trip_detection.py` (68 lines)

Detect flight/train/car-rental/lodging booking transactions so the Expenses tab can prompt "create a trip from this?" — the auto-detect half of

Public: `detect_booking`
