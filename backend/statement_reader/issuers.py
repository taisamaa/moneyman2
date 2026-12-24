"""Who issued a statement. Informational only: reading a statement never depends on the answer."""

import re
from typing import Optional

# Confirmed against a real Capital One statement header: "Capital One" is a
# LOGO IMAGE on page 1, never extractable as plain text there — a plain
# "capital one" substring search over just the first page's text can
# legitimately never match. Capital One's card product names, by contrast,
# ARE printed as real text right next to the logo ("VENTURE X", "Venture X
# Card | Visa Infinite ending in 1234") and are distinctive enough to use as
# a fallback signal. (The literal brand name usually does still appear
# somewhere later in a multi-page statement — a footer/disclosure/contact
# page — which is why detect_bank is now given the WHOLE document's text,
# not just the first 40 lines; this product-name list is the fast path for
# when a short/edge-case export doesn't reach one of those pages.)
_CAPITAL_ONE_PRODUCT_NAMES_RE = re.compile(
    r"venture\s*x|venture\s*one|ventureone|quicksilver|savor\s*one|savorone|\bsavor\b|"
    r"spark\s*(cash|miles)|journey\s*student",
    re.IGNORECASE,
)


_BANKS = [
    # (key, pattern) in priority order; word boundaries matter: "purchase" contains "chase"
    ("capital_one", None),  # handled with its product-name list above
    ("chase", re.compile(r"\bchase\b|jpmorgan", re.IGNORECASE)),
    ("bank_of_america", re.compile(r"bank\s+of\s+america|bankofamerica", re.IGNORECASE)),
    ("wells_fargo", re.compile(r"wells\s*fargo", re.IGNORECASE)),
    ("citi", re.compile(r"\bciti(bank|corp|group)?\b", re.IGNORECASE)),
    ("american_express", re.compile(r"american\s+express|\bamex\b", re.IGNORECASE)),
    ("discover", re.compile(r"\bdiscover\b", re.IGNORECASE)),
    ("us_bank", re.compile(r"u\.?s\.?\s*bank", re.IGNORECASE)),
    ("pnc", re.compile(r"\bpnc\b", re.IGNORECASE)),
    ("truist", re.compile(r"\btruist\b", re.IGNORECASE)),
    ("td_bank", re.compile(r"\btd\s+bank\b", re.IGNORECASE)),
    ("ally", re.compile(r"\bally\s+(bank|financial)\b", re.IGNORECASE)),
    ("apple_card", re.compile(r"apple\s+card|goldman\s+sachs\s+bank", re.IGNORECASE)),
    ("usaa", re.compile(r"\busaa\b", re.IGNORECASE)),
    ("navy_federal", re.compile(r"navy\s+federal", re.IGNORECASE)),
    ("schwab", re.compile(r"charles\s+schwab|schwab\s+bank", re.IGNORECASE)),
    ("fidelity", re.compile(r"\bfidelity\b", re.IGNORECASE)),
    ("sofi", re.compile(r"\bsofi\b", re.IGNORECASE)),
    ("synchrony", re.compile(r"\bsynchrony\b", re.IGNORECASE)),
    ("barclays", re.compile(r"\bbarclays?\b", re.IGNORECASE)),
]


def detect_issuer(text_sample: str) -> Optional[str]:
    """Who issued the statement, for the person's information only; reading it never depends on this."""
    if re.search(r"capital\s+one", text_sample, re.IGNORECASE) or _CAPITAL_ONE_PRODUCT_NAMES_RE.search(text_sample):
        return "capital_one"
    for key, rx in _BANKS:
        if rx is not None and rx.search(text_sample):
            return key
    return None
