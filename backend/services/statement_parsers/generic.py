"""Fallback PDF parser for any bank without its own tuned module — a
heuristic tabular parser (same spirit as import_service.py's CSV column
sniffing). This is what makes a brand-new, never-seen-before bank at least
attemptable on day one; a bank gets its own module (chase.py, capital_one.py,
...) only once the generic parser demonstrably gets something wrong for it.
"""

from datetime import date

from core import clock

from fastapi import HTTPException

from statement_reader import StatementError, read_statement

from .common import (
    ParsedExpenseStatement,
    ParsedExpenseTxn,
    extract_pdf_text_lines,
    no_rows_parsed_warning,
    parse_tabular_line,
)


def parse_generic_bank_pdf(content_bytes: bytes, *, is_credit_card: bool, year_hint: int, section=None) -> ParsedExpenseStatement:
    """The layout-aware engine first; the old line-by-line reader only when the engine finds nothing at all."""
    today = clock.today()
    if year_hint and year_hint != today.year:
        today = date(year_hint, 12, 31)
    try:
        primary = read_statement(content_bytes, is_credit_card=is_credit_card, today=today, section=section)
    except StatementError as e:
        raise HTTPException(status_code=400, detail=e.message)
    if primary.transactions or primary.sections or (primary.reconciliation or {}).get("note") == "investment statement":
        return primary
    legacy = _parse_line_by_line(content_bytes, is_credit_card=is_credit_card, year_hint=year_hint)
    if legacy.transactions:
        legacy.confidence = "low"
        legacy.warnings.insert(
            0, "This statement's layout was not recognised, so it was read line by line without any checking. Compare every row with your statement."
        )
        return legacy
    primary.skipped_lines = primary.skipped_lines or []
    return primary


def _parse_line_by_line(content_bytes: bytes, *, is_credit_card: bool, year_hint: int) -> ParsedExpenseStatement:
    stmt = ParsedExpenseStatement(source_format="pdf_generic")
    lines = extract_pdf_text_lines(content_bytes)

    for line in lines:
        parsed = parse_tabular_line(line, year_hint)
        if parsed is None:
            continue
        d, desc, raw_amount = parsed
        # Credit-card statements print charges positive and credits
        # (payments, refunds, adjustments) negative — confirmed against a
        # real Capital One statement — the OPPOSITE of the app's own
        # convention (negative = money out), so a uniform flip recovers it.
        # Trusting the statement's own sign here (rather than guessing from
        # wording) is what correctly catches EVERY credit generically —
        # a self-payment, a marketplace credit, a return — without having
        # to enumerate each one's phrasing; see core categorize.
        # Checking/savings PDFs already print in the app's own convention.
        amount = -raw_amount if is_credit_card else raw_amount
        stmt.transactions.append(ParsedExpenseTxn(date=d, amount=amount, description=desc))

    if not stmt.transactions:
        stmt.warnings.append(no_rows_parsed_warning(lines))
    return stmt
