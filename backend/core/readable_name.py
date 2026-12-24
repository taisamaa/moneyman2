"""Readable transaction names (v0.13.0).

A bank describes `WHOLEFDS MKT #10289 SEATTLE WA` or `SQ *BLUE BOTTLE COFFEE 8005551234`. This module turns that into
something a person reads, in two steps that never lose the bank's own text (it is kept as `original_description`):

1. `plaid_display(t)`: the name Plaid itself worked out (`merchant_name`, else a confident merchant counterparty). Plaid's
   own docs call the older `name` field "legacy ... not actively maintained", so it is the fallback, not the first choice.
2. `tidy(raw)`: local clean-up for everything else (CSV/PDF/OFX imports, old history, Plaid lines with no merchant):
   strip bank boilerplate and processor prefixes, store numbers, reference numbers and phone numbers, then fix SHOUTING
   capitals. A short list of unambiguous aliases covers the descriptors people see most. It is deliberately NOT a
   merchant database: anything it does not recognise is only cleaned, never guessed at.

Pure functions, no database. Classification, categorizing and trip detection keep reading the bank's own wording; only
what is SHOWN changes.
"""
import re
from typing import Any, Mapping, Optional

# Counterparty types that name who was paid. A payment app or a bank is not the merchant ("Zelle" says nothing about who
# got the money), so for those the cleaned bank text is shown instead.
_MERCHANT_TYPES = {"merchant", "marketplace", "income_source"}
_CONFIDENT = {"VERY_HIGH", "HIGH"}

_MAX_LEN = 200


def plaid_display(t: Mapping[str, Any]) -> Optional[str]:
    """Plaid's own readable name for a transaction, or None when it has nothing we trust.

    `merchant_name` is Plaid's enriched, human-readable merchant (null for checks, transfers and the like). Failing that, the
    first counterparty that is a merchant, marketplace or income source and that Plaid is at least 90% sure of."""
    merchant = (t.get("merchant_name") or "").strip()
    if merchant:
        return merchant[:_MAX_LEN]
    for c in t.get("counterparties") or []:
        name = (c.get("name") or "").strip()
        if name and _plain(c.get("type")) in _MERCHANT_TYPES and _plain(c.get("confidence_level")) in _CONFIDENT:
            return name[:_MAX_LEN]
    return None


def _plain(value: Any) -> Any:
    """A counterparty's `type` arrives from the real Plaid SDK as a `CounterpartyType` object, which is neither hashable (so
    `in {...}` raises TypeError and stops the whole sync) nor equal to its own string. Its `.value` is the plain string; plain
    strings (tests, other callers) pass through unchanged."""
    return getattr(value, "value", value)


# ── aliases: unambiguous, most-seen descriptors only ─────────────────────────────────────────────────────────────────

# Matched at the START of the cleaned text, first hit wins, so the more specific entry comes first.
_ALIASES = [
    (r"^wholefds|^whole\s?foods", "Whole Foods"),
    (r"^trader\s?joe", "Trader Joe's"),
    (r"^costco\s+gas", "Costco Gas"),
    (r"^costco", "Costco"),
    (r"^amazon\s+prime|^amzn\s+prime|^prime\s+video", "Amazon Prime"),
    (r"^amzn\s+mktp|^amazon\s+mktp|^amazon\s+marketplace|^amazon\.com|^amzn\.com|^amazon\b(?!\s+web)", "Amazon"),
    (r"^wm\s+supercenter|^wal-?mart", "Walmart"),
    (r"^target\b", "Target"),
    (r"^mcdonald", "McDonald's"),
    (r"^starbucks", "Starbucks"),
    (r"^uber\s*\*?\s*eats", "Uber Eats"),
    (r"^uber\b", "Uber"),
    (r"^lyft\b", "Lyft"),
    (r"^netflix", "Netflix"),
    (r"^spotify", "Spotify"),
    (r"^hulu", "Hulu"),
    (r"^apple\.com/bill|^apple\.com", "Apple"),
    (r"^the\s+home\s+depot|^home\s+depot", "Home Depot"),
    (r"^cvs\b", "CVS"),
]
_ALIASES = [(re.compile(p, re.IGNORECASE), name) for p, name in _ALIASES]

# ── wrappers a bank puts around the merchant ─────────────────────────────────────────────────────────────────────────

_WRAPPERS = [
    re.compile(r"^purchase\s+authori[sz]ed\s+on\s+\d{1,2}/\d{1,2}(?:/\d{2,4})?\s+", re.IGNORECASE),
    re.compile(r"^(?:checkcard|check\s+card|debit\s+card\s+purchase|debit\s+purchase|pos\s+purchase|pos\s+debit|"
               r"visa\s+purchase|recurring\s+payment|recurring\s+pmt|online\s+payment|web\s+pmt|card\s+purchase)\b"
               r"[\s\-:]*(?:\d{4}\s+)?", re.IGNORECASE),
    # processor prefixes: "SQ *SHOP", "TST* CAFE", "PAYPAL *NAME", "PP*NAME", "PY *NAME"
    re.compile(r"^(?:sq|tst|pp|py|paypal)\s?\*\s*", re.IGNORECASE),
]
_TRAILING = [
    re.compile(r"\s+\d{3}[-. ]\d{3}[-. ]\d{4}$"),          # 800-555-1234
    re.compile(r"\s+\d{10,}$"),                              # 8005551234, long reference numbers
    re.compile(r"\s+(?:x{2,}|\*{2,})\d{2,4}$", re.IGNORECASE),  # card tail: XXXX1234
    re.compile(r"\s+#\s?\d+$"),                              # store number: #10289
    re.compile(r"\s+[A-Z]?\d{4,}$"),                         # store/terminal number: 00012345, F12345
]
_INLINE_STORE_NO = re.compile(r"\s*#\s?\d+\b")
# aliases only fire on text that still looks like bank output (SHOUTING or carrying a code), so an already-readable
# "Whole Foods Market" is not shortened
_BANKISH = re.compile(r"[*#\d]|\.com\b", re.IGNORECASE)
_STATES = set("AL AK AZ AR CA CO CT DE FL GA HI ID IL IN IA KS KY LA ME MD MA MI MN MS MO MT NE NV NH NJ NM NY NC ND OH OK OR PA RI SC SD TN TX UT VT VA WA WV WI WY DC".split())
_NO_STRIP_BEFORE = re.compile(r"\b(?:check|chk|cheque)$", re.IGNORECASE)  # "CHECK 1234": the number is the point

_ACRONYMS = {
    "ATM", "CVS", "USPS", "UPS", "IRS", "DMV", "HBO", "BP", "KFC", "LLC", "INC", "USA", "US", "PNC", "HSA", "IRA", "ACH",
    "TD", "BMW", "IKEA", "AT&T", "H&M", "PG&E", "M&T", "AARP", "GEICO", "USAA", "AMC", "CNN", "ESPN", "NYC", "LA", "UK",
}
_SMALL_WORDS = {"and", "of", "the", "at", "for", "in", "on", "to", "a", "an"}
_WORD = re.compile(r"[A-Za-z][A-Za-z'&]*")


def _is_shouting(s: str) -> bool:
    letters = [c for c in s if c.isalpha()]
    return len(letters) >= 3 and sum(1 for c in letters if c.isupper()) / len(letters) >= 0.7


def _title(s: str) -> str:
    """ALL CAPS to Title Case, keeping known acronyms, and leaving small joining words lower-case."""
    first = [True]
    last_start = max((m.start() for m in _WORD.finditer(s)), default=-1)

    def fix(m: "re.Match[str]") -> str:
        w = m.group(0)
        up = w.upper()
        was_first, first[0] = first[0], False
        if up in _ACRONYMS or (m.start() == last_start and len(w) == 2 and up in _STATES and m.start() > 0):
            return up
        lw = w.lower()
        if not was_first and m.start() != last_start and lw in _SMALL_WORDS:
            return lw
        return lw[:1].upper() + lw[1:]

    out = _WORD.sub(fix, s)
    # ".COM" and friends read better in lower case: "Hulu.com"
    return re.sub(r"\.(?:com|net|org|io)\b", lambda m: m.group(0).lower(), out, flags=re.IGNORECASE)


_STORE_TOKEN = re.compile(r"^[A-Za-z]?\d{4,}$")


def _drop_store_number_before_location(s: str) -> str:
    """"SHELL OIL 57444 SEATTLE WA": a store number sitting just before a trailing "CITY ST" is not part of the name. Only
    when the text ends in a US state code, and only a number within the last three words before it."""
    tokens = s.split(" ")
    if len(tokens) < 4 or tokens[-1].upper() not in _STATES:
        return s
    for i in range(len(tokens) - 2, max(len(tokens) - 5, 0), -1):  # never the first word
        if _STORE_TOKEN.match(tokens[i]):
            del tokens[i]
            break
    return " ".join(tokens)


def tidy(raw: Optional[str], city: Optional[str] = None, region: Optional[str] = None) -> str:
    """A readable version of a bank's description. Never empty: if cleaning leaves nothing, the collapsed text comes back.
    `city`/`region` (Plaid supplies them) let a trailing "SEATTLE WA" be removed with certainty instead of by guesswork."""
    collapsed = re.sub(r"\s+", " ", "".join(ch for ch in (raw or "") if ch.isprintable())).strip()
    if not collapsed:
        return ""
    s = collapsed
    for _ in range(3):  # a bank may stack wrappers: "PURCHASE AUTHORIZED ON 11/27 SQ *CAFE"
        before = s
        for w in _WRAPPERS:
            s = w.sub("", s, count=1).strip()
        if s == before:
            break
    if _is_shouting(s) or _BANKISH.search(s):
        for pattern, name in _ALIASES:
            if pattern.search(s):
                return name
    if city:
        tail = re.escape(city.strip())
        if region:
            tail += r"(?:\s+" + re.escape(region.strip()) + r")?"
        s = re.sub(r"\s+" + tail + r"$", "", s, flags=re.IGNORECASE).strip()
    s = _INLINE_STORE_NO.sub(lambda m: m.group(0) if _NO_STRIP_BEFORE.search(s[: m.start()]) else "", s).strip()
    for _ in range(3):  # "... #123 9876543210": peel more than one trailing reference
        before = s
        for p in _TRAILING:
            m = p.search(s)
            if m and not _NO_STRIP_BEFORE.search(s[: m.start()]):
                s = s[: m.start()].strip()
        if s == before:
            break
    s = _drop_store_number_before_location(s)
    s = s.strip(" -*,.;:")
    if len(s) < 2:
        return collapsed[:_MAX_LEN]
    if _is_shouting(s):
        s = _title(s)
    return s[:_MAX_LEN]
