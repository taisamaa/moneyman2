"""Turns a positioned line into tokens: dates, money, and plain text.

Dates are kept as *parts* until the whole document has been read, because "05/06" means May 6 in the US and 5 June
elsewhere, and a date with no year only gets one from the statement period (a December purchase on a January statement).
"""

import re
from dataclasses import dataclass
from datetime import date, timedelta
from typing import List, Optional, Tuple

from .layout import Line, Word

MONTHS = {
    "jan": 1, "feb": 2, "mar": 3, "apr": 4, "may": 5, "jun": 6,
    "jul": 7, "aug": 8, "sep": 9, "oct": 10, "nov": 11, "dec": 12,
}
_MONTH_WORD = re.compile(r"^(jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\.?,?$", re.IGNORECASE)
_DAY_WORD = re.compile(r"^(\d{1,2})(?:st|nd|rd|th)?,?$")
_YEAR_WORD = re.compile(r"^(\d{4})$")

_NUM_DATE = re.compile(r"^(\d{1,2})/(\d{1,2})(?:/(\d{4}|\d{2}))?\*?$")
_DASH_DATE = re.compile(r"^(\d{1,2})-(\d{1,2})(?:-(\d{4}|\d{2}))?$")
_DOT_DATE = re.compile(r"^(\d{1,2})\.(\d{1,2})\.(\d{4}|\d{2})$")
_ISO_DATE = re.compile(r"^(\d{4})[-/](\d{2})[-/](\d{2})$")
_MON_DAY_GLUED = re.compile(r"^(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)(\d{1,2})$", re.IGNORECASE)  # "JAN01"
_DAY_MON_WORD = re.compile(r"^(\d{1,2})[- ]?(jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\.?(?:[- ]?(\d{4}|\d{2}))?$", re.IGNORECASE)

_MONEY = re.compile(
    r"^(?P<open>\()?(?P<s1>[-−–+])?(?:US)?(?P<cur>[$€£])?(?P<s2>[-−–+])?"
    r"(?P<num>\d{1,3}(?:,\d{3})*\.\d{2}|\d+\.\d{2})(?P<close>\))?(?P<tail>[-+]|CR|DR|Cr|Dr|cr|dr)?$"
)
_MONEY_EU = re.compile(
    r"^(?P<open>\()?(?P<s1>[-−–+])?(?P<cur>[€£$])?(?P<s2>[-−–+])?"
    r"(?P<num>\d{1,3}(?:\.\d{3})*,\d{2}|\d+,\d{2})(?P<close>\))?(?P<tail>[-+]|CR|DR|Cr|Dr|cr|dr)?$"
)
_SIGN_WORDS = {"-", "−", "–", "+"}
_TAIL_WORDS = {"CR", "DR", "Cr", "Dr", "cr", "dr", "-", "+"}


@dataclass
class DateParts:
    """`order` is "mdy-or-dmy" for 05/06 style, "md" for a month name or ISO (nothing to guess)."""
    a: int
    b: int
    year: Optional[int]
    numeric: bool  # True: a/b are ambiguous (month/day or day/month)
    iso: bool = False


@dataclass
class Tok:
    kind: str  # "date" | "money" | "text"
    text: str
    x0: float
    x1: float
    date: Optional[DateParts] = None
    value: float = 0.0  # money magnitude, always >= 0
    negative: bool = False  # printed with a minus, parentheses, or a trailing minus
    marker: Optional[str] = None  # "CR" / "DR" when printed

    @property
    def cx(self) -> float:
        return (self.x0 + self.x1) / 2


def _norm(s: str) -> str:
    return s.replace("−", "-").replace("–", "-")


def parse_money_word(text: str, eu: bool = False) -> Optional[Tuple[float, bool, Optional[str]]]:
    """(magnitude, printed_negative, CR/DR marker) or None when the word is not an amount."""
    m = (_MONEY_EU if eu else _MONEY).match(text)
    if not m:
        return None
    raw = m.group("num")
    try:
        value = float(raw.replace(".", "").replace(",", ".")) if eu else float(raw.replace(",", ""))
    except ValueError:
        return None
    negative = bool(m.group("open") and m.group("close")) or _norm(m.group("s1") or "") == "-" or _norm(m.group("s2") or "") == "-"
    tail = m.group("tail")
    marker = None
    if tail:
        if tail == "-":
            negative = True
        elif tail.upper() in ("CR", "DR"):
            marker = tail.upper()
    return value, negative, marker


def _make_date(p: DateParts, dmy: bool, default_year: Optional[int]) -> Optional[date]:
    year = p.year if p.year is not None else default_year
    if year is None:
        return None
    if p.iso or not p.numeric:
        month, day = p.a, p.b
    elif dmy:
        day, month = p.a, p.b
    else:
        month, day = p.a, p.b
    try:
        return date(year, month, day)
    except ValueError:
        return None


def _year4(y: str) -> int:
    n = int(y)
    if n < 100:
        return 2000 + n if n < 70 else 1900 + n
    return n


def _numeric_valid(a: int, b: int) -> bool:
    # one reading must be a real month/day
    return (1 <= a <= 12 and 1 <= b <= 31) or (1 <= b <= 12 and 1 <= a <= 31)


def _try_date(words: List[Word], i: int) -> Optional[Tuple[DateParts, int]]:
    """A date starting at words[i]; returns (parts, number of words used)."""
    w = _norm(words[i].text)
    m = _ISO_DATE.match(w)
    if m and 1 <= int(m.group(2)) <= 12 and 1 <= int(m.group(3)) <= 31:
        return DateParts(int(m.group(2)), int(m.group(3)), int(m.group(1)), numeric=False, iso=True), 1
    for rx, needs_year in ((_NUM_DATE, False), (_DASH_DATE, False), (_DOT_DATE, True)):
        m = rx.match(w)
        if m:
            a, b = int(m.group(1)), int(m.group(2))
            if not _numeric_valid(a, b):
                return None
            if needs_year and not m.group(3):
                return None
            return DateParts(a, b, _year4(m.group(3)) if m.group(3) else None, numeric=True), 1
    m = _DAY_MON_WORD.match(w)
    if m:
        mon = MONTHS[m.group(2).lower()[:3]]
        day = int(m.group(1))
        if 1 <= day <= 31:
            return DateParts(mon, day, _year4(m.group(3)) if m.group(3) else None, numeric=False), 1
    m = _MON_DAY_GLUED.match(w)
    if m and 1 <= int(m.group(2)) <= 31:
        return DateParts(MONTHS[m.group(1).lower()], int(m.group(2)), None, numeric=False), 1
    if _MONTH_WORD.match(w) and i + 1 < len(words):
        mon = MONTHS[w.lower()[:3]]
        dy = re.match(r"^(\d{1,2})/(\d{2})$", words[i + 1].text)  # "JUL 31/24"
        if dy and 1 <= int(dy.group(1)) <= 31:
            return DateParts(mon, int(dy.group(1)), _year4(dy.group(2)), numeric=False), 2
        dm = _DAY_WORD.match(words[i + 1].text)
        if dm and 1 <= int(dm.group(1)) <= 31:
            used = 2
            year = None
            # "Jan 15, 2026" / "Jan 15 2026"; a following bare 4-digit number is a year only when it's plausible.
            if i + 2 < len(words):
                ym = _YEAR_WORD.match(words[i + 2].text)
                if ym and 1990 <= int(ym.group(1)) <= 2100:
                    year, used = int(ym.group(1)), 3
            return DateParts(mon, int(dm.group(1)), year, numeric=False), used
    # "15 Jan" / "15 January 2026"
    dm = _DAY_WORD.match(w)
    if dm and i + 1 < len(words) and _MONTH_WORD.match(words[i + 1].text) and 1 <= int(dm.group(1)) <= 31:
        mon = MONTHS[words[i + 1].text.lower()[:3]]
        used, year = 2, None
        if i + 2 < len(words):
            ym = _YEAR_WORD.match(words[i + 2].text)
            if ym and 1990 <= int(ym.group(1)) <= 2100:
                year, used = int(ym.group(1)), 3
        return DateParts(mon, int(dm.group(1)), year, numeric=False), used
    return None


def tokenize(line: Line, eu: bool = False) -> List[Tok]:
    words = line.words
    out: List[Tok] = []
    i = 0
    while i < len(words):
        w = words[i]
        d = _try_date(words, i)
        if d is not None:
            parts, used = d
            out.append(Tok("date", " ".join(x.text for x in words[i:i + used]), w.x0, words[i + used - 1].x1, date=parts))
            i += used
            continue

        text = w.text
        used = 1
        nxt = words[i + 1] if i + 1 < len(words) else None
        # "- $14.00" and "$ 14.00" arrive as two words
        if nxt is not None and text in _SIGN_WORDS and nxt.x0 - w.x1 < 12:
            text, used = _norm(text) + nxt.text, 2
        elif nxt is not None and text in ("$", "€", "£") and nxt.x0 - w.x1 < 12:
            text, used = text + nxt.text, 2
        parsed = parse_money_word(text, eu)
        if parsed is not None:
            value, negative, marker = parsed
            last = words[i + used - 1]
            # "$150.00 CR" / "150.00 -"
            if marker is None and i + used < len(words):
                tail = words[i + used]
                if tail.text in _TAIL_WORDS and tail.x0 - last.x1 < 12:
                    if tail.text == "-":
                        negative = True
                    elif tail.text.upper() in ("CR", "DR"):
                        marker = tail.text.upper()
                    if tail.text != "+":
                        used += 1
                        last = words[i + used - 1]
            out.append(Tok("money", " ".join(x.text for x in words[i:i + used]), w.x0, last.x1, value=value, negative=negative, marker=marker))
            i += used
            continue
        out.append(Tok("text", w.text, w.x0, w.x1))
        i += 1
    return out


def detect_locale(token_lines: List[List[Tok]]) -> Tuple[bool, bool]:
    """(day_first, decimal_comma) read from the whole document."""
    dmy_evidence = mdy_evidence = 0
    us_money = eu_money = 0
    for toks in token_lines:
        for t in toks:
            if t.kind == "date" and t.date and t.date.numeric:
                if t.date.a > 12:
                    dmy_evidence += 1
                if t.date.b > 12:
                    mdy_evidence += 1
    return (dmy_evidence > 0 and mdy_evidence == 0), False


def looks_decimal_comma(lines: List[Line]) -> bool:
    us = eu = 0
    for ln in lines:
        for w in ln.words:
            t = _norm(w.text).lstrip("(-+$€£").rstrip(")-+")
            if re.match(r"^\d{1,3}(?:,\d{3})*\.\d{2}$|^\d+\.\d{2}$", t):
                us += 1
            elif re.match(r"^\d{1,3}(?:\.\d{3})*,\d{2}$|^\d+,\d{2}$", t):
                eu += 1
    return eu >= 3 and eu > 2 * us


def to_date(p: DateParts, dmy: bool, default_year: Optional[int] = None) -> Optional[date]:
    return _make_date(p, dmy, default_year)


def resolve_yearless(p: DateParts, dmy: bool, period: Optional[Tuple[date, date]], today: date) -> Optional[date]:
    """A date printed without a year: pick the year that lands it in (or nearest to) the statement period."""
    if p.year is not None:
        return _make_date(p, dmy, None)
    if period:
        start, end = period
        best, best_d = None, None
        for y in (end.year, end.year - 1, end.year + 1, start.year):
            cand = _make_date(p, dmy, y)
            if cand is None:
                continue
            lo, hi = start - timedelta(days=10), end + timedelta(days=10)
            dist = 0 if lo <= cand <= hi else min(abs((cand - lo).days), abs((cand - hi).days))
            if best_d is None or dist < best_d:
                best, best_d = cand, dist
        return best
    cand = _make_date(p, dmy, today.year)
    if cand is not None and cand > today + timedelta(days=7):
        cand = _make_date(p, dmy, today.year - 1)
    return cand
