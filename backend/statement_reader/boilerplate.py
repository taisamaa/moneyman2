"""Lines that are statement furniture (balances, limits, section titles), never a transaction."""

import re

# Statement-summary boilerplate that isn't a transaction at all, but can
# still coincidentally contain both a date-shaped token (e.g. "Available
# Credit (as of 07/24, 2026)") and a dollar-shaped one — the only two things
# parse_tabular_line actually checks for, with no awareness of *why* a line
# exists. Confirmed against a real Capital One statement: "Previous Balance
# Payments Other Credits Transac..." and "Available Credit (as of , 2026)"
# both slipped through as fake $1,036.55 / $29,096.70 "transactions". Kept
# generic (not Capital-One-specific) since every issuer's statement has this
# same kind of summary section. This is the proactive half of the fix; the
# reactive half is core.ignore_rules, for whatever this list doesn't catch.
_STATEMENT_BOILERPLATE_RE = re.compile(
    r"previous\s*balance|new\s*balance|available\s*credit|credit\s*limit|"
    r"total\s*credit\s*line|minimum\s*payment\s*due|payment\s*due\s*date|"
    r"statement\s*clos(?:ing|ure)|total\s*(?:fees|interest)\s*charged|"
    r"rewards?\s*balance|cash\s*advance\s*(?:limit|available)|"
    # Capital One repeats a "<cardholder name> #<last4>: <section title>"
    # header above each transaction table (confirmed against a real
    # statement: "JORDAN SAMPLE #1234: Payments, Credits and
    # Adjustments" and "...#1234: Transactions" both slipped through as
    # fake transactions) — generic on the "#digits: section-word" shape, not
    # tied to any specific name, so it holds for any cardholder.
    r"#\d+:\s*(?:payments|transactions|credits|adjustments)",
    re.IGNORECASE,
)
