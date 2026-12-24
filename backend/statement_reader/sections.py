"""Combined statements: one PDF holding the summaries and transactions of several accounts."""

import re
from typing import List, Tuple

from .layout import Line
from .summary import OPEN_RE
from .tokens import looks_decimal_comma, tokenize

_ACCOUNT_WORDS = re.compile(
    r"account|checking|savings|chkg|sav\b|money\s+market|\bcd\b|certificate|card|loan|line\s+of\s+credit", re.IGNORECASE
)
_NOT_A_TITLE = re.compile(r"page\s+\d|account\s+(summary|activity|number|#)|^account\s*$", re.IGNORECASE)
_ACCOUNT_NUMBER = re.compile(r"(account|acct)\s*(number|no\.?|#)?\s*:?\s*#?\s*([\dxX* ]{6,})", re.IGNORECASE)
_MIN_GAP = 5  # lines between two opening-balance lines before they count as two accounts


def _money_only(toks) -> bool:
    return any(t.kind == "money" for t in toks) and not any(t.kind == "text" for t in toks)


def find_account_sections(lines: List[Line]) -> List[Tuple[int, int, str]]:
    """(first line, end line, label) for each account summary found; one entry when the statement holds one account.
    Each account starts at its opening-balance line; the label comes from the title just above it."""
    eu = looks_decimal_comma(lines)
    anchors: List[int] = []
    for i, ln in enumerate(lines):
        if not OPEN_RE.search(ln.text):
            continue
        has_money = any(t.kind == "money" for t in tokenize(ln, eu)) or (
            i + 1 < len(lines) and _money_only(tokenize(lines[i + 1], eu))
        )
        if has_money and (not anchors or i - anchors[-1] > _MIN_GAP):
            anchors.append(i)
    if len(anchors) < 2:
        return [(0, len(lines), "")]

    starts: List[Tuple[int, str]] = []
    for k, a in enumerate(anchors):
        floor = anchors[k - 1] + 1 if k else 0
        label, begin, last4 = "", a, ""
        for j in range(a - 1, max(floor, a - 12) - 1, -1):
            text = lines[j].text.strip()
            m = _ACCOUNT_NUMBER.search(text)
            if m and not last4:
                digits = re.sub(r"\D", "", m.group(3))
                last4 = digits[-4:] if len(digits) >= 4 else ""
            if not label and _ACCOUNT_WORDS.search(text) and not _NOT_A_TITLE.search(text):
                label, begin = re.sub(r"^your\s+", "", text[:60], flags=re.IGNORECASE), j
        if last4:
            label = f"{label or 'Account'} ending {last4}"
        starts.append((begin if k else 0, label or f"Account {k + 1}"))
    return [(st, starts[k + 1][0] if k + 1 < len(starts) else len(lines), lb) for k, (st, lb) in enumerate(starts)]
