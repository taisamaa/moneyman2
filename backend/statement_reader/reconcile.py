"""One reader for any statement PDF, with a built-in check on its own work.

`engine.run` reads the rows; this module then asks the question every statement can answer: do the rows add up to the
statement's own opening and closing balance? If not, it tries the two things that commonly explain a gap (a card that
prints charges with the opposite sign, interest or fees that the statement lists only in its summary), and if the gap
is still there it says so, loudly, rather than returning numbers that look right and are not.
"""

from datetime import date
from itertools import combinations
from typing import List, Optional

from .model import ParsedStatement, ParsedTxn
from .engine import EngineResult, Row, run_lines
from .layout import read_lines
from .sections import find_account_sections

_TOL = 0.011


def _net(rows: List[Row]) -> float:
    return round(sum(r.amount for r in rows), 2)


def _expected_net(res: EngineResult, is_card: bool) -> Optional[float]:
    s = res.summary
    if s.opening is None or s.closing is None:
        return None
    # a card's balance is what is OWED: charges (money out in the app's sign) raise it
    return round(s.opening - s.closing if is_card else s.closing - s.opening, 2)


def _synthesize(res: EngineResult, missing: float, is_card: bool) -> Optional[List[Row]]:
    comps = res.summary.components
    options = []
    if comps.get("interest_charged"):
        options.append(("Interest charged", -comps["interest_charged"]))
    if comps.get("fees_charged"):
        options.append(("Fees charged", -comps["fees_charged"]))
    if comps.get("interest_earned") and not is_card:
        options.append(("Interest paid", comps["interest_earned"]))
    when = (res.summary.period[1] if res.summary.period else None) or (res.rows[-1].date if res.rows else None)
    if when is None:
        return None
    for n in range(1, len(options) + 1):
        for combo in combinations(options, n):
            if abs(sum(v for _, v in combo) - missing) <= _TOL:
                return [
                    Row(date=when, post=None, description=name, value=abs(v), direction=1 if v > 0 else -1,
                        source="summary", printed_negative=False, balance=None, page=0, synthesized=True)
                    for name, v in combo
                ]
    return None


def _build(res: EngineResult, is_credit_card: bool) -> ParsedStatement:
    stmt = ParsedStatement(source_format="pdf_generic")
    if res.brokerage:
        stmt.confidence = "low"
        stmt.warnings.append(
            "This looks like an investment (brokerage) statement, not a bank or card statement. Use Import positions for holdings, "
            "or download the cash transactions as a CSV from your broker."
        )
        stmt.reconciliation = {
            "status": "unavailable", "opening_balance": None, "closing_balance": None, "parsed_net": 0.0,
            "expected_net": None, "difference": None, "note": "investment statement",
        }
        return stmt
    rows = list(res.rows)
    expected = _expected_net(res, is_credit_card)
    status, note = "unavailable", ""

    if expected is not None and rows:
        diff = round(_net(rows) - expected, 2)
        if abs(diff) <= _TOL:
            status = "ok"
        else:
            repaired = False
            # 1. interest / fees the statement only lists in its summary box
            extra = _synthesize(res, round(expected - _net(rows), 2), is_credit_card)
            if extra:
                rows.extend(extra)
                stmt.warnings.append(
                    "Added " + " and ".join(f"{r.description.lower()} ${r.value:,.2f}" for r in extra)
                    + " from the statement's summary: it is part of the balance but is not listed as a dated row."
                )
                status, repaired = "ok", True
            # 2. every row that took its direction from its printed sign had it backwards
            if not repaired:
                printed = [r for r in rows if r.source in ("printed", "default")]
                if printed:
                    for r in printed:
                        r.direction = -r.direction
                    if abs(_net(rows) - expected) <= _TOL:
                        status, repaired = "ok", True
                        stmt.warnings.append("This statement prints amounts with the opposite sign to most; they were read accordingly.")
                    else:
                        for r in printed:
                            r.direction = -r.direction
            if not repaired:
                status = "mismatch"
                diff = round(_net(rows) - expected, 2)
                note = (
                    f"The transactions read from this PDF add up to {_net(rows):,.2f}, but the statement's balances say "
                    f"{expected:,.2f} (difference {diff:,.2f}). A row may be missing, doubled, or have the wrong sign."
                )
    elif expected is not None and not rows:
        status = "mismatch"
        note = "The statement shows balances but no transactions could be read from it."

    for r in rows:
        stmt.transactions.append(
            ParsedTxn(date=r.date, amount=r.amount, description=r.description, posted_date=r.post, synthesized=r.synthesized)
        )
    stmt.skipped_lines = res.skipped[:12]
    if res.summary.period:
        stmt.period_start, stmt.period_end = res.summary.period
    stmt.reconciliation = {
        "status": status,
        "opening_balance": res.summary.opening,
        "closing_balance": res.summary.closing,
        "parsed_net": _net(rows),
        "expected_net": expected,
        "difference": None if expected is None else round(_net(rows) - expected, 2),
        "note": note,
    }
    if status == "mismatch":
        stmt.warnings.append(note)
    if res.skipped:
        stmt.warnings.append(
            f"{len(res.skipped)} line{'s' if len(res.skipped) != 1 else ''} looked like transactions but could not be read; check them against your statement."
        )

    if status == "ok" and not res.skipped:
        stmt.confidence = "high"
    elif status == "ok" or (status == "unavailable" and rows and not res.skipped):
        stmt.confidence = "medium"
    else:
        stmt.confidence = "low"
    if status == "unavailable" and rows:
        stmt.warnings.append(
            "This statement's opening and closing balances could not be found, so the rows could not be checked against them."
        )
    if not rows:
        stmt.warnings.append(
            "No transactions could be found in this PDF. If it is a scan or a photo of a statement, download the CSV or "
            "PDF from your bank instead."
            if res.in_table_found
            else "No transaction table could be found in this PDF. It may be a scanned image rather than a text PDF, which "
            "this importer cannot read yet; download the CSV or a text PDF from your bank instead."
        )
    return stmt


def read_statement(content: bytes, *, is_credit_card: bool, today: date, section: Optional[int] = None) -> ParsedStatement:
    """Read a statement PDF. A combined statement (several accounts in one PDF) comes back with `sections`, one per
    account, each checked against its own balances; pass `section` to get one of them as the result."""
    lines = read_lines(content)
    whole = run_lines(lines, is_credit_card, today)
    stmt = _build(whole, is_credit_card)
    if whole.brokerage:
        return stmt
    spans = find_account_sections(lines)
    if len(spans) >= 2 and (section is not None or (stmt.reconciliation or {}).get("status") != "ok"):
        parts = []
        for k, (lo, hi, label) in enumerate(spans):
            sub = _build(run_lines(lines[lo:hi], is_credit_card, today), is_credit_card)
            sub.account_label, sub.section_index = label, k
            parts.append(sub)
        with_rows = [p for p in parts if p.transactions]
        good = [p for p in with_rows if (p.reconciliation or {}).get("status") == "ok"]
        if len(with_rows) >= 2 and good:
            if section is not None:
                chosen = next((p for p in with_rows if p.section_index == section), None)
                if chosen is not None:
                    chosen.sections = with_rows
                    return chosen
            stmt.transactions = []
            stmt.sections = with_rows
            stmt.confidence = "low"
            stmt.warnings = [
                f"This PDF holds {len(with_rows)} accounts. Choose the one to import: "
                + "; ".join(f"{p.account_label} ({len(p.transactions)} transactions)" for p in with_rows)
                + "."
            ]
    return stmt
