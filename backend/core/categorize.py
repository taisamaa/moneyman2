"""Merchant -> category resolution: rules first, MCC fallback, else Uncategorized.

Order: user/starter merchant rules, then Plaid's own category (core/
plaid_categories.py, only for Plaid-synced transactions), then MCC.

Never guesses past what the rules/MCC data actually support — an unmatched
transaction is left with `category_id = None` ("Uncategorized" in the UI)
rather than assigned something plausible-but-wrong. Correcting a transaction
writes a new top-priority rule for that merchant (see `learn_from_correction`),
which is what makes categorization improve over time without any ML.
"""

import re
from typing import List, NamedTuple, Optional

from sqlalchemy.orm import Session

from core.scope import Scope

from models.category import CategoryModel
from models.category_rule import CategoryRuleModel
from models.plaid_category_map import PlaidCategoryMapModel
from core.plaid_categories import plaid_category_name
from services.expense_seed_service import MCC_TO_CATEGORY

# Rules a user corrects get this priority (lower = checked first), guaranteed
# to beat every seeded default rule (seeded priorities start at 10).
_USER_RULE_PRIORITY = 0


def normalize_merchant(description: str) -> str:
    """Lowercase + collapse whitespace/punctuation noise common in card
    statement merchant strings (store numbers, trailing city/state codes)."""
    s = description.lower().strip()
    s = re.sub(r"\s+", " ", s)
    s = re.sub(r"#\d+", "", s)  # store numbers like "WHOLEFDS MKT #10289"
    return s.strip()


def categorize(
    db: Session,
    description: str,
    kind: str,
    scope: Scope,
    mcc: Optional[str] = None,
    plaid_category: Optional[tuple] = None,
) -> Optional[int]:
    """`plaid_category` is Plaid's (primary, detailed) pair when the
    transaction came from a Plaid sync, else None."""
    merchant = normalize_merchant(description)

    rules = (
        db.query(CategoryRuleModel)
        .join(CategoryModel, CategoryRuleModel.category_id == CategoryModel.id)
        .filter(CategoryModel.kind == kind, CategoryRuleModel.ledger_id == scope.ledger_id)
        .order_by(CategoryRuleModel.priority.asc(), CategoryRuleModel.id.asc())
        .all()
    )
    for rule in rules:
        try:
            if re.search(rule.pattern, merchant, re.IGNORECASE):
                return rule.category_id
        except re.error:
            continue  # a malformed user-entered pattern shouldn't break categorization

    if plaid_category:
        primary, detailed = plaid_category
        # 1. The user's own mapping (detailed beats primary).
        for key in (detailed, primary):
            if not key:
                continue
            mapped = db.query(PlaidCategoryMapModel).filter(
                PlaidCategoryMapModel.ledger_id == scope.ledger_id,
                PlaidCategoryMapModel.kind == kind,
                PlaidCategoryMapModel.plaid_key == key,
            ).first()
            if mapped is not None:
                return mapped.category_id
        # 2. Built-in defaults — only if a category with the starter name exists.
        name = plaid_category_name(primary, detailed)
        if name:
            cat = db.query(CategoryModel).filter(
                CategoryModel.name == name,
                CategoryModel.kind == kind,
                CategoryModel.ledger_id == scope.ledger_id,
            ).first()
            if cat:
                return cat.id

    if kind == "expense" and mcc and mcc in MCC_TO_CATEGORY:
        category_name = MCC_TO_CATEGORY[mcc]
        cat = db.query(CategoryModel).filter(
            CategoryModel.name == category_name,
            CategoryModel.kind == "expense",
            CategoryModel.ledger_id == scope.ledger_id,
        ).first()
        if cat:
            return cat.id

    return None


# Delivery marketplaces: the text after the platform name is a DIFFERENT
# restaurant on every order ("DD *DOORDASH EGGHOLIC-", "DD *DOORDASH
# CHIPOTLEM"), but the user's intent when correcting one is "DoorDash orders
# go here". So a correction on one of these learns the whole platform, not
# the single string. Deliberately NOT done for payment processors like
# "SQ *" / "TST*" / "PAYPAL *": those front thousands of unrelated
# merchants, and generalizing them would mis-file everything.
#
# Also used by services/plaid_category_service.py's Auto-categorize screen,
# which splits a delivery platform's orders into their OWN group instead of
# lumping them in with whatever Plaid calls "restaurant" — Plaid classifies
# a DoorDash order the same as a sit-down restaurant, so without this split
# a user with separate "Doordash Food" and "Outside Food" categories has no
# way to route them differently from one screen (see decisions.md).
class MerchantFamily(NamedTuple):
    key: str            # stable id, e.g. "doordash" — used in API payloads
    regex: str          # matched against the normalized description
    like: str           # SQL LIKE prefilter (cheap pre-selection before the regex)
    label: str          # display name, e.g. "DoorDash"


DELIVERY_FAMILIES: List[MerchantFamily] = [
    MerchantFamily("doordash", r"doordash", "%doordash%", "DoorDash"),
    MerchantFamily("uber_eats", r"uber\s*\*?\s*eats", "%uber%", "Uber Eats"),
    MerchantFamily("grubhub", r"grubhub", "%grubhub%", "Grubhub"),
    MerchantFamily("postmates", r"postmates", "%postmates%", "Postmates"),
    MerchantFamily("instacart", r"instacart", "%instacart%", "Instacart"),
]
FAMILY_BY_KEY = {f.key: f for f in DELIVERY_FAMILIES}


def merchant_family(description: str) -> Optional[MerchantFamily]:
    """The delivery-platform family a description belongs to, or None for an
    ordinary merchant."""
    merchant = normalize_merchant(description)
    for family in DELIVERY_FAMILIES:
        if re.search(family.regex, merchant, re.IGNORECASE):
            return family
    return None


def learn_from_correction(db: Session, description: str, category_id: int, scope: Scope) -> None:
    """Record a user's category correction as a permanent, top-priority rule
    — for that exact merchant string, or for the whole delivery platform when
    it's one of DELIVERY_FAMILIES — so future transactions categorize
    correctly without asking again."""
    merchant = normalize_merchant(description)
    family = merchant_family(description)
    pattern = family.regex if family else re.escape(merchant)

    existing = db.query(CategoryRuleModel).filter(
        CategoryRuleModel.pattern == pattern,
        CategoryRuleModel.is_user_defined.is_(True),
        CategoryRuleModel.ledger_id == scope.ledger_id,
    ).first()
    if existing:
        existing.category_id = category_id
        existing.priority = _USER_RULE_PRIORITY
    else:
        db.add(CategoryRuleModel(
            user_id=scope.user_id,
            ledger_id=scope.ledger_id,
            pattern=pattern,
            category_id=category_id,
            priority=_USER_RULE_PRIORITY,
            is_user_defined=True,
        ))
    db.commit()
