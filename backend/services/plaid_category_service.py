"""The "Auto-categorize" flow: let the user say, once per Plaid category, which
of THEIR categories it belongs in.

Plaid classifies every synced transaction (FOOD_AND_DRINK_RESTAURANT,
TRANSPORTATION_TAXIS_AND_RIDE_SHARES…), but users name their own categories
("Outside Food", "Doordash Food"), so the two can't be matched by name. This
service (1) lists the Plaid categories found in the user's transactions with
counts, sample merchants and a suggested destination, and (2) saves their
choices as a per-user map (models.plaid_category_map) and immediately files the
matching UNCATEGORIZED transactions. Future syncs then categorize through the
same map (core.categorize) — merchant rules, i.e. the user's own corrections,
still win over it.

Never overwrites: only transactions with no category are filled in.
"""
import re
from typing import Dict, List, Optional

from fastapi import HTTPException
from sqlalchemy import func

from core.scope import Scope
from sqlalchemy.orm import Session

from core.categorize import FAMILY_BY_KEY, merchant_family, normalize_merchant
from core.plaid_categories import humanize, suggested_category_name
from models.category import CategoryModel
from models.category_rule import CategoryRuleModel
from models.plaid_category_map import PlaidCategoryMapModel
from models.transaction import TransactionModel
from services import ledger_service

_USER_RULE_PRIORITY = 0  # matches core.categorize._USER_RULE_PRIORITY
_FAMILY_KEY_PREFIX = "family:"

# Colours offered to categories created from this flow (same swatches the app
# uses for user-created categories).
_NEW_CATEGORY_COLORS = [
    "#F59E0B", "#F97316", "#10B981", "#06B6D4", "#EC4899",
    "#8B5CF6", "#818CF8", "#14B8A6", "#EF4444", "#F43F5E",
]
_SAMPLES = 3


def _plaid_transactions(db: Session, scope: Scope):
    accessible = ledger_service.account_ids(db, scope)
    return db.query(TransactionModel).filter(
        TransactionModel.account_id.in_(accessible),
        TransactionModel.source == "plaid",
        TransactionModel.kind.in_(["expense", "income"]),
    )


def _add_sample(g: dict, t: TransactionModel) -> None:
    g["count"] += 1
    g["total_amount"] += abs(t.amount)
    if t.category_id is None:
        g["uncategorized"] += 1
    g["merchants"][t.description] = g["merchants"].get(t.description, 0) + 1


def _top_merchants(g: dict) -> List[str]:
    return [m for m, _ in sorted(g["merchants"].items(), key=lambda kv: -kv[1])[:_SAMPLES]]


def _family_rule(db: Session, scope: Scope, family) -> Optional[CategoryRuleModel]:
    return db.query(CategoryRuleModel).filter(
        CategoryRuleModel.ledger_id == scope.ledger_id,
        CategoryRuleModel.pattern == family.regex,
        CategoryRuleModel.is_user_defined.is_(True),
    ).first()


def list_groups(db: Session, scope: Scope) -> dict:
    """Two tiers of grouping, checked in this order per transaction:

    1. Delivery-platform family (DoorDash, Uber Eats, Grubhub…), matched on
       the merchant text itself — NOT on Plaid's category. Plaid files a
       DoorDash order the same as a sit-down restaurant (FOOD_AND_DRINK_
       RESTAURANT), so without this split a user who wants DoorDash orders
       in a different category than real restaurants has no way to say so
       from this screen; splitting them out first fixes that. It also
       works on rows synced before Plaid's category was stored (a family is
       merchant-text-only), unlike the tier below.
    2. Plaid's own (kind, detailed-category) pair, for everything left over.

    A transaction with no Plaid category AND no family match counts toward
    `without_plaid_category` (prompts a Re-scan) instead of being silently
    dropped.
    """
    rows = _plaid_transactions(db, scope).all()

    family_groups: Dict[str, dict] = {}
    plaid_groups: Dict[tuple, dict] = {}
    without_category_data = 0
    for t in rows:
        family = merchant_family(t.description) if t.kind == "expense" else None
        if family is not None:
            g = family_groups.setdefault(family.key, {"kind": "expense", "merchants": {}, "count": 0,
                                                       "uncategorized": 0, "total_amount": 0.0})
            _add_sample(g, t)
            continue
        if not t.plaid_category_detailed:
            without_category_data += 1
            continue
        key = (t.kind, t.plaid_category_detailed)
        g = plaid_groups.setdefault(key, {"kind": t.kind, "plaid_primary": t.plaid_category_primary,
                                          "merchants": {}, "count": 0, "uncategorized": 0, "total_amount": 0.0})
        _add_sample(g, t)

    mapped = {
        (m.kind, m.plaid_key): m.category_id
        for m in db.query(PlaidCategoryMapModel).filter(PlaidCategoryMapModel.ledger_id == scope.ledger_id)
    }
    categories = db.query(CategoryModel).filter(CategoryModel.ledger_id == scope.ledger_id, CategoryModel.kind == "expense").all()
    by_name = {c.name.lower(): c for c in categories}

    out: List[dict] = []
    for key, g in family_groups.items():
        family = FAMILY_BY_KEY[key]
        rule = _family_rule(db, scope, family)
        # A bit more willing to suggest than the Plaid-category tier below —
        # the platform's own name is usually right there in the category
        # name a user picked for it ("Doordash Food" contains "doordash").
        name_hit = by_name.get(family.label.lower()) or next(
            (c for n, c in by_name.items() if family.key.split("_")[0] in n), None
        )
        out.append({
            "kind": "expense",
            "plaid_key": f"{_FAMILY_KEY_PREFIX}{key}",
            "plaid_primary": None,
            "label": family.label,
            "subtitle": "Delivery platform",
            "count": g["count"],
            "uncategorized": g["uncategorized"],
            "total_amount": round(g["total_amount"], 2),
            "sample_merchants": _top_merchants(g),
            "mapped_category_id": rule.category_id if rule else None,
            "suggested_category_id": name_hit.id if name_hit else None,
            "suggested_name": family.label,
        })
    for (kind, key), g in plaid_groups.items():
        suggestion_name = suggested_category_name(g["plaid_primary"], key)
        existing = by_name.get(suggestion_name.lower()) if kind == "expense" else None
        out.append({
            "kind": kind,
            "plaid_key": key,
            "plaid_primary": g["plaid_primary"],
            "label": humanize(key, drop_prefix=g["plaid_primary"]),
            "subtitle": humanize(g["plaid_primary"]),
            "count": g["count"],
            "uncategorized": g["uncategorized"],
            "total_amount": round(g["total_amount"], 2),
            "sample_merchants": _top_merchants(g),
            "mapped_category_id": mapped.get((kind, key)) or mapped.get((kind, g["plaid_primary"] or "")),
            "suggested_category_id": existing.id if existing else None,
            "suggested_name": suggestion_name,
        })
    out.sort(key=lambda g: (-g["uncategorized"], -g["count"]))
    return {"groups": out, "without_plaid_category": without_category_data}


def _resolve_category(db: Session, scope: Scope, kind: str, choice, created: List[str]) -> CategoryModel:
    if choice.category_id is not None:
        cat = db.query(CategoryModel).filter(
            CategoryModel.id == choice.category_id, CategoryModel.ledger_id == scope.ledger_id
        ).first()
        if cat is None:
            raise HTTPException(status_code=404, detail="Category not found.")
        if cat.kind != kind:
            raise HTTPException(
                status_code=400,
                detail=f"'{cat.name}' is a {cat.kind} category but {choice.plaid_key} is {kind}.",
            )
        return cat

    name = (choice.new_category_name or "").strip()
    if not name:
        raise HTTPException(status_code=400, detail="Pick a category or give a name for a new one.")
    existing = db.query(CategoryModel).filter(
        CategoryModel.ledger_id == scope.ledger_id, CategoryModel.name == name
    ).first()
    if existing is not None:
        if existing.kind != kind:
            raise HTTPException(status_code=409, detail=f"'{name}' already exists as a {existing.kind} category.")
        return existing  # reuse rather than fail — the intent is clear
    n = db.query(func.count(CategoryModel.id)).filter(CategoryModel.ledger_id == scope.ledger_id).scalar() or 0
    cat = CategoryModel(
        user_id=scope.user_id, ledger_id=scope.ledger_id, name=name, kind=kind, icon="category",
        color=_NEW_CATEGORY_COLORS[n % len(_NEW_CATEGORY_COLORS)], is_system=False,
    )
    db.add(cat)
    db.flush()
    created.append(name)
    return cat


def _apply_plaid_category_choice(db: Session, scope: Scope, accessible, choice, cat: CategoryModel) -> int:
    existing = db.query(PlaidCategoryMapModel).filter(
        PlaidCategoryMapModel.ledger_id == scope.ledger_id,
        PlaidCategoryMapModel.kind == choice.kind,
        PlaidCategoryMapModel.plaid_key == choice.plaid_key,
    ).first()
    if existing:
        existing.category_id = cat.id
    else:
        db.add(PlaidCategoryMapModel(
            user_id=scope.user_id, ledger_id=scope.ledger_id, kind=choice.kind, plaid_key=choice.plaid_key, category_id=cat.id,
        ))
    return (
        db.query(TransactionModel)
        .filter(
            TransactionModel.account_id.in_(accessible),
            TransactionModel.source == "plaid",
            TransactionModel.kind == choice.kind,
            TransactionModel.plaid_category_detailed == choice.plaid_key,
            TransactionModel.category_id.is_(None),
        )
        .update({TransactionModel.category_id: cat.id}, synchronize_session=False)
    )


def _apply_family_choice(db: Session, scope: Scope, accessible, choice, cat: CategoryModel) -> int:
    """A delivery-platform choice doesn't go in plaid_category_map (Plaid's
    category is shared with ordinary restaurants) — it becomes a real
    merchant RULE, the same mechanism core.categorize.learn_from_correction
    uses for a manual correction, so it also wins over the (coarser)
    Plaid-category tier on every future sync. Matched purely on merchant
    text, so it also catches rows with no Plaid category stored at all."""
    family_key = choice.plaid_key[len(_FAMILY_KEY_PREFIX):]
    family = FAMILY_BY_KEY.get(family_key)
    if family is None:
        raise HTTPException(status_code=400, detail=f"Unknown platform '{family_key}'.")

    rule = _family_rule(db, scope, family)
    if rule:
        rule.category_id = cat.id
    else:
        db.add(CategoryRuleModel(
            user_id=scope.user_id, ledger_id=scope.ledger_id, pattern=family.regex, category_id=cat.id,
            priority=_USER_RULE_PRIORITY, is_user_defined=True,
        ))

    candidates = (
        db.query(TransactionModel)
        .filter(
            TransactionModel.account_id.in_(accessible),
            TransactionModel.source == "plaid",
            TransactionModel.kind == choice.kind,
            TransactionModel.category_id.is_(None),
            TransactionModel.description.ilike(family.like),
        )
        .all()
    )
    matched = 0
    for row in candidates:
        if re.search(family.regex, normalize_merchant(row.description), re.IGNORECASE):
            row.category_id = cat.id
            matched += 1
    return matched


def apply_mappings(db: Session, scope: Scope, choices: list) -> dict:
    """Save the user's per-Plaid-category choices and file the matching
    uncategorized transactions. All-or-nothing: a bad choice rolls the whole
    thing back so a half-applied mapping can't be left behind."""
    for choice in choices:
        if choice.kind not in ("expense", "income"):
            raise HTTPException(status_code=400, detail="kind must be 'expense' or 'income'.")
    created: List[str] = []
    categorized = 0
    saved = 0
    try:
        accessible = ledger_service.account_ids(db, scope)
        for choice in choices:
            cat = _resolve_category(db, scope, choice.kind, choice, created)
            if choice.plaid_key.startswith(_FAMILY_KEY_PREFIX):
                categorized += _apply_family_choice(db, scope, accessible, choice, cat)
            else:
                categorized += _apply_plaid_category_choice(db, scope, accessible, choice, cat)
            saved += 1
        db.commit()
    except Exception:
        db.rollback()
        raise
    return {"mappings_saved": saved, "categories_created": created, "transactions_categorized": categorized}
