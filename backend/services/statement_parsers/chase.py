"""Chase (credit card and checking) statement parsing.

No deviation from the generic parser today — Chase prints two dates per row
(Trans Date, Post Date), which the generic parser's "take the first date on
the line" rule already gets right, and its amount/sign format matches the
generic assumptions. This module exists as the place to add Chase-specific
handling the moment a real Chase statement reveals it needs one, without
touching Capital One or the generic parser.
"""

from .common import ParsedExpenseStatement
from .generic import parse_generic_bank_pdf


def parse_chase_pdf(content_bytes: bytes, *, is_credit_card: bool, year_hint: int, section=None) -> ParsedExpenseStatement:
    stmt = parse_generic_bank_pdf(content_bytes, is_credit_card=is_credit_card, year_hint=year_hint, section=section)
    stmt.source_format = "pdf_chase"
    stmt.detected_bank = "chase"
    return stmt
