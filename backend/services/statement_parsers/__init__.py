"""Glue between the app and the standalone `statement_reader` package.

Reading a PDF is done by `statement_reader` (no app imports). This package adds what only the app knows: which account
the statement is for (credit card or not), turning reader errors into HTTP 400s, and the older line-by-line reader as a
last resort when the reader finds no rows at all. `chase.py` and `capital_one.py` only label the issuer.
"""

from datetime import date
from typing import Optional, Tuple

from models.account import AccountModel

from .capital_one import parse_capital_one_pdf
from .chase import parse_chase_pdf
from .common import ParsedExpenseStatement, ParsedExpenseTxn, detect_is_credit_card, extract_pdf_text_lines
from .generic import parse_generic_bank_pdf
from core import clock
from statement_reader.issuers import detect_issuer

__all__ = [
    "ParsedExpenseStatement",
    "ParsedExpenseTxn",
    "detect_is_credit_card",
    "parse_pdf",
]

# Registry: bank name -> its parser function.
PARSERS = {
    "chase": parse_chase_pdf,
    "capital_one": parse_capital_one_pdf,
}

def detect_bank(text_sample: str) -> Optional[str]:
    return detect_issuer(text_sample)


def parse_pdf(content_bytes: bytes, account: AccountModel, section=None) -> Tuple[ParsedExpenseStatement, bool]:
    """Detects the issuing bank + whether this account is a credit card,
    dispatches to that bank's parser (or the generic fallback), and returns
    (parsed statement, is_credit_card) — the caller needs is_credit_card too,
    for kind inference downstream."""
    lines = extract_pdf_text_lines(content_bytes)
    # The whole document, not just the first 40 lines — the issuer's legal
    # name commonly only appears in a footer/disclosure/contact page later
    # in a multi-page statement, not on page 1 (see _CAPITAL_ONE_PRODUCT_
    # NAMES_RE above for why page 1 alone isn't reliable for Capital One).
    sample = "\n".join(lines)
    bank = detect_bank(sample)
    is_credit_card = detect_is_credit_card(account, sample)
    year_hint = clock.today().year

    parser = PARSERS.get(bank, parse_generic_bank_pdf)
    stmt = parser(content_bytes, is_credit_card=is_credit_card, year_hint=year_hint, section=section)
    if bank and not stmt.detected_bank:
        stmt.detected_bank = bank
    if bank is None:
        stmt.warnings.append(
            "Could not identify the issuing bank; used the generic statement parser. "
            "Review the transactions below carefully."
        )
    return stmt, is_credit_card
