# MVP checklist

What gates MoneyMan's first public release, v0.1.0. ✅ done, ⬜ not done.

## Features

| Feature | Status | Notes |
|---|---|---|
| Accounts and net worth | ✅ | Hand-kept accounts, balance updates, liability accounts, account analysis and graphs |
| Savings buckets (goals) | ✅ | Percentage or fixed-amount deposit routing across accounts, with targets and pace |
| Expenses and income | ✅ | CSV, OFX and PDF statement import (Chase and Capital One tuned, generic fallback), manual entry, automatic categorization, rules, search, bulk delete |
| Investments | ✅ | Per-lot cost basis, gain, short and long-term split, year to date, Fidelity import, live prices (Finnhub) |
| Plaid bank linking | ✅ | Link, transaction sync, background sync, admin-managed key sets per ledger |
| Users and sign-in | ✅ | JWT, argon2, TOTP two-factor, invite links, password reset by email |
| Ledgers | ✅ | Ledgers own all financial data, and membership is the access rule. See [LEDGERS.md](LEDGERS.md) |
| Admin | ✅ | No separate admin panel: the admin's Settings and menu gain Administration entries (users, ledgers, instance) |
| Web app | ✅ | The same Flutter app, served by the backend at `/` and included in every published image |
| Deployment | ✅ | Docker Compose stack. See [INSTALLATION.md](INSTALLATION.md) |

## Quality bar

| Item | Status | Notes |
|---|---|---|
| Tests and static analysis | ✅ | CI runs the full backend `pytest` and `flutter analyze --no-fatal-infos` on every push. Check `pytest --cov=. --cov-report=term-missing` by hand before a release; there's no enforced coverage percentage |
| Security review of sign-in, two-factor and admin | ✅ | Rate limits on sign-in, password reset and invites; refresh-token rotation with reuse detection; two-factor secrets, Plaid tokens and the SMTP password encrypted at rest; reset and invite links built only from `PUBLIC_BASE_URL` |

## Release

| Item | Status | Notes |
|---|---|---|
| Tag v0.1.0 | ⬜ | Release notes are in [releases/v0.1.0.md](releases/v0.1.0.md). Tag `v0.1.0` on `main` |
