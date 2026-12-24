"""Seeds the starter category set + starter categorization rules on first run.

MCC data (`static_data/mcc_codes.csv`) is a curated subset of the
public-domain ISO 18245 Merchant Category Code standard — just the everyday
consumer codes relevant to personal expense categorization, not the full
multi-hundred-code list (most of which is B2B/industry-specific and never
appears on a personal statement). Loaded once here into
`core.categorize.MCC_TO_CATEGORY` rather than a database table, since it's
static reference data nothing ever edits.

Deliberately NOT under `data/` — that name collides with the production
deploy's persistent-volume mount point (`docker-compose.prod.yml`'s
`./data:/app/data`, holding the live SQLite database). A bind mount there
completely replaces the directory's contents inside the container, hiding
any file baked into the image at that path — this file included, until it
was moved here after exactly that happened on a real deploy.
"""

import csv
import os

from sqlalchemy.orm import Session

from core.scope import Scope

from models.category import CategoryModel
from models.category_rule import CategoryRuleModel

_DATA_DIR = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "static_data")
_MCC_CSV_PATH = os.path.join(_DATA_DIR, "mcc_codes.csv")

# (name, icon, color) — icon/color are Material icon names / hex the frontend maps to a swatch.
STARTER_EXPENSE_CATEGORIES = [
    ("Eating Out", "restaurant", "#F59E0B"),
    ("Food Delivery", "moped", "#F97316"),
    ("Groceries", "shopping_cart", "#10B981"),
    ("Gas", "local_gas_station", "#06B6D4"),
    ("Shopping", "shopping_bag", "#EC4899"),
    ("Bills & Utilities", "receipt_long", "#8B5CF6"),
    ("Subscriptions", "autorenew", "#818CF8"),
    ("Entertainment", "movie", "#14B8A6"),
    ("Travel", "flight", "#EF4444"),
    ("Health", "health_and_safety", "#F43F5E"),
    ("Transfers", "swap_horiz", "#94A3B8"),
    ("Other", "category", "#64748B"),
]

STARTER_INCOME_CATEGORIES = [
    ("Paycheck", "work", "#10B981"),
    ("Bonus", "redeem", "#F59E0B"),
    ("Interest & Dividends", "savings", "#818CF8"),
    ("Reimbursement", "assignment_return", "#06B6D4"),
    ("Side Income", "storefront", "#EC4899"),
    ("Other Income", "attach_money", "#64748B"),
]

# (pattern, category_name, priority) — checked in priority order, lower first.
# These run *before* the MCC fallback, which is what lets a merchant-name rule
# override a coarser MCC category (e.g. delivery apps share MCC 5812 with sit
# -down restaurants, but should land in Food Delivery, not Eating Out).
STARTER_EXPENSE_RULES = [
    (r"doordash|uber\s*\*?\s*eats|grubhub|postmates|instacart", "Food Delivery", 10),
    (r"netflix|spotify|hulu|disney\+|apple\.com/bill|prime\s*video|hbo\s*max|youtube\s*premium", "Subscriptions", 10),
    (r"shell|chevron|exxon|mobil|bp\s|conoco|arco|76\s|circle\s*k|speedway", "Gas", 20),
    (r"whole\s*foods|trader\s*joe|kroger|safeway|publix|wegmans|aldi|costco\s*whse", "Groceries", 20),
    (r"chipotle|starbucks|mcdonald|chick-fil-a|panera|subway\s", "Eating Out", 20),
]

STARTER_INCOME_RULES = [
    (r"payroll|direct\s*dep|gusto|adp\s|paychex", "Paycheck", 10),
    (r"interest\s*paid|dividend", "Interest & Dividends", 10),
]


def _load_mcc_map() -> dict[str, str]:
    """MCC data is a nice-to-have fallback tier, not load-bearing — the
    merchant-name rules are what most categorization actually relies on. If
    the CSV is missing (e.g. a deploy that didn't copy backend/static_data/), the
    app should still boot and categorize via rules; it just loses the MCC
    fallback until the file's back, rather than the whole backend refusing
    to start over one optional lookup table."""
    mapping: dict[str, str] = {}
    try:
        with open(_MCC_CSV_PATH, newline="", encoding="utf-8") as f:
            for row in csv.DictReader(f):
                mapping[row["mcc"].strip()] = row["category"].strip()
    except FileNotFoundError:
        import logging
        logging.getLogger(__name__).warning(
            "MCC data file not found at %s — MCC-based categorization fallback "
            "is disabled until it's present (merchant-name rules still work).",
            _MCC_CSV_PATH,
        )
    return mapping


MCC_TO_CATEGORY = _load_mcc_map()


def seed_expense_categories(db: Session, scope: Scope) -> None:
    """Seeds the starter category + rule set into one LEDGER. Called once per
    ledger when it is created — each ledger gets its own private copy (its
    categories are its own to edit), not a shared global set."""
    if db.query(CategoryModel).filter(CategoryModel.ledger_id == scope.ledger_id).count() > 0:
        return

    by_name: dict[str, CategoryModel] = {}
    for name, icon, color in STARTER_EXPENSE_CATEGORIES:
        cat = CategoryModel(user_id=scope.user_id, ledger_id=scope.ledger_id, name=name, kind="expense", icon=icon, color=color, is_system=True)
        db.add(cat)
        by_name[name] = cat
    for name, icon, color in STARTER_INCOME_CATEGORIES:
        cat = CategoryModel(user_id=scope.user_id, ledger_id=scope.ledger_id, name=name, kind="income", icon=icon, color=color, is_system=True)
        db.add(cat)
        by_name[name] = cat
    # "Ignored" is not a spend/income bucket like the rest — assigning a
    # transaction to it excludes that transaction from income/expense totals
    # (services/expense_service.py's get_summary), for things like internal
    # transfers you don't want double-counted as spend. No auto-categorization
    # rule for it; it's meant to be assigned manually.
    db.add(CategoryModel(
        user_id=scope.user_id, ledger_id=scope.ledger_id, name="Ignored", kind="expense", icon="block", color="#475569",
        is_system=True, is_excluded_from_totals=True,
    ))
    db.flush()  # assign ids before referencing them in rules

    for pattern, category_name, priority in STARTER_EXPENSE_RULES + STARTER_INCOME_RULES:
        db.add(CategoryRuleModel(
            user_id=scope.user_id,
            ledger_id=scope.ledger_id,
            pattern=pattern,
            category_id=by_name[category_name].id,
            priority=priority,
            is_user_defined=False,
        ))
    db.commit()
