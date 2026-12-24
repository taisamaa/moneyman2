# S&P 500, Dow and Nasdaq beside the portfolio (v0.11.1)

## Description
On the Invest tab, **Compare with the market** draws the portfolio's return beside the S&P 500, the Dow and the Nasdaq Composite over 1M, 3M, 6M, YTD, 1Y or all history, every line starting at 0% on the same day, with the gap in plain words ("ahead by 2.1 points").

Two choices keep it honest:
- **Deposits are taken out.** Adding money raises a portfolio's value but is not a return, so the portfolio line is a chained Modified Dietz return computed from the lots' purchase dates (manual accounts) or the cash-in/cash-out lines of Plaid investment transactions. Accounts whose deposits are unknown are left out and named. If none are known the line is the plain change in value and the card says it includes deposits.
- **Cited or absent.** Closes come from FRED's public CSV (`SP500`, `DJIA`, `NASDAQCOM`), no key needed, cached on the server and refreshed every six hours (retry after one). If FRED is down the last good values are shown (marked out of date after five days); with none, the card says so. Nothing is invented.

## Requirements and test cases
| # | Requirement | Test |
|---|---|---|
| 1 | CSV parsing skips the header and "." days; all three series come with a source and caveats | `backend/tests/test_market_indices.py` |
| 2 | Cache: asked once, served for six hours, retried hourly when offline, last good values when down, `null` when none, no partial cache | `test_market_indices.py` |
| 3 | A deposit is not counted as a gain (hand-worked cases: 5.00%, 21.00%, 2.65%, 4.65%) | `backend/tests/test_portfolio_performance.py` |
| 4 | Deposit dates without a balance are placed in the period that contains them and weighted by time invested | `test_portfolio_performance.py` |
| 5 | Dividends stay as returns; a withdrawal is a negative deposit; unknown accounts are excluded and named; another ledger's accounts never appear | `test_portfolio_performance.py` |
| 6 | Index rebasing: weekends, a later start, a trimmed end, no data; ahead/behind in points; signed wording | `frontend/test/core/benchmark_test.dart` |
| 7 | The card: default S&P line, toggling Dow/Nasdaq, behind vs ahead, range re-fetch, deposit and exclusion notes, stale/unavailable/short-history/failure states, 360 px | `frontend/test/widgets/market_compare_card_test.dart` |

## Limitations
- Price indexes only: dividends are not included, so a portfolio that reinvests them looks slightly better than a like-for-like comparison.
- "Nasdaq" is the Nasdaq Composite, not the Nasdaq-100.
- Closes are one trading day behind, and only the last five years are kept (FRED itself holds ten for the S&P 500).
- The comparison is portfolio-wide: it ignores the account filter above it.
- Modified Dietz assumes a deposit earned the average return of its period; with long gaps between balance snapshots that is an approximation.
