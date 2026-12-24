# statement_reader

Reads a bank or credit-card statement PDF into transactions, and checks its own work. A standalone module: it imports
nothing from the rest of the app (`tests/test_statement_reader_isolation.py` enforces that), so it can be run and tested
on its own: `python -m statement_reader statement.pdf [--card] [--all]`.

## Contract

`read_statement(pdf_bytes, *, is_credit_card, today) -> ParsedStatement`

- `transactions`: `date`, `amount` (negative = money out), `description`, `posted_date`, `synthesized`
- `reconciliation`: the statement's printed opening and closing balance against the rows read.
  `ok` (adds up), `mismatch` (a row is missing, doubled or has the wrong sign), `unavailable` (no balances found)
- `confidence`: `high` only when the balance check is `ok` and no line was left unread
- `skipped_lines`: lines that looked like transactions but could not be placed
- raises `StatementError(message)` only for a file that cannot be read at all (corrupt, password-protected)

The reader never says "fine" about numbers it could not verify: a statement that does not add up is reported as such.

## Layout

| file | job |
| --- | --- |
| `layout.py` | PDF to lines of words with x/y positions |
| `tokens.py` | dates, money amounts (US, European, `CR`, parentheses), locale |
| `summary.py` | opening/closing balance, period, interest and fee totals |
| `engine.py` | header columns, sections, rows, wrapped descriptions, direction of each amount |
| `reconcile.py` | the balance check, adding summary-only interest/fees, flipping sign convention, confidence |
| `issuers.py` | who issued it (informational only) |

## Tests

- `tests/statement_corpus/`: generated statements in many layouts with known answers (exact match required).
- `tests/statement_samples/`: reads real example statements from banks (downloaded by `scripts/fetch_statement_samples.py`,
  never committed) and compares the outcome with `expected.json` so a change cannot make any of them worse.
