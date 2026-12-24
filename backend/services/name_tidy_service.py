"""Tidy the names already in a ledger (v0.13.0).

New transactions are named readably as they arrive (see `core.readable_name`). This is the member's opt-in for the history
that was stored before: "preview" shows what would change, "apply" does it. Like a rename rule applied to existing lines,
the bank's wording is kept as `original_description`, so nothing is lost and a rename rule written later still matches.

Only lines nobody has touched are renamed: not a hand-typed transaction (its words are the member's own), not one that was
already renamed (by a rule or by hand, both of which set `original_description`), and not one a rename rule now matches
(the rule is the member's, and it will be applied on its own terms). `merchant_normalized` is left alone on purpose: it
keys recurring-charge grouping, which must not change under the member's feet.
"""
from typing import List, Tuple

from sqlalchemy.orm import Session

from core.readable_name import tidy
from core.scope import Scope
from models.transaction import TransactionModel
from services import description_rule_service, ledger_service

_EXAMPLES = 8


def _candidates(db: Session, scope: Scope) -> List[Tuple[TransactionModel, str]]:
    account_ids = ledger_service.account_ids(db, scope)
    if not account_ids:
        return []
    rules = description_rule_service.list_rules(db, scope)
    rows = (
        db.query(TransactionModel)
        .filter(
            TransactionModel.account_id.in_(account_ids),
            TransactionModel.original_description.is_(None),
            TransactionModel.source != "manual",
        )
        .all()
    )
    out = []
    for t in rows:
        if description_rule_service._best(rules, t.description) is not None:
            continue
        new = tidy(t.description, t.location_city, t.location_region)
        if new and new != t.description:
            out.append((t, new))
    return out


def preview(db: Session, scope: Scope) -> dict:
    """How many existing lines would be renamed, with a few before/after examples (the most common ones first)."""
    found = _candidates(db, scope)
    counts: dict = {}
    for t, new in found:
        counts[(t.description, new)] = counts.get((t.description, new), 0) + 1
    top = sorted(counts.items(), key=lambda kv: (-kv[1], kv[0][0]))[:_EXAMPLES]
    return {
        "count": len(found),
        "examples": [{"from": old, "to": new, "count": n} for (old, new), n in top],
    }


def apply(db: Session, scope: Scope) -> int:
    """Rename them. Returns how many lines changed."""
    found = _candidates(db, scope)
    for t, new in found:
        t.original_description = t.description
        t.description = new
    db.commit()
    return len(found)
