"""User-taught "this isn't a real transaction" rules — the reactive half of
keeping mis-parsed statement boilerplate (summary/header lines that happen
to contain both a date-shaped and a dollar-shaped token) out of the app. The
proactive half is statement_parsers.common._STATEMENT_BOILERPLATE_RE, a
fixed list of well-known phrasing; this module is for whatever that list
doesn't anticipate — the user flags it once, and it's gone from every
import after, this statement's and any future one's, without needing to be
re-flagged.
"""

import re
from typing import List

from sqlalchemy.orm import Session

from core.scope import Scope

from core.categorize import normalize_merchant
from models.ignore_rule import IgnoreRuleModel


def get_patterns(db: Session, scope: Scope) -> List[str]:
    """Fetch every ignore pattern once — pass the result to
    matches_any() in a loop rather than re-querying per row."""
    return [
        r.pattern
        for r in db.query(IgnoreRuleModel.pattern).filter(IgnoreRuleModel.ledger_id == scope.ledger_id).all()
    ]


def matches_any(description: str, patterns: List[str]) -> bool:
    merchant = normalize_merchant(description)
    for pattern in patterns:
        try:
            if re.search(pattern, merchant, re.IGNORECASE):
                return True
        except re.error:
            continue
    return False


def is_ignored(db: Session, description: str, scope: Scope) -> bool:
    """Convenience single-row check — fetches patterns fresh each call, fine
    for one-off use, not for filtering a whole statement's rows (use
    get_patterns() + matches_any() in a loop for that instead)."""
    return matches_any(description, get_patterns(db, scope))


def add_ignore_rule(db: Session, description: str, scope: Scope) -> None:
    pattern = re.escape(normalize_merchant(description))
    existing = db.query(IgnoreRuleModel).filter(
        IgnoreRuleModel.pattern == pattern, IgnoreRuleModel.ledger_id == scope.ledger_id
    ).first()
    if existing:
        return
    db.add(IgnoreRuleModel(pattern=pattern, user_id=scope.user_id, ledger_id=scope.ledger_id))
    db.commit()
