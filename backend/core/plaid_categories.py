"""Plaid's own transaction categories -> the user's categories.

Two ways a Plaid category finds a home, tried in this order (see
core.categorize):
  1. The user's OWN mapping (models.plaid_category_map) — they say, once per
     Plaid category, which of their categories it goes in. This is what makes
     it work for people who named their categories their own way.
  2. The built-in defaults below, which only apply when the user still has a
     category with the starter NAME (Groceries, Eating Out, Gas…).

Plaid enriches every transaction with a `personal_finance_category`
(`primary`, e.g. FOOD_AND_DRINK, and `detailed`, e.g. FOOD_AND_DRINK_GROCERIES).
That is far better coverage than the handful of seeded merchant rules, so it's
used as a tier BETWEEN the rules and the MCC fallback in core.categorize:

    user/starter merchant rules  ->  Plaid category (this file)  ->  MCC  ->  uncategorized

Rules always win (a correction the user makes is a rule), and a category is
only assigned when it maps CONFIDENTLY to one of the app's own categories —
Plaid categories with no good equivalent (rides, parking, bank fees…) are left
Uncategorized on purpose rather than filed under a plausible-but-wrong one, in
keeping with core.categorize's "never guess" stance. Categories are looked up
by NAME per user, so if a user renamed or deleted one, nothing is assigned.
"""
from typing import Optional

# detailed code -> app category name. Checked before the primary fallback.
_DETAILED = {
    "FOOD_AND_DRINK_GROCERIES": "Groceries",
    "TRANSPORTATION_GAS": "Gas",
    "GENERAL_SERVICES_INSURANCE": "Bills & Utilities",
    "ENTERTAINMENT_TV_AND_MOVIES": "Subscriptions",
    "ENTERTAINMENT_MUSIC_AND_AUDIO": "Subscriptions",
    "RENT_AND_UTILITIES_RENT": "Bills & Utilities",
    "INCOME_WAGES": "Paycheck",
    "INCOME_DIVIDENDS": "Interest & Dividends",
    "INCOME_INTEREST_EARNED": "Interest & Dividends",
    "INCOME_OTHER_INCOME": "Other Income",
    "INCOME_RETIREMENT_PENSION": "Other Income",
}

# primary code -> app category name (whole-family fallback).
_PRIMARY = {
    "FOOD_AND_DRINK": "Eating Out",
    "ENTERTAINMENT": "Entertainment",
    "TRAVEL": "Travel",
    "RENT_AND_UTILITIES": "Bills & Utilities",
    "MEDICAL": "Health",
    "GENERAL_MERCHANDISE": "Shopping",
    "HOME_IMPROVEMENT": "Shopping",
}


# Friendly names to SUGGEST when offering to create a category for a Plaid
# category that has no built-in default — suggestions only, never applied
# automatically.
_SUGGESTED_PRIMARY = {
    "TRANSPORTATION": "Transportation",
    "PERSONAL_CARE": "Personal Care",
    "GENERAL_SERVICES": "Services",
    "BANK_FEES": "Bank Fees",
    "GOVERNMENT_AND_NON_PROFIT": "Government & Donations",
    "HOME_IMPROVEMENT": "Home",
    "LOAN_PAYMENTS": "Loan Payments",
    "INCOME": "Other Income",
}


def humanize(code: Optional[str], drop_prefix: Optional[str] = None) -> str:
    """FOOD_AND_DRINK_FAST_FOOD -> "Fast Food" (drop_prefix removes the primary
    family from the front); a lone primary FOOD_AND_DRINK -> "Food & Drink"."""
    if not code:
        return "Other"
    text = code
    if drop_prefix and text.startswith(drop_prefix + "_"):
        text = text[len(drop_prefix) + 1:]
    return text.replace("_AND_", " & ").replace("_", " ").title().replace(" & ", " & ")


def suggested_category_name(primary: Optional[str], detailed: Optional[str]) -> str:
    """A sensible name to offer for a Plaid category: the built-in default
    when there is one, else a friendly version of the Plaid name."""
    builtin = plaid_category_name(primary, detailed)
    if builtin:
        return builtin
    if primary in _SUGGESTED_PRIMARY and (not detailed or detailed == primary):
        return _SUGGESTED_PRIMARY[primary]
    return humanize(detailed or primary, drop_prefix=primary)


def plaid_category_name(primary: Optional[str], detailed: Optional[str]) -> Optional[str]:
    """The app category name for a Plaid category, or None if there isn't a
    confident match."""
    if detailed and detailed in _DETAILED:
        return _DETAILED[detailed]
    if primary and primary in _PRIMARY:
        return _PRIMARY[primary]
    return None
