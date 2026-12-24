"""The statement engine: one layout-aware parser for every bank.

How it reads a statement, in the order a person would:

  1. Rebuild the page's rows with each word's position (`layout`), and recognise dates and amounts in them (`tokens`).
  2. Read what the statement says about itself: its period, opening and closing balance (`summary`).
  3. Walk the rows top to bottom keeping three pieces of state: the *column header* last seen (which x position is
     money out, money in, the running balance), the *section* last seen ("Deposits", "Purchases", "Fees"), and whether
     we are inside a transaction table at all (so the summary box, rewards, and fine print are never read as spending).
  4. A transaction is a date-led row with an amount. A row with a date but no amount waits for the amount on a later line;
     a row with no date but text is the previous transaction's wrapped description.
  5. Money out versus money in comes, strongest first, from the column it is printed in, the section it sits under, a
     running-balance column (the balance after must equal the balance before plus the amount), then its printed sign.
  6. Finally the result is checked against the statement's own totals; see `reconcile`.
"""

import re
from dataclasses import dataclass, field
from datetime import date
from typing import List, Optional, Tuple

from .boilerplate import _STATEMENT_BOILERPLATE_RE
from .layout import Line, read_lines
from .summary import CLOSE_RE, OPEN_RE, Summary, summarize
from .tokens import Tok, detect_locale, looks_decimal_comma, resolve_yearless, tokenize

# --------------------------------------------------------------------------------------------------------------------
# Column headers
# --------------------------------------------------------------------------------------------------------------------

_HEADER_PHRASES = [
    ("post", re.compile(r"^(post(ed|ing)?\s+date|date\s+posted|posted|posting|post)$", re.IGNORECASE)),
    ("date", re.compile(r"^(trans(action)?\.?\s+date|date\s+of\s+trans(action)?|txn\s+date|date)$", re.IGNORECASE)),
    ("balance", re.compile(r"^((running|ending(\s+daily)?|daily(\s+ending)?|resulting)\s+)?balance(\s*\(?\$?\)?)?$", re.IGNORECASE)),
    ("debit", re.compile(r"^(withdrawals?|debits?|money\s+out|paid\s+out|charges|subtractions|withdrawals?\s*/\s*debits?|debits?\s*/\s*withdrawals?|purchases?|amount\s+out)$", re.IGNORECASE)),
    ("credit", re.compile(r"^(deposits?|credits?|money\s+in|paid\s+in|additions|deposits?\s*/\s*credits?|credits?\s*/\s*deposits?|amount\s+in|deposits?\s+and\s+(other\s+)?credits?)$", re.IGNORECASE)),
    ("amount", re.compile(r"^(\$\s*amount|amount(\s*\(?\$?\)?)?|amounts?)$", re.IGNORECASE)),
    ("desc", re.compile(r"^(description|details?|payee|merchant|narrative|particulars|memo|transaction\s+(details?|description)|merchant\s+name\s+or\s+transaction\s+description|activity|transactions?)$", re.IGNORECASE)),
    ("skip", re.compile(r"^(daily\s+cash|cash\s*back|rewards?|points|points\s+earned|earn(ed|s)?)$", re.IGNORECASE)),
    ("ref", re.compile(r"^((check|chk|ref(erence)?|account)\s*(no\.?|number|#)?|number|no\.?)$", re.IGNORECASE)),
]
_HEADER_VOCAB = re.compile(
    r"^(date|dates|description|details?|transaction|transactions|trans\.?|post|posted|posting|amount|amounts|debits?|credits?|"
    r"withdrawals?|deposits?|balance|payee|merchant|memo|reference|ref\.?|number|no\.?|check|checks|activity|charges|"
    r"payments?|additions|subtractions|\$|\(\$\)|of|and|or|other|daily|running|ending|money|in|out|paid|type|category|"
    r"name|or|/|-|account|txn|on|#|daily|cash|cashback|back|rewards?|points|earned?)$",
    re.IGNORECASE,
)


@dataclass
class Col:
    role: str
    x0: float
    x1: float

    @property
    def cx(self) -> float:
        return (self.x0 + self.x1) / 2


def _header_columns(toks_words: List[Tok], is_card: bool) -> List[Col]:
    """Columns named by one line of header words; longest phrase wins at each position."""
    cols: List[Col] = []
    words = toks_words
    i = 0
    while i < len(words):
        matched = None
        for n in (4, 3, 2, 1):
            if i + n > len(words):
                continue
            phrase = " ".join(w.text for w in words[i:i + n])
            for role, rx in _HEADER_PHRASES:
                if rx.match(phrase.strip()):
                    matched = (role, n)
                    break
            if matched:
                break
        if matched:
            role, n = matched
            if role == "debit" and False:
                pass
            cols.append(Col(role, words[i].x0, words[i + n - 1].x1))
            i += n
        else:
            i += 1
    # "Payments" heads a money-IN column on a card and a money-OUT column on a bank statement
    for j, w in enumerate(words):
        if re.match(r"^payments?$", w.text, re.IGNORECASE) and not any(c.x0 <= w.x0 <= c.x1 for c in cols):
            cols.append(Col("credit" if is_card else "debit", w.x0, w.x1))
    cols.sort(key=lambda c: c.x0)
    return cols


def _is_header_line(toks: List[Tok], is_card: bool) -> Optional[List[Col]]:
    if not toks or any(t.kind in ("money", "date") for t in toks):
        return None
    words = [t for t in toks]
    if len(words) > 16:
        return None
    vocab_hits = sum(1 for t in words if _HEADER_VOCAB.match(t.text))
    if vocab_hits / len(words) < 0.6:
        return None
    cols = _header_columns(words, is_card)
    roles = {c.role for c in cols}
    informative = roles & {"date", "post", "desc", "amount", "debit", "credit", "balance"}
    if len(informative) < 2:
        return None
    return cols


def _merge_header(prev: List[Col], new: List[Col]) -> List[Col]:
    merged = list(prev)
    for c in new:
        hit = next((p for p in merged if min(p.x1, c.x1) - max(p.x0, c.x0) > 0 or abs(p.cx - c.cx) < 20), None)
        if hit is None:
            merged.append(c)
        else:
            if "post" in (hit.role, c.role) and "date" in (hit.role, c.role):
                hit.role = "post"
            elif c.role not in ("date",):
                hit.role = c.role
            hit.x0, hit.x1 = min(hit.x0, c.x0), max(hit.x1, c.x1)
    merged.sort(key=lambda c: c.x0)
    return merged


# --------------------------------------------------------------------------------------------------------------------
# Section headings
# --------------------------------------------------------------------------------------------------------------------

_IGNORE_HEADING = re.compile(
    r"daily\s+(ending\s+)?balance|balance\s+summary|account\s+summary|activity\s+summary|summary\s+of\s+account|interest\s+charge\s+calc|"
    r"interest\s+charges?\s+calculation|rewards?|points|cash\s*back\s+(earned|summary)|year[\s-]*to[\s-]*date|\bytd\b|important|"
    r"notices?|messages?|disclosures?|how\s+to|annual\s+percentage|fee\s+schedule|customer\s+service|contact\s+us|payment\s+information|"
    r"minimum\s+payment|late\s+payment|check\s+images?|overdraft|information\s+about|your\s+account\s+messages|terms|"
    r"balance\s+computation|payment\s+coupon|billing\s+rights|statement\s+closing",
    re.IGNORECASE,
)
_CREDIT_WORDS = re.compile(r"\b(deposits?|credits?|additions?|refunds?|interest\s+(paid|earned|payment))\b", re.IGNORECASE)
_DEBIT_WORDS = re.compile(r"\b(withdrawals?|debits?|purchases?|charges?|fees?|checks?|cash\s+advances?|atm|subtractions|payments?\s+made)\b", re.IGNORECASE)
_NEUTRAL_WORDS = re.compile(r"\b(transactions?|activity|detail|details|history|statement\s+detail|posted)\b", re.IGNORECASE)


def _classify_heading(text: str, is_card: bool) -> Optional[str]:
    """'credit' | 'debit' | 'neutral' | 'ignore' | None (not a heading we know)."""
    # "JORDAN SAMPLE #1234: Payments, Credits and Adjustments": the section is what follows the colon
    m = re.search(r"#\d{2,}\s*:\s*(.+)$", text)
    if m:
        text = m.group(1)
    t = text.strip(" :-–—")
    if not t or len(t.split()) > 10 or re.search(r"\d", t.replace("2nd", "")):
        return None
    if _IGNORE_HEADING.search(t) and not re.search(r"\b(deposits?|withdrawals?|transactions?|purchases?)\b", t, re.IGNORECASE):
        return "ignore"
    pays = re.search(r"\bpayments?\b", t, re.IGNORECASE)
    credit = bool(_CREDIT_WORDS.search(t)) or bool(pays and is_card)
    debit = bool(_DEBIT_WORDS.search(t)) or bool(pays and not is_card)
    if credit and debit:
        # "Payments, Credits and Adjustments" is credits; "Purchases and Adjustments" is debits; "Deposits and Withdrawals" is both
        if re.search(r"\b(deposits?|credits?)\b", t, re.IGNORECASE) and re.search(r"\b(withdrawals?|debits?|purchases?)\b", t, re.IGNORECASE):
            return "neutral"
        return "credit" if re.search(r"\b(credits?|deposits?)\b", t, re.IGNORECASE) else "debit"
    if credit:
        return "credit"
    if debit:
        return "debit"
    if _NEUTRAL_WORDS.search(t):
        return "neutral"
    return None


# --------------------------------------------------------------------------------------------------------------------
# Row classification helpers
# --------------------------------------------------------------------------------------------------------------------

_ANCHOR_LABEL = re.compile(
    r"^\W*(beginning|opening|starting|previous|prior|new|ending|closing|final|statement)\s+(statement\s+)?(ledger\s+)?balance\b|"
    r"^\W*balance\s+(on|as\s+of|at|forward|brought|carried)\b|^\W*(daily|average)\b.*balance|^\W*(total|subtotal|sub-total)\b|"
    r"^\W*(available|ledger)\s+balance|^\W*ending\s+daily|^\W*balance\W*$",
    re.IGNORECASE,
)
_NOT_CONTINUATION = re.compile(
    r"continued|statement\s+(period|date)|account\s+(number|ending|summary)|customer\s+service|www\.|\.com\b|call\s+\d|p\.?o\.?\s+box|"
    r"member\s+fdic|equal\s+housing|^\W*page\b|minimum\s+payment|payment\s+due|^\W*(total|subtotal)\b|^\*+",
    re.IGNORECASE,
)
_REF_NUMBER = re.compile(r"^\d{1,7}\*?$")


@dataclass
class Draft:
    page: int
    top: float
    bottom: float
    date: Optional[Tok] = None
    post: Optional[Tok] = None
    texts: List[Tok] = field(default_factory=list)
    money: List[Tok] = field(default_factory=list)
    cols: Optional[List[Col]] = None
    section: Optional[str] = None
    inherited: bool = False
    desc_x0: float = 0.0
    extra_lines: int = 0
    ref_only: Optional[str] = None


@dataclass
class Row:
    date: Optional[date]
    post: Optional[date]
    description: str
    value: float  # magnitude
    direction: int  # +1 money in, -1 money out, 0 unknown
    source: str  # how the direction was decided: col | section | marker | printed | chain | default
    printed_negative: bool
    balance: Optional[float]
    page: int
    inherited: bool = False
    synthesized: bool = False

    @property
    def amount(self) -> float:
        return round(self.value * (self.direction or 0), 2)


_BROKERAGE_HINTS = [
    "market value", "quantity", "cusip", "cost basis", "unrealized", "you bought", "you sold", "holdings",
    "estimated annual income", "securities bought", "securities sold", "price per share", "ex-dividend",
]


def looks_like_brokerage(lines: List[Line]) -> bool:
    low = "\n".join(ln.text for ln in lines).lower()
    return sum(1 for h in _BROKERAGE_HINTS if h in low) >= 4


@dataclass
class EngineResult:
    brokerage: bool
    rows: List[Row]
    summary: Summary
    skipped: List[str]
    in_table_found: bool
    dmy: bool
    used_chain: bool = False


def _leading_ref(toks: List[Tok], k: int, last_end: int) -> int:
    """A check number printed just before the date ("5254 04/08 21.33") belongs to that row."""
    if k > 0 and k - 1 >= last_end and toks[k - 1].kind == "text" and _REF_NUMBER.match(toks[k - 1].text):
        return k - 1
    return k


def _segments(toks: List[Tok]) -> List[Tuple[int, int]]:
    starts: List[int] = []
    prev_date = -2
    last_end = 0
    for k, t in enumerate(toks):
        if t.kind != "date":
            continue
        if k == prev_date + 1:  # a post date right after the transaction date
            prev_date = k
            continue
        prev_date = k
        s = _leading_ref(toks, k, max(last_end, (starts[-1] + 1) if starts else 0))
        # the previous segment ends at the last money token before this one
        starts.append(s)
        last_end = k
    if not starts:
        return []
    segs = []
    for n, s in enumerate(starts):
        e = starts[n + 1] if n + 1 < len(starts) else len(toks)
        segs.append((s, e))
    return segs


def _merge_moneyless(toks: List[Tok], segs: List[Tuple[int, int]]) -> List[Tuple[int, int]]:
    """Dates inside a description split the row into pieces with no amount; fold those back into the piece before."""
    if len(segs) < 2:
        return segs
    out: List[Tuple[int, int]] = []
    for s, e in segs:
        has_money = any(t.kind == "money" for t in toks[s:e])
        if out and not has_money:
            ps, _ = out[-1]
            out[-1] = (ps, e)
        elif out and not any(t.kind == "money" for t in toks[out[-1][0]:out[-1][1]]):
            out[-1] = (out[-1][0], e)
        else:
            out.append((s, e))
    return out


def _nearest_col(tok: Tok, cols: List[Col]) -> Optional[Col]:
    best, best_d = None, None
    for c in cols:
        if c.role not in ("debit", "credit", "amount", "balance", "skip"):
            continue
        d = min(abs(tok.x1 - c.x1), abs(tok.cx - c.cx), abs(tok.x0 - c.x0))
        if best_d is None or d < best_d:
            best, best_d = c, d
    if best is None:
        return None
    width = best.x1 - best.x0
    return best if best_d <= max(48.0, width * 1.2) else None


def _decide(d: Draft, is_card: bool) -> Optional[Row]:
    """Turn an assembled draft into a Row: choose the amount token, the direction, and the description."""
    money = d.money
    if not money:
        return None
    cols = d.cols or []
    balance_tok: Optional[Tok] = None
    amount_tok: Optional[Tok] = None
    role: Optional[str] = None

    if cols:
        assigned = [(t, _nearest_col(t, cols)) for t in money]
        assigned = [(t, c) for t, c in assigned if c is None or c.role != "skip"]
        money = [t for t, _ in assigned]
        if not money:
            return None
        for t, c in assigned:
            if c is None:
                continue
            if c.role == "balance":
                balance_tok = t
            elif role is None or c.role in ("debit", "credit") and role == "amount":
                amount_tok, role = t, c.role
        if amount_tok is None:
            rest = [t for t, c in assigned if c is None or c.role != "balance"]
            amount_tok = rest[0] if rest else None
    if amount_tok is None:
        # no usable column: first amount is the transaction; a trailing second one is a running balance
        amount_tok = money[0]
        if len(money) >= 2:
            balance_tok = money[-1]
    if balance_tok is amount_tok:
        balance_tok = None

    printed_neg = amount_tok.negative
    direction, source = 0, "default"
    if role == "debit":
        direction, source = -1, "col"
    elif role == "credit":
        direction, source = +1, "col"
    elif amount_tok.marker == "CR":
        direction, source = +1, "marker"
    elif amount_tok.marker == "DR":
        direction, source = -1, "marker"
    elif d.section == "credit":
        direction, source = +1, "section"
    elif d.section == "debit":
        direction, source = -1, "section"
    else:
        # printed sign: a card prints charges positive and credits negative; a bank prints deposits positive
        if is_card:
            direction, source = (+1 if printed_neg else -1), "printed"
        else:
            direction, source = (-1 if printed_neg else +1), "printed"

    # description: text between the dates and the amounts, minus reference-number columns
    parts: List[str] = []
    for t in d.texts:
        c = None
        if cols:
            near = [x for x in cols if x.x0 - 3 <= t.cx <= x.x1 + 3]
            c = near[0] if near else None
        if c is not None and c.role == "skip":
            continue
        if c is not None and c.role == "ref" and _REF_NUMBER.match(t.text):
            d.ref_only = d.ref_only or t.text
            continue
        parts.append(t.text)
    desc = re.sub(r"\s+", " ", " ".join(parts)).strip(" -–—*")
    if not desc and d.ref_only:
        desc = f"Check {d.ref_only}"
    elif re.fullmatch(r"\d{1,7}", desc or ""):
        desc = f"Check {desc}"

    bal = None
    if balance_tok is not None:
        bal = -balance_tok.value if balance_tok.negative else balance_tok.value
    return Row(
        date=None, post=None, description=desc, value=amount_tok.value, direction=direction, source=source,
        printed_negative=printed_neg, balance=bal, page=d.page, inherited=d.inherited,
    )


# --------------------------------------------------------------------------------------------------------------------
# The walk
# --------------------------------------------------------------------------------------------------------------------

def _walk(lines: List[Line], token_lines: List[List[Tok]], is_card: bool, force_open: bool):
    drafts: List[Tuple[Draft, Optional[Tok], Optional[Tok]]] = []
    skipped: List[str] = []
    in_table = force_open
    saw_table = False
    cols: Optional[List[Col]] = None
    section: Optional[str] = None
    pending: Optional[Draft] = None  # the most recent draft, for wrapped descriptions
    last_header_line: Optional[Line] = None
    last_complete: Optional[Draft] = None

    def close(d: Optional[Draft]):
        if d is not None and d.money:
            drafts.append((d, d.date, d.post))
        elif d is not None and d.date is not None:
            skipped.append(" ".join(t.text for t in ([d.date] + d.texts))[:90])

    for ln, toks in zip(lines, token_lines):
        text = ln.text
        # ---- column header
        hdr = _is_header_line(toks, is_card)
        if hdr is not None:
            if last_header_line is not None and ln.page == last_header_line.page and ln.top - last_header_line.bottom < 1.8 * ln.height and cols:
                cols = _merge_header(cols, hdr)
            else:
                cols = hdr
            last_header_line = ln
            close(pending)
            pending = None
            in_table = True
            saw_table = True
            continue
        last_header_line = last_header_line if (last_header_line is not None and ln.page == last_header_line.page and ln.top - last_header_line.bottom < 2.2 * ln.height) else None

        has_money = any(t.kind == "money" for t in toks)
        has_date = any(t.kind == "date" for t in toks)

        # ---- section heading (text only, starting at the left margin, not a wrapped description)
        if not has_money and not has_date:
            left = cols[0].x0 if cols else None
            adjacent = pending is not None and pending.page == ln.page and ln.top - pending.bottom <= max(4.0, 0.8 * ln.height)
            at_margin = left is None or toks[0].x0 <= left + 6
            if (not adjacent or at_margin and toks[0].x0 < (pending.desc_x0 if pending else 1e9) - 8):
                kind = _classify_heading(text, is_card)
                if kind is not None:
                    close(pending)
                    pending = None
                    if kind == "ignore":
                        in_table = force_open
                        section = None
                        cols = None if not force_open else cols
                    else:
                        in_table = True
                        saw_table = True
                        section = None if kind == "neutral" else kind
                    continue

        label_toks = []
        for t in toks:
            if t.kind in ("money", "date"):
                break
            label_toks.append(t.text)
        label = " ".join(label_toks)

        # ---- totals and balance rows end the current transaction and are not transactions
        if has_money and not has_date and (_ANCHOR_LABEL.search(label) or OPEN_RE.search(label) or CLOSE_RE.search(label)):
            close(pending)
            pending = None
            continue
        if has_money and has_date and (_ANCHOR_LABEL.search(re.sub(r"^\W*\d[\d/\-. ]*", "", label) or label) or OPEN_RE.search(label) or CLOSE_RE.search(label)):
            close(pending)
            pending = None
            continue
        if has_money and not has_date and label and re.match(r"^\W*total\b", label, re.IGNORECASE):
            close(pending)
            pending = None
            continue

        if not in_table:
            continue

        # ---- a transaction row (or several side by side)
        segs = _segments(toks) if has_date else []
        segs = _merge_moneyless(toks, segs)
        if segs and cols and segs[0][0] > 1 and len(segs) == 1:
            # the date is not first: fine when the header says the date column is out here ("Activity  Date  Amount  Balance")
            dcol = next((c for c in cols if c.role == "date"), None)
            if dcol is not None and abs(toks[segs[0][0]].x0 - dcol.x0) < 40 and any(c.role == "desc" and c.x0 < dcol.x0 for c in cols):
                segs = [(0, len(toks))]
        if segs and (segs[0][0] <= 1 or len(segs) > 1 or segs[0] == (0, len(toks))):
            close(pending)
            pending = None
            for s, e in segs:
                seg = toks[s:e]
                first_date_seen = False
                fixed = []
                for t in seg:
                    # a date printed inside the description ("ATM Withdrawal - 04/16 Mach ID") is text, not a second transaction
                    if t.kind == "date":
                        adjacent_pair = bool(fixed) and fixed[-1].kind == "date" and sum(1 for x in fixed if x.kind == "date") < 2
                        if not first_date_seen or adjacent_pair:
                            first_date_seen = True
                            fixed.append(t)
                        else:
                            fixed.append(Tok("text", t.text, t.x0, t.x1))
                    else:
                        fixed.append(t)
                seg = fixed
                d = Draft(page=ln.page, top=ln.top, bottom=ln.bottom, cols=cols, section=section)
                dates = [t for t in seg if t.kind == "date"]
                d.date = dates[0]
                d.post = dates[1] if len(dates) > 1 else None
                if cols and d.post is not None:
                    roles = [(_role_at(cols, t), t) for t in dates]
                    by_role = {r: t for r, t in roles if r in ("date", "post")}
                    if "date" in by_role and "post" in by_role:
                        d.date, d.post = by_role["date"], by_role["post"]
                    elif len(dates) > 1 and roles[0][0] == "post":
                        d.date, d.post = dates[1], dates[0]
                d.texts = [t for t in seg if t.kind == "text"]
                d.money = [t for t in seg if t.kind == "money"]
                d.desc_x0 = d.texts[0].x0 if d.texts else 0.0
                if d.money:
                    last_complete = d
                pending = d
                # a one-sided check table puts every transaction on its own row; keep each as its own draft
                if len(segs) > 1:
                    close(d)
                    pending = None
            continue

        # ---- an amount with no date: completes a transaction that was waiting for it, or repeats the date above
        if has_money and not has_date:
            money = [t for t in toks if t.kind == "money"]
            texts = [t for t in toks if t.kind == "text"]
            if pending is not None and not pending.money and pending.page == ln.page:
                pending.texts.extend(texts)
                pending.money = money
                pending.bottom = ln.bottom
                last_complete = pending
                close(pending)
                pending = None
                continue
            if cols and any(c.role in ("date", "post") for c in cols) and last_complete is not None and texts and label:
                datecol = next(c for c in cols if c.role in ("date", "post"))
                if toks[0].x0 > datecol.x1 - 4 and not _NOT_CONTINUATION.search(label):
                    close(pending)
                    d = Draft(page=ln.page, top=ln.top, bottom=ln.bottom, cols=cols, section=section, inherited=True)
                    d.date, d.post = last_complete.date, None
                    d.texts, d.money = texts, money
                    d.desc_x0 = texts[0].x0
                    last_complete = d
                    pending = d
                    continue
            if label and saw_table:
                skipped.append(text[:90])
            continue

        # ---- text only: the wrapped end of the previous description, if it is right underneath it
        if not has_money and not has_date and pending is not None:
            adjacent = pending.page == ln.page and ln.top - pending.bottom <= max(4.0, 0.8 * ln.height)
            aligned = not pending.desc_x0 or toks[0].x0 >= pending.desc_x0 - 12
            if adjacent and aligned and not _NOT_CONTINUATION.search(text) and pending.extra_lines < 3 and len(text) <= 70:
                pending.texts.extend(t for t in toks if t.kind == "text")
                pending.bottom = ln.bottom
                pending.extra_lines += 1
                continue
            close(pending)
            pending = None
            continue

        if has_date and not segs and saw_table:
            skipped.append(text[:90])

    close(pending)
    return drafts, skipped, saw_table


def _role_at(cols: List[Col], t: Tok) -> Optional[str]:
    best, best_d = None, None
    for c in cols:
        if c.role not in ("date", "post"):
            continue
        d = min(abs(t.x0 - c.x0), abs(t.cx - c.cx))
        if best_d is None or d < best_d:
            best, best_d = c, d
    return best.role if best is not None and best_d is not None and best_d < 40 else None


# --------------------------------------------------------------------------------------------------------------------
# Public entry point
# --------------------------------------------------------------------------------------------------------------------

def run(content: bytes, is_card: bool, today: date) -> EngineResult:
    return run_lines(read_lines(content), is_card, today)


def run_lines(lines: List[Line], is_card: bool, today: date) -> EngineResult:
    if looks_like_brokerage(lines):
        return EngineResult(brokerage=True, rows=[], summary=Summary(), skipped=[], in_table_found=False, dmy=False)
    eu = looks_decimal_comma(lines)
    token_lines = [tokenize(ln, eu) for ln in lines]
    dmy, _ = detect_locale(token_lines)
    summary = summarize(lines, token_lines, dmy)

    drafts, skipped, saw_table = _walk(lines, token_lines, is_card, force_open=False)
    in_table_found = saw_table
    if not drafts:
        drafts, skipped, _ = _walk(lines, token_lines, is_card, force_open=True)

    rows: List[Row] = []
    for d, dtok, ptok in drafts:
        row = _decide(d, is_card)
        if row is None or row.value == 0 or not row.description or _STATEMENT_BOILERPLATE_RE.search(row.description):
            continue
        row.date = resolve_yearless(dtok.date, dmy, summary.period, today) if dtok is not None else None
        row.post = resolve_yearless(ptok.date, dmy, summary.period, today) if ptok is not None else None
        if row.date is None:
            continue
        rows.append(row)

    used_chain = _apply_running_balance(rows, summary, is_card)
    return EngineResult(brokerage=False, rows=rows, summary=summary, skipped=skipped, in_table_found=in_table_found, dmy=dmy, used_chain=used_chain)


def _apply_running_balance(rows: List[Row], summary: Summary, is_card: bool) -> bool:
    """A running-balance column is the ground truth for direction: after = before + amount. Use it to fill in unknown
    directions and to correct a sign that disagrees, but only once most of the chain holds, so one odd row can't
    rewrite the rest."""
    with_bal = [r for r in rows if r.balance is not None]
    if len(with_bal) < 2 or is_card:
        return False
    prev: Optional[float] = summary.opening
    checks: List[Tuple[Row, int]] = []
    holds = tried = 0
    for r in rows:
        if r.balance is None:
            prev = None
            continue
        if prev is not None:
            tried += 1
            delta = round(r.balance - prev, 2)
            if abs(abs(delta) - r.value) < 0.006 and r.value > 0:
                holds += 1
                checks.append((r, 1 if delta > 0 else -1))
        prev = r.balance
    if tried < 2 or holds / tried < 0.8:
        return False
    for r, implied in checks:
        if r.direction != implied:
            r.direction, r.source = implied, "chain"
    return True
