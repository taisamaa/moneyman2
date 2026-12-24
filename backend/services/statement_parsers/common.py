"""Shared data contract + helpers every statement parser (generic and
per-bank) builds on. A bank-specific parser (chase.py, capital_one.py, ...)
should only ever need to import from here, not reach into another bank's
module — that's what keeps one issuer's fix from risking another's.
"""

import io
import re
from datetime import date
from typing import List, Optional

from fastapi import HTTPException

from models.account import AccountModel
from statement_reader.boilerplate import _STATEMENT_BOILERPLATE_RE  # noqa: F401  (re-exported)
from statement_reader.model import ParsedStatement, ParsedTxn
from services.import_service import _to_float, _parse_loose_date  # reuse tolerant helpers


ParsedExpenseTxn = ParsedTxn
ParsedExpenseStatement = ParsedStatement


# ---------------------------------------------------------------------------
# Tabular-line parsing (date + amount + description) — shared by the generic
# parser and any bank parser that doesn't need its own row-matching logic.
# ---------------------------------------------------------------------------

# Numeric (07/15, 07/15/26) OR month-abbreviation (Jul 15, Jul. 15) — real
# credit-card statements commonly use the latter for the Trans/Post Date
# columns, with no year on the line (the statement header states the year).
DATE_RE = re.compile(
    r"\b(?:\d{1,2}/\d{1,2}(?:/\d{2,4})?"
    r"|(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)[a-z]*\.?\s+\d{1,2}\b)",
    re.IGNORECASE,
)
# Real statements often put a space between a leading minus and the dollar
# sign ("- $14.00", confirmed against an actual Capital One statement) — the
# space is easy to miss and silently drops the negative sign if not allowed for.
AMOUNT_RE = re.compile(r"-?\s*\$?\(?\d[\d,]*\.\d{2}\)?-?\s*(?:CR|cr)?")




def parse_date_token(token: str, year_hint: int) -> Optional[date]:
    """Try the token as-is (handles numeric dates once a year is appended,
    and any format _parse_loose_date already understands), then retry with
    year_hint appended for a year-less month-name date like "Jul 15"."""
    token = token.strip()
    return (
        _parse_loose_date(token)
        or _parse_loose_date(f"{token}/{year_hint}")
        or _parse_loose_date(f"{token}, {year_hint}")
    )


def extract_pdf_text_lines(content_bytes: bytes) -> List[str]:
    import pdfplumber

    lines: List[str] = []
    try:
        with pdfplumber.open(io.BytesIO(content_bytes)) as pdf:
            for page in pdf.pages:
                for table in page.extract_tables() or []:
                    for row in table:
                        cells = [str(c).replace("\n", " ").strip() for c in (row or []) if c]
                        if cells:
                            lines.append("  ".join(cells))
                page_text = page.extract_text() or ""
                lines.extend(ln for ln in page_text.splitlines() if ln.strip())
    except Exception as e:
        raise HTTPException(status_code=400, detail=f"Could not read PDF: {e}")
    return lines


def parse_tabular_line(line: str, year_hint: int) -> Optional[tuple]:
    """A statement transaction line is, loosely, `<date> <description> <amount>`
    (sometimes two dates — Trans Date, Post Date — the FIRST one on the line
    is used; real statements list Trans Date first, which is also the more
    accurate one for when a purchase actually happened). Some statements
    (confirmed on a real Chase checking statement) add a running BALANCE
    column after the amount — `DATE | DESCRIPTION | AMOUNT | BALANCE` — so
    when two dollar-shaped numbers appear, the FIRST is the transaction
    amount and any later one is a balance column, not part of this row.
    Returns (date, description, amount) or None if the line isn't a
    transaction row."""
    dates = DATE_RE.findall(line)
    amounts = [a for a in AMOUNT_RE.findall(line) if a.strip()]
    if not dates or not amounts:
        return None

    d = parse_date_token(dates[0], year_hint)
    if d is None:
        return None

    amount_str = amounts[0]
    amount = _to_float(amount_str)
    if amount is None:
        return None

    # Description = whatever's left after stripping every date/amount token.
    desc = line
    for tok in dates + amounts:
        desc = desc.replace(tok, " ")
    desc = re.sub(r"\s+", " ", desc).strip(" -$\t")
    if not desc:
        return None
    if _STATEMENT_BOILERPLATE_RE.search(desc):
        return None

    return (d, desc, amount)


def no_rows_parsed_warning(lines: List[str]) -> str:
    if not lines:
        return (
            "No text could be extracted from this PDF at all — it may be a "
            "scanned image rather than a text PDF, which this importer can't read yet."
        )
    return (
        f"Found {len(lines)} lines of text but none matched a date + amount "
        "transaction pattern. The statement's date or amount formatting may "
        "differ from what's supported yet."
    )


def detect_is_credit_card(account: AccountModel, text_sample: str) -> bool:
    if account.is_liability:
        return True
    type_low = (account.type or "").lower()
    if "credit" in type_low or "card" in type_low:
        return True
    if "checking" in type_low or "savings" in type_low or "hysa" in type_low:
        return False
    # Fallback: credit card statements always carry a "minimum payment due" /
    # "new balance" framing that checking statements never use.
    low = text_sample.lower()
    return "minimum payment due" in low or "new balance" in low
