"""statement_reader: reads a bank or credit-card statement PDF into transactions and checks its own work.

A standalone module. It imports nothing from the rest of the app (no web framework, no database, no models), so it can
be tested, run and reused on its own: `python -m statement_reader file.pdf`.

    from statement_reader import read_statement
    stmt = read_statement(pdf_bytes, is_credit_card=False)
    stmt.transactions      # date, amount (negative = out), description, posted_date
    stmt.reconciliation    # opening + rows == closing?  status ok | mismatch | unavailable
    stmt.confidence        # high | medium | low

See README.md in this folder for the contract and how the reader is tested.
"""

from .errors import StatementError
from .issuers import detect_issuer
from .model import ParsedStatement, ParsedTxn
from .reconcile import read_statement

__all__ = ["ParsedStatement", "ParsedTxn", "StatementError", "detect_issuer", "read_statement"]
