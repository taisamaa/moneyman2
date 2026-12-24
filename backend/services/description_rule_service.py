"""Rename rules (v0.10.3): "when the bank says `COT*HTL`, call it Capital One Travel - Hotel".

Matching is a literal, case-insensitive "contains" on the transaction's ORIGINAL description (whitespace collapsed), so
a `*` in `COT*HTL` is just a character and a rename never hides the text a later rule or the kind/HYSA classification
needs. A rule applies to every future sync/import; applying it to existing transactions is the user's choice.

Two rules conflict when their match texts overlap (one contains the other) but they would name things differently —
the app asks the user to choose rather than guessing. If overlapping rules exist anyway, the LONGEST match text wins
(the more specific rule), then the newest.
"""
import re
from typing import List, NamedTuple, Optional, Tuple

from fastapi import HTTPException
from sqlalchemy.orm import Session

from core.categorize import normalize_merchant
from core.readable_name import tidy
from core.scope import Scope
from models.category import CategoryModel
from models.description_rule import DescriptionRuleModel
from models.transaction import TransactionModel
from services import ledger_service

_MAX_LEN = 200


def _norm(text: str) -> str:
    return re.sub(r"\s+", " ", (text or "").strip()).lower()


def _clean(text: Optional[str], field: str) -> str:
    value = re.sub(r"\s+", " ", (text or "").strip())
    if not value:
        raise HTTPException(status_code=400, detail=f"{field} can't be empty.")
    if len(value) > _MAX_LEN:
        raise HTTPException(status_code=400, detail=f"{field} is too long (max {_MAX_LEN}).")
    return value


def _matches(rule: DescriptionRuleModel, original: str) -> bool:
    return _norm(rule.match_text) in _norm(original)


def _ledger_rules(db: Session, ledger_id: int) -> List[DescriptionRuleModel]:
    return db.query(DescriptionRuleModel).filter(DescriptionRuleModel.ledger_id == ledger_id).all()


def _best(rules: List[DescriptionRuleModel], original: str) -> Optional[DescriptionRuleModel]:
    hits = [r for r in rules if _matches(r, original)]
    if not hits:
        return None
    return max(hits, key=lambda r: (len(_norm(r.match_text)), r.id))


def find_rule(db: Session, ledger_id: int, original: str) -> Optional[DescriptionRuleModel]:
    return _best(_ledger_rules(db, ledger_id), original)


def rename_for_new(db: Session, scope: Scope, raw: str, kind: str) -> Tuple[str, Optional[str], Optional[int]]:
    """For a NEW transaction: (description to store, original_description or None, category_id or None).
    The category only applies when it fits the transaction's kind (an expense category never lands on income)."""
    rule = find_rule(db, scope.ledger_id, raw)
    if rule is None:
        return raw, None, None
    category_id = rule.category_id if _category_fits(db, rule.category_id, kind) else None
    return rule.new_name, raw, category_id


class Naming(NamedTuple):
    shown: str                    # what the transaction is called on screen
    original: Optional[str]       # the bank's wording, kept whenever `shown` differs from it
    category_id: Optional[int]    # a rename rule's category, when it fits the kind
    key: str                      # the text merchant_normalized is made from


def name_for_new(
    db: Session, scope: Scope, raw: str, kind: str,
    readable: Optional[str] = None, city: Optional[str] = None, region: Optional[str] = None,
) -> Naming:
    """The name for a NEW transaction (v0.13.0). Order: the member's own rename rule (matched on the bank's wording), then
    `readable` (the name Plaid worked out, when it has one), then a local tidy-up of the bank's wording.

    `key` is what grouping (recurring charges) is made from. It stays the bank's wording unless a rule renamed the line, so
    turning on readable names never splits an existing recurring group in two."""
    rule = find_rule(db, scope.ledger_id, raw)
    if rule is not None:
        category_id = rule.category_id if _category_fits(db, rule.category_id, kind) else None
        return Naming(rule.new_name, raw, category_id, rule.new_name)
    shown = ((readable or "").strip() or tidy(raw, city, region)) or raw
    return Naming(shown, None if shown == raw else raw, None, raw)


def _category_fits(db: Session, category_id: Optional[int], kind: str) -> bool:
    if category_id is None:
        return False
    cat = db.query(CategoryModel.kind).filter(CategoryModel.id == category_id).first()
    return bool(cat) and cat[0] == kind


# ── CRUD ─────────────────────────────────────────────────────────────────────

def _require(db: Session, rule_id: int, scope: Scope) -> DescriptionRuleModel:
    rule = db.query(DescriptionRuleModel).filter(
        DescriptionRuleModel.id == rule_id, DescriptionRuleModel.ledger_id == scope.ledger_id
    ).first()
    if not rule:
        raise HTTPException(status_code=404, detail="Rule not found.")
    return rule


def _validate_category(db: Session, category_id: Optional[int], scope: Scope) -> None:
    if category_id is None:
        return
    ok = db.query(CategoryModel.id).filter(CategoryModel.id == category_id, CategoryModel.ledger_id == scope.ledger_id).first()
    if not ok:
        raise HTTPException(status_code=404, detail="Category not found.")


def conflicts_for(db: Session, scope: Scope, match_text: str, new_name: str, exclude_id: Optional[int] = None) -> List[DescriptionRuleModel]:
    """Rules that overlap this one's match text but would name things differently."""
    mine = _norm(match_text)
    out = []
    for r in _ledger_rules(db, scope.ledger_id):
        if r.id == exclude_id:
            continue
        theirs = _norm(r.match_text)
        overlaps = mine in theirs or theirs in mine
        if overlaps and (mine == theirs or _norm(r.new_name) != _norm(new_name)):
            out.append(r)
    return out


def rule_dict(rule: DescriptionRuleModel) -> dict:
    return {
        "id": rule.id,
        "match_text": rule.match_text,
        "new_name": rule.new_name,
        "category_id": rule.category_id,
        "category_name": rule.category.name if rule.category else None,
    }


def list_rules(db: Session, scope: Scope) -> List[DescriptionRuleModel]:
    return (
        db.query(DescriptionRuleModel)
        .filter(DescriptionRuleModel.ledger_id == scope.ledger_id)
        .order_by(DescriptionRuleModel.match_text.asc(), DescriptionRuleModel.id.asc())
        .all()
    )


def _conflict_error(conflicts: List[DescriptionRuleModel]) -> HTTPException:
    return HTTPException(status_code=409, detail={
        "code": "rule_conflict",
        "message": "Another rename rule already covers some of the same text. Replace it, or edit it instead.",
        "conflicts": [rule_dict(c) for c in conflicts],
    })


def create_rule(db: Session, scope: Scope, match_text: str, new_name: str, category_id: Optional[int],
                apply_to_existing: bool, replace_conflicts: bool) -> Tuple[DescriptionRuleModel, int]:
    match_text, new_name = _clean(match_text, "Match text"), _clean(new_name, "New name")
    _validate_category(db, category_id, scope)
    conflicts = conflicts_for(db, scope, match_text, new_name)
    if conflicts and not replace_conflicts:
        raise _conflict_error(conflicts)
    for c in conflicts:
        db.delete(c)
    rule = DescriptionRuleModel(user_id=scope.user_id, ledger_id=scope.ledger_id, match_text=match_text,
                                new_name=new_name, category_id=category_id)
    db.add(rule)
    db.commit()
    db.refresh(rule)
    updated = apply_rule_to_existing(db, scope, rule) if apply_to_existing else 0
    return rule, updated


def update_rule(db: Session, scope: Scope, rule_id: int, match_text: Optional[str], new_name: Optional[str],
                category_id: Optional[int], clear_category: bool, apply_to_existing: bool,
                replace_conflicts: bool) -> Tuple[DescriptionRuleModel, int]:
    rule = _require(db, rule_id, scope)
    mt = _clean(match_text, "Match text") if match_text is not None else rule.match_text
    nn = _clean(new_name, "New name") if new_name is not None else rule.new_name
    if category_id is not None:
        _validate_category(db, category_id, scope)
    conflicts = conflicts_for(db, scope, mt, nn, exclude_id=rule.id)
    if conflicts and not replace_conflicts:
        raise _conflict_error(conflicts)
    for c in conflicts:
        db.delete(c)
    rule.match_text, rule.new_name = mt, nn
    if clear_category:
        rule.category_id = None
    elif category_id is not None:
        rule.category_id = category_id
    db.commit()
    db.refresh(rule)
    updated = apply_rule_to_existing(db, scope, rule) if apply_to_existing else 0
    return rule, updated


def delete_rule(db: Session, scope: Scope, rule_id: int) -> None:
    """Past renames keep their name (the original is stored on each transaction); only future ones stop."""
    db.delete(_require(db, rule_id, scope))
    db.commit()


# ── existing transactions ────────────────────────────────────────────────────

def _ledger_transactions(db: Session, scope: Scope):
    return db.query(TransactionModel).filter(TransactionModel.account_id.in_(ledger_service.account_ids(db, scope)))


def _original_of(txn: TransactionModel) -> str:
    return txn.original_description or txn.description


def matching_transactions(db: Session, scope: Scope, match_text: str) -> List[TransactionModel]:
    needle = _norm(match_text)
    if not needle:
        return []
    return [t for t in _ledger_transactions(db, scope).all() if needle in _norm(_original_of(t))]


def preview(db: Session, scope: Scope, match_text: str) -> dict:
    rows = matching_transactions(db, scope, match_text)
    return {"count": len(rows), "samples": [_original_of(t) for t in rows[:3]]}


def apply_rule_to_existing(db: Session, scope: Scope, rule: DescriptionRuleModel) -> int:
    """Rename every matching transaction in the ledger (using the rule that wins for each: a more specific rule's rename
    is never overwritten by this one). Returns how many were changed."""
    rules = _ledger_rules(db, scope.ledger_id)
    changed = 0
    for t in matching_transactions(db, scope, rule.match_text):
        original = _original_of(t)
        winner = _best(rules, original)
        if winner is None or winner.id != rule.id:
            continue
        if t.description == rule.new_name and (not rule.category_id or t.category_id == rule.category_id):
            continue
        if t.original_description is None:
            t.original_description = t.description
        t.description = rule.new_name
        t.merchant_normalized = normalize_merchant(rule.new_name)
        if _category_fits(db, rule.category_id, t.kind):
            t.category_id = rule.category_id
        changed += 1
    db.commit()
    return changed


def rules_matching_transaction(db: Session, scope: Scope, transaction_id: int) -> List[DescriptionRuleModel]:
    txn = _ledger_transactions(db, scope).filter(TransactionModel.id == transaction_id).first()
    if not txn:
        raise HTTPException(status_code=404, detail="Transaction not found.")
    original = _original_of(txn)
    return sorted((r for r in _ledger_rules(db, scope.ledger_id) if _matches(r, original)),
                  key=lambda r: (-len(_norm(r.match_text)), -r.id))
