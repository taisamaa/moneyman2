"""What the statement says about itself: its period, opening and closing balances, and the totals it prints.

This is what lets the importer check its own work. A statement is a closed system: opening balance plus every
transaction must equal the closing balance (for a card: previous balance plus charges minus payments is the new balance).
If the rows we read don't add up to that, something was misread, and the person is told instead of getting wrong numbers.
"""

import re
from dataclasses import dataclass, field
from datetime import date, timedelta
from typing import Dict, List, Optional, Tuple

from .layout import Line
from .tokens import Tok, to_date, resolve_yearless, DateParts

_PERIOD_HINT = re.compile(
    r"statement\s*(period|date)|billing\s*(period|cycle)|closing\s*date|opening\s*/\s*closing|\bperiod\b|"
    r"\bthrough\b|\bthru\b|for\s+the\s+period|account\s+activity\s+for|\bfrom\b.+\bto\b|activity\s+(from|for)",
    re.IGNORECASE,
)

OPEN_RE = re.compile(r"\b(previous|prior|beginning|opening|starting|last)\s+(statement\s+)?(ledger\s+)?balance\b", re.IGNORECASE)
CLOSE_RE = re.compile(r"\b(new|ending|closing|final|statement)\s+(statement\s+)?(ledger\s+)?balance\b", re.IGNORECASE)
_BALANCE_ON_RE = re.compile(r"^\W*balance\s+(on|as\s+of|at)\b", re.IGNORECASE)
_NOT_A_BALANCE = re.compile(r"daily|average|available|minimum|credit\s+limit|ending\s+in|transfer", re.IGNORECASE)

_COMPONENTS = [
    ("interest_charged", re.compile(r"^\W*(total\s+)?interest\s+charge[sd]?\b(?!.*(rate|calculation|saved))", re.IGNORECASE)),
    ("fees_charged", re.compile(r"^\W*(total\s+)?fees\s+charged\b|^\W*total\s+fees\b", re.IGNORECASE)),
    ("interest_earned", re.compile(r"^\W*(total\s+)?interest\s+(earned|paid)(\s+this\s+(period|statement))?\b(?!.*(year|ytd|life))", re.IGNORECASE)),
    ("payments_credits", re.compile(r"^\W*(payments?\s*,?\s*(and\s+)?)?credits?(\s+and\s+adjustments?)?\b|^\W*payments?\b", re.IGNORECASE)),
    ("purchases", re.compile(r"^\W*(total\s+)?(new\s+)?purchases?\b", re.IGNORECASE)),
    ("cash_advances", re.compile(r"^\W*(total\s+)?cash\s+advances?\b(?!.*(limit|available|line))", re.IGNORECASE)),
    ("balance_transfers", re.compile(r"^\W*(total\s+)?balance\s+transfers?\b", re.IGNORECASE)),
]


@dataclass
class Summary:
    opening: Optional[float] = None
    closing: Optional[float] = None
    period: Optional[Tuple[date, date]] = None
    components: Dict[str, float] = field(default_factory=dict)


def _first_money(toks: List[Tok]) -> Optional[Tok]:
    for t in toks:
        if t.kind == "money":
            return t
    return None


def _label_text(toks: List[Tok]) -> str:
    parts = []
    for t in toks:
        if t.kind == "money":
            break
        parts.append(t.text)
    return " ".join(parts)


def find_period(lines: List[Line], token_lines: List[List[Tok]], dmy: bool) -> Optional[Tuple[date, date]]:
    first_page = lines[0].page if lines else 0
    found: Dict[bool, List[date]] = {True: [], False: []}
    for ln, toks in zip(lines, token_lines):
        dates = [t for t in toks if t.kind == "date" and t.date]
        if not dates:
            continue
        if not _PERIOD_HINT.search(ln.text):
            # a bare "December 3, 2025 - January 2, 2026" under the title; two full dates on one line near the top
            full = [to_date(t.date, dmy) for t in dates if t.date.year is not None]
            full = [d for d in full if d is not None]
            if ln.page != first_page or len(full) < 2 or not (15 <= (max(full) - min(full)).days <= 400) or len(dates) > 3:
                continue
        years = [t.date.year for t in dates if t.date.year is not None]
        known = max(years) if years else None
        bucket = found[ln.page == first_page]
        for t in dates:
            d = None
            if t.date.year is not None:
                d = to_date(t.date, dmy)
            elif known is not None:
                # a yearless "Jan 12" in "Jan 12 - Feb 11, 2026": same year, or the one before when it would land after the end
                latest = max((to_date(x.date, dmy) for x in dates if x.date.year is not None), default=None)
                d = to_date(t.date, dmy, known)
                if d is not None and latest is not None and d > latest:
                    d = to_date(t.date, dmy, known - 1)
            if d is not None:
                bucket.append(d)
    for ds in (found[True], found[False]):
        if ds:
            lo, hi = min(ds), max(ds)
            if (hi - lo).days <= 400:
                if lo == hi:
                    lo = hi - timedelta(days=35)
                return lo, hi
    return None


def _balance_from(lines, token_lines, idx) -> Optional[float]:
    """The amount for a label at lines[idx]: on the same line, else on the next line when it sits under the label."""
    t = _first_money(token_lines[idx])
    if t is not None:
        return -t.value if t.negative else t.value
    for j in (idx + 1, idx + 2):
        if j < len(lines) and lines[j].page == lines[idx].page and lines[j].top - lines[idx].bottom < 24:
            nxt = _first_money(token_lines[j])
            if nxt is not None and len([x for x in token_lines[j] if x.kind != "money"]) <= 2:
                if abs(nxt.x0 - lines[idx].words[0].x0) < 160:
                    return -nxt.value if nxt.negative else nxt.value
    return None


def summarize(lines: List[Line], token_lines: List[List[Tok]], dmy: bool) -> Summary:
    s = Summary(period=find_period(lines, token_lines, dmy))
    dated: List[Tuple[date, float]] = []
    for i, (ln, toks) in enumerate(zip(lines, token_lines)):
        label = _label_text(toks)
        if not label:
            continue
        if s.opening is None and OPEN_RE.search(label) and not _NOT_A_BALANCE.search(label):
            s.opening = _balance_from(lines, token_lines, i)
            continue
        if s.closing is None and CLOSE_RE.search(label) and not _NOT_A_BALANCE.search(label):
            s.closing = _balance_from(lines, token_lines, i)
            continue
        if _BALANCE_ON_RE.search(label):
            m = _first_money(toks)
            dt = next((t.date for t in toks if t.kind == "date" and t.date), None)
            d = None
            if dt is not None:
                d = resolve_yearless(dt, dmy, s.period, date.today()) if s.period or dt.year else None
            if m is not None:
                dated.append((d, -m.value if m.negative else m.value))
            continue
        for name, rx in _COMPONENTS:
            if name not in s.components and rx.search(label):
                m = _first_money(toks)
                if m is not None:
                    s.components[name] = m.value
                break
    if dated and (s.opening is None or s.closing is None):
        if all(d is not None for d, _ in dated):
            dated.sort(key=lambda p: p[0])  # else: the order they appear in, top to bottom
        if len(dated) >= 2:
            if s.opening is None:
                s.opening = dated[0][1]
            if s.closing is None:
                s.closing = dated[-1][1]
    return s
