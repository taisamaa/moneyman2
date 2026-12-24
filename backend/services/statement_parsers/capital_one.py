"""Capital One (credit card and checking) statement parsing.

Confirmed against a real Capital One credit-card statement screenshot:
Trans Date / Post Date columns (month-abbreviation, no year — "Jun 14"),
transactions split across two sections ("Payments, Credits and Adjustments"
then "Transactions"), and amounts with a SPACE between a leading minus and
the dollar sign ("- $5,117.85") — a real self-payment line reads exactly
"CAPITAL ONE MOBILE PYMT". All of that is handled correctly by the generic
parser's shared regexes today (see common.py's DATE_RE/AMOUNT_RE), so this
module has no Capital-One-specific override yet — it exists as the place to
add one the moment a real statement reveals something the generic parser
gets wrong, without risking Chase or any other bank.
"""

from .common import ParsedExpenseStatement
from .generic import parse_generic_bank_pdf


def parse_capital_one_pdf(content_bytes: bytes, *, is_credit_card: bool, year_hint: int, section=None) -> ParsedExpenseStatement:
    stmt = parse_generic_bank_pdf(content_bytes, is_credit_card=is_credit_card, year_hint=year_hint, section=section)
    stmt.source_format = "pdf_capital_one"
    stmt.detected_bank = "capital_one"
    return stmt
