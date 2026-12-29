"""Transaction CRUD (manual entry + category correction), summary
aggregation, and category listing — everything the Expenses tab API needs
that isn't statement parsing (that's expense_import_service.py) or
categorization logic (that's core/categorize.py). Kept separate so any one
of the three can change without touching the others.
"""

import re
from datetime import date as date_type
from typing import List, Optional

from fastapi import HTTPException
from sqlalchemy import and_, or_

from core.scope import Scope
from sqlalchemy.orm import Session, selectinload

from core.categorize import categorize, learn_from_correction, merchant_family, normalize_merchant
from models.account import AccountModel
from models.category import CategoryModel
from models.category_rule import CategoryRuleModel
from models.plaid_item import PlaidExcludedTransactionModel
from models.transaction import TransactionModel
from schemas.expense import (
    CategoryCreate,
    CategoryRuleCreate,
    CategoryRuleUpdate,
    TransactionCreate,
    TransactionUpdate,
)
from services import carefree_service, ledger_service, repayment_service, spread_service
from services.account_service import recompute_liability_balance
from services.trip_service import find_active_trip_for, user_can_access_trip

# "uncategorized" = we could not place it (shown in the Uncategorized tab until the user picks); "billpay" = a card payment, hidden.
VALID_KINDS = {"expense", "income", "billpay", "credit", "hysa_from", "hysa_to", "uncategorized"}


def _require_account(db: Session, account_id: int, scope: Scope) -> AccountModel:
    return ledger_service.require_account(db, account_id, scope)


def create_manual_transaction(db: Session, payload: TransactionCreate, scope: Scope) -> TransactionModel:
    if payload.kind not in ("expense", "income"):
        raise HTTPException(status_code=400, detail="kind must be 'expense' or 'income'.")
    account = _require_account(db, payload.account_id, scope)
    if account.is_actively_synced:
        raise HTTPException(
            status_code=400,
            detail="This account syncs automatically from your bank. Switch it to By hand in Settings → Accounts & syncing to add transactions yourself.",
        )
    signed_amount = -abs(payload.amount) if payload.kind == "expense" else abs(payload.amount)
    category_id = payload.category_id
    if category_id is None:
        category_id = categorize(db, payload.description, kind=payload.kind, scope=scope)
    elif not db.query(CategoryModel).filter(
        CategoryModel.id == category_id, CategoryModel.ledger_id == scope.ledger_id
    ).first():
        raise HTTPException(status_code=404, detail="Category not found.")

    txn = TransactionModel(
        user_id=scope.user_id,
        account_id=payload.account_id,
        date=payload.date,
        description=payload.description,
        amount=signed_amount,
        kind=payload.kind,
        category_id=category_id,
        merchant_normalized=normalize_merchant(payload.description),
        source="manual",
        external_id=None,
        trip_id=find_active_trip_for(
            db, scope, payload.account_id, payload.date, description=payload.description
        ),
    )
    db.add(txn)
    if payload.carefree or payload.carefree_fund_id is not None:
        carefree_service.tag(db, scope, txn, True, payload.carefree_fund_id)
    db.commit()
    recompute_liability_balance(db, payload.account_id, scope)
    db.refresh(txn)
    return txn


def _auto_categorized_family_matches(
    db: Session, txn: TransactionModel, family: tuple, scope: Scope
) -> List[TransactionModel]:
    """The user's OTHER transactions from the same delivery platform whose
    current category was assigned automatically (uncategorized, or exactly
    what the rules would have produced) — those follow a new platform-wide
    correction. One the user categorized by hand to something else is left
    alone: it differs from what the rules would have said, so it was a
    deliberate choice (e.g. a DoorDash grocery order filed under Groceries).
    Must be called BEFORE the new rule is learned, so 'what the rules would
    have said' means the old rules."""
    regex, like = family.regex, family.like
    accessible = ledger_service.account_ids(db, scope)
    candidates = (
        db.query(TransactionModel)
        .filter(
            TransactionModel.account_id.in_(accessible),
            TransactionModel.kind == txn.kind,
            TransactionModel.id != txn.id,
            TransactionModel.description.ilike(like),
        )
        .all()
    )
    stale = []
    for other in candidates:
        if not re.search(regex, normalize_merchant(other.description), re.IGNORECASE):
            continue
        prior_auto = categorize(db, other.description, kind=other.kind, scope=scope)
        if other.category_id is None or other.category_id == prior_auto:
            stale.append(other)
    return stale


def update_transaction(
    db: Session, transaction_id: int, payload: TransactionUpdate, scope: Scope
) -> TransactionModel:
    accessible_ids = ledger_service.account_ids(db, scope)
    txn = (
        db.query(TransactionModel)
        .filter(TransactionModel.id == transaction_id, TransactionModel.account_id.in_(accessible_ids))
        .first()
    )
    if not txn:
        raise HTTPException(status_code=404, detail="Transaction not found.")

    if payload.kind is not None:
        if payload.kind not in VALID_KINDS:
            raise HTTPException(status_code=400, detail=f"kind must be one of {sorted(VALID_KINDS)}.")
        if payload.kind != txn.kind:
            txn.kind = payload.kind
            # A credit that stops being a credit (or an expense that stops being one) no longer repays or gets repaid anything.
            repayment_service.remove_for_transaction(db, txn.id)
            spread_service.remove_for_transaction(db, txn.id)  # only an expense can be spread (v0.14.0)
            # A category only fits its own kind: moving a line to another kind drops a category that no longer applies
            # (the caller may set a fitting one in the same request).
            if txn.category_id is not None:
                current = db.query(CategoryModel.kind).filter(CategoryModel.id == txn.category_id).first()
                if not current or current[0] != txn.kind:
                    txn.category_id = None

    if payload.description is not None:
        new_description = payload.description.strip()
        if not new_description:
            raise HTTPException(status_code=400, detail="Description cannot be empty.")
        if txn.original_description is None and new_description != txn.description:
            txn.original_description = txn.description  # keep the bank's wording
        txn.description = new_description
        txn.merchant_normalized = normalize_merchant(new_description)

    if payload.clear_category:
        txn.category_id = None
    elif payload.category_id is not None:
        # Categories belong to the ledger, so any member's category is valid here.
        category = (
            db.query(CategoryModel)
            .filter(CategoryModel.id == payload.category_id, CategoryModel.ledger_id == scope.ledger_id)
            .first()
        )
        if not category:
            raise HTTPException(status_code=404, detail="Category not found.")
        if category.kind != txn.kind:
            raise HTTPException(
                status_code=400,
                detail=f"Category '{category.name}' is a {category.kind} category, "
                       f"but this transaction is {txn.kind}.",
            )
        txn.category_id = payload.category_id
        # The learning loop: this correction becomes a standing rule for the
        # merchant, so future imports categorize it correctly automatically.
        # For a delivery platform the rule covers the whole platform, so the
        # user's other orders from it are brought into line too (below).
        family = merchant_family(txn.description)
        stale = _auto_categorized_family_matches(db, txn, family, scope) if family else []
        learn_from_correction(db, txn.description, payload.category_id, scope=scope)
        for other in stale:
            other.category_id = payload.category_id

    if payload.is_shared is not None:
        if payload.is_shared and txn.kind != "expense":
            raise HTTPException(status_code=400, detail="Only an expense can be shared.")
        txn.is_shared = payload.is_shared
        if not payload.is_shared:
            # Un-sharing drops what was matched to it and what others owed.
            repayment_service.remove_for_transaction(db, txn.id)
            txn.others_share = None
            txn.share_written_off = False
    if payload.clear_others_share:
        txn.others_share = None
    elif payload.others_share is not None:
        if payload.others_share < 0 or payload.others_share > abs(txn.amount) + 0.005:
            raise HTTPException(status_code=400, detail="What others owe cannot be negative or more than the expense.")
        if not txn.is_shared:
            raise HTTPException(status_code=400, detail="Mark the expense as shared first.")
        txn.others_share = round(payload.others_share, 2)
    if payload.share_written_off is not None:
        if payload.share_written_off and not txn.is_shared:
            raise HTTPException(status_code=400, detail="Mark the expense as shared first.")
        txn.share_written_off = payload.share_written_off

    if payload.carefree_fund_id is not None:
        carefree_service.tag(db, scope, txn, True, payload.carefree_fund_id)
    elif payload.carefree is not None:
        carefree_service.tag(db, scope, txn, payload.carefree)

    if payload.clear_trip:
        txn.trip_id = None
    elif payload.trip_id is not None:
        if not user_can_access_trip(db, payload.trip_id, scope):
            raise HTTPException(status_code=404, detail="Trip not found.")
        txn.trip_id = payload.trip_id

    db.commit()
    db.refresh(txn)
    return txn


def list_transactions(
    db: Session,
    scope: Scope,
    account_ids: Optional[List[int]] = None,
    category_ids: Optional[List[int]] = None,
    kind: Optional[str] = None,
    start: Optional[date_type] = None,
    end: Optional[date_type] = None,
    search: Optional[str] = None,
    limit: int = 100,
    offset: int = 0,
) -> List[TransactionModel]:
    accessible_ids = ledger_service.account_ids(db, scope)
    q = db.query(TransactionModel).filter(TransactionModel.account_id.in_(accessible_ids))
    if account_ids:
        q = q.filter(TransactionModel.account_id.in_(account_ids))
    if category_ids:
        q = q.filter(TransactionModel.category_id.in_(category_ids))
    if kind:
        q = q.filter(TransactionModel.kind == kind)
    if start:
        q = q.filter(TransactionModel.date >= start)
    if end:
        q = q.filter(TransactionModel.date <= end)
    if search:
        # Matches either the transaction's own description OR its category's
        # name, in one box — e.g. "grocer" finds both an "AJ's Grocer" line
        # item and every transaction filed under a "Groceries" category, with
        # no separate category picker needed (explicit user preference).
        # Escape LIKE wildcards so a typed "%" or "_" (common in bank
        # descriptions, e.g. "SQ *SHOP_1") matches literally instead of
        # matching everything.
        escaped = search.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
        like = f"%{escaped}%"
        q = q.outerjoin(CategoryModel, TransactionModel.category_id == CategoryModel.id).filter(
            or_(
                TransactionModel.description.ilike(like, escape="\\"),
                # The bank's own wording still finds a line whose shown name was tidied or renamed (v0.13.0).
                TransactionModel.original_description.ilike(like, escape="\\"),
                CategoryModel.name.ilike(like, escape="\\"),
            )
        )
    return (
        q.options(selectinload(TransactionModel.account))
        .order_by(TransactionModel.date.desc(), TransactionModel.id.desc())
        .offset(offset)
        .limit(limit)
        .all()
    )


def delete_transactions(db: Session, ids: List[int], scope: Scope) -> int:
    """Bulk delete by id (used by the search + multi-select UI). Recomputes
    every affected account's liability balance afterward, since a deleted
    charge or payment changes what's derived as still owed — same mechanism
    already run after import/manual-entry.

    Deleting a Plaid-sourced row (source='plaid') also permanently excludes
    it (PlaidExcludedTransactionModel) — otherwise the next sync would just
    see a real, unchanged Plaid transaction with no local row and silently
    re-insert it, undoing the deletion. This is a deliberate product
    decision: "deleted" means gone for good, not "hidden until next sync."
    """
    if not ids:
        return 0
    accessible_ids = ledger_service.account_ids(db, scope)
    rows = (
        db.query(TransactionModel)
        .filter(TransactionModel.id.in_(ids), TransactionModel.account_id.in_(accessible_ids))
        .all()
    )
    account_ids = {t.account_id for t in rows}
    deleted = len(rows)

    for t in rows:
        if t.source == "plaid" and t.external_id:
            already_excluded = db.query(PlaidExcludedTransactionModel.id).filter(
                PlaidExcludedTransactionModel.account_id == t.account_id,
                PlaidExcludedTransactionModel.plaid_transaction_id == t.external_id,
            ).first()
            if not already_excluded:
                db.add(PlaidExcludedTransactionModel(
                    user_id=scope.user_id, account_id=t.account_id, plaid_transaction_id=t.external_id,
                ))
        db.delete(t)
    db.commit()
    for account_id in account_ids:
        recompute_liability_balance(db, account_id, scope)
    return deleted


def get_summary(
    db: Session,
    scope: Scope,
    start: Optional[date_type] = None,
    end: Optional[date_type] = None,
    account_ids: Optional[List[int]] = None,
    category_ids: Optional[List[int]] = None,
) -> dict:
    """Net-flow totals (unaffected by the category filter — the net strip
    always reflects everything) plus a spend-by-category and
    income-by-category breakdown (each affected by `category_ids`, which is
    what powers the multi-select pill filter narrowing the hero/donut/list
    together)."""

    excluded_category_ids = [
        c.id
        for c in db.query(CategoryModel.id)
        .filter(CategoryModel.ledger_id == scope.ledger_id, CategoryModel.is_excluded_from_totals.is_(True))
        .all()
    ]
    accessible_ids = ledger_service.account_ids(db, scope)

    spreads = spread_service.spread_map(db, scope.ledger_id)  # v0.14.0: expenses shown as an equal share in each month they cover

    def base_query(kind: str):
        q = db.query(TransactionModel).filter(
            TransactionModel.kind == kind, TransactionModel.account_id.in_(accessible_ids)
        )
        if excluded_category_ids:
            # NOT IN evaluates to NULL (i.e. filtered out) for rows where
            # category_id IS NULL, which would wrongly drop uncategorized
            # transactions from the totals — explicitly keep those.
            q = q.filter(or_(
                TransactionModel.category_id.is_(None),
                TransactionModel.category_id.notin_(excluded_category_ids),
            ))
        if account_ids:
            q = q.filter(TransactionModel.account_id.in_(account_ids))
        if kind == "expense" and spreads and (start or end):
            # A spread expense is counted by the months it covers, not by the day it was paid, so it is picked by id and measured below.
            in_range = []
            if start:
                in_range.append(TransactionModel.date >= start)
            if end:
                in_range.append(TransactionModel.date <= end)
            q = q.filter(or_(and_(*in_range), TransactionModel.id.in_(list(spreads))))
        else:
            if start:
                q = q.filter(TransactionModel.date >= start)
            if end:
                q = q.filter(TransactionModel.date <= end)
        return q

    # Repayments on shared expenses (v0.12.0): the repaid part of an expense is not spend, and the matched part of a credit is not a
    # plain credit any more, so every total agrees with the Money Map. Net is unchanged by a match inside the same range.
    repaid = repayment_service.repaid_map(db, scope.ledger_id)
    allocated = repayment_service.allocated_map(db, scope.ledger_id)
    def expense_amount(t) -> float:
        return spread_service.expense_total_in_range(t, spreads.get(t.id), repaid.get(t.id, 0.0), start, end)

    total_expense = sum(expense_amount(t) for t in base_query("expense").all())  # positive magnitude
    total_income = sum(t.amount for t in base_query("income").all())
    # Credits (Zelle/Venmo, refunds) offset spend in the net; HYSA moves are reported but are NOT part of it.
    total_credits = sum(t.amount - allocated.get(t.id, 0.0) for t in base_query("credit").all())
    hysa_from = sum(t.amount for t in base_query("hysa_from").all())
    hysa_to = -sum(t.amount for t in base_query("hysa_to").all())  # positive magnitude
    # Lines waiting for the user to decide (never in the totals), and card payments hidden by design.
    uncategorized = base_query("uncategorized").all()
    billpay_count = base_query("billpay").count()

    def breakdown(kind: str) -> List[dict]:
        q = base_query(kind)
        if category_ids:
            q = q.filter(TransactionModel.category_id.in_(category_ids))
        rows = q.all()
        by_cat: dict = {}
        for t in rows:
            amount = expense_amount(t) if kind == "expense" else abs(t.amount)
            if kind == "expense" and t.id in spreads and amount <= 0:
                continue  # a spread charge none of whose months fall in this range
            key = t.category_id
            by_cat.setdefault(key, {"category_id": key, "amount": 0.0, "count": 0})
            by_cat[key]["amount"] += amount
            by_cat[key]["count"] += 1
        cats = {
            c.id: c
            for c in db.query(CategoryModel)
            .filter(CategoryModel.kind == kind, CategoryModel.ledger_id == scope.ledger_id)
            .all()
        }
        out = []
        for key, agg in by_cat.items():
            cat = cats.get(key)
            out.append({
                "category_id": key,
                "category_name": cat.name if cat else "Uncategorized",
                "color": cat.color if cat else None,
                "amount": round(agg["amount"], 2),
                "count": agg["count"],
            })
        out.sort(key=lambda r: -r["amount"])
        return out

    return {
        "total_income": round(total_income, 2),
        "total_expense": round(total_expense, 2),
        "total_credits": round(total_credits, 2),
        "net": round(total_income + total_credits - total_expense, 2),
        "hysa_from": round(hysa_from, 2),
        "hysa_to": round(hysa_to, 2),
        "uncategorized_count": len(uncategorized),
        "uncategorized_total": round(sum(abs(t.amount) for t in uncategorized), 2),
        "hidden_payments_count": billpay_count,
        # Every kind the ledger has ever had, whatever the range or account filter, so the app only offers the tabs that can hold something.
        "kinds_present": sorted(k for (k,) in db.query(TransactionModel.kind).filter(TransactionModel.account_id.in_(accessible_ids)).distinct()),
        "expense_by_category": breakdown("expense"),
        "income_by_category": breakdown("income"),
    }


def list_categories(db: Session, scope: Scope, kind: Optional[str] = None) -> List[CategoryModel]:
    q = db.query(CategoryModel).filter(CategoryModel.ledger_id == scope.ledger_id)
    if kind:
        q = q.filter(CategoryModel.kind == kind)
    return q.order_by(CategoryModel.kind, CategoryModel.name).all()


def create_category(db: Session, payload: CategoryCreate, scope: Scope) -> CategoryModel:
    if payload.kind not in ("expense", "income"):
        raise HTTPException(status_code=400, detail="kind must be 'expense' or 'income'.")
    existing = (
        db.query(CategoryModel)
        .filter(CategoryModel.name == payload.name, CategoryModel.ledger_id == scope.ledger_id)
        .first()
    )
    if existing:
        raise HTTPException(status_code=409, detail=f"Category '{payload.name}' already exists.")
    cat = CategoryModel(
        user_id=scope.user_id,
        ledger_id=scope.ledger_id,
        name=payload.name, kind=payload.kind, icon=payload.icon, color=payload.color, is_system=False,
    )
    db.add(cat)
    db.commit()
    db.refresh(cat)
    return cat


# ---------------------------------------------------------------------------
# Category rules — view/edit/delete what the categorizer's rule tier already
# does silently (see core.categorize). Every rule shown here — seeded or
# learned from a correction — belongs to this user and can be changed or
# removed; deleting one never touches any transaction already categorized by
# it, only how FUTURE ones are matched.
# ---------------------------------------------------------------------------

def list_category_rules(db: Session, scope: Scope) -> List[CategoryRuleModel]:
    return (
        db.query(CategoryRuleModel)
        .join(CategoryModel, CategoryRuleModel.category_id == CategoryModel.id)
        .filter(CategoryRuleModel.ledger_id == scope.ledger_id)
        .order_by(CategoryModel.kind.asc(), CategoryRuleModel.priority.asc(), CategoryRuleModel.id.asc())
        .all()
    )


def _require_rule(db: Session, rule_id: int, scope: Scope) -> CategoryRuleModel:
    rule = db.query(CategoryRuleModel).filter(
        CategoryRuleModel.id == rule_id, CategoryRuleModel.ledger_id == scope.ledger_id
    ).first()
    if not rule:
        raise HTTPException(status_code=404, detail="Rule not found.")
    return rule


_MAX_RULE_PATTERN_LENGTH = 200
# A group that already repeats internally (+, *) repeating AGAIN right
# outside it — (a+)+, (\d+){2,}, (.*)* — is the classic shape behind
# catastrophic backtracking (ReDoS): the engine can partition the same
# substring between the inner and outer repetition in exponentially many
# equivalent ways, and this pattern is matched against every transaction on
# every sync/import via core.categorize, not just once. This is the one
# place a user can hand-type an arbitrary pattern (learn_from_correction's
# auto-generated rules are either a fixed, reviewed regex or a fully
# re.escape()'d literal, so they never reach this check). Heuristic, not a
# formal proof — it won't catch every pathological shape (e.g. ambiguous
# alternation like (a|aa)+) and isn't a substitute for a real engine-level
# timeout, but it's cheap insurance against the common, easy-to-type case.
_NESTED_QUANTIFIER = re.compile(r"\([^()]*[+*][^()]*\)\s*[+*{]")


def _validate_pattern(pattern: str) -> str:
    pattern = pattern.strip()
    if not pattern:
        raise HTTPException(status_code=400, detail="Pattern cannot be empty.")
    if len(pattern) > _MAX_RULE_PATTERN_LENGTH:
        raise HTTPException(
            status_code=400, detail=f"Pattern is too long (max {_MAX_RULE_PATTERN_LENGTH} characters).",
        )
    try:
        re.compile(pattern)
    except re.error as e:
        raise HTTPException(status_code=400, detail=f"'{pattern}' isn't a valid pattern: {e}")
    if _NESTED_QUANTIFIER.search(pattern):
        raise HTTPException(
            status_code=400,
            detail="This pattern repeats a group that already repeats inside itself (e.g. (a+)+), "
                   "which can make matching hang on some inputs. Simplify it — e.g. use a+ instead of (a+)+.",
        )
    return pattern


def _require_own_category(db: Session, category_id: int, scope: Scope) -> CategoryModel:
    cat = db.query(CategoryModel).filter(
        CategoryModel.id == category_id, CategoryModel.ledger_id == scope.ledger_id
    ).first()
    if not cat:
        raise HTTPException(status_code=404, detail="Category not found.")
    return cat


def create_category_rule(db: Session, payload: CategoryRuleCreate, scope: Scope) -> CategoryRuleModel:
    _require_own_category(db, payload.category_id, scope)
    rule = CategoryRuleModel(
        user_id=scope.user_id,
        ledger_id=scope.ledger_id,
        pattern=_validate_pattern(payload.pattern),
        category_id=payload.category_id,
        # Top priority, same as a learned correction — a rule someone adds
        # by hand here is exactly that, an explicit choice, not a
        # lower-priority default.
        priority=0,
        is_user_defined=True,
    )
    db.add(rule)
    db.commit()
    db.refresh(rule)
    return rule


def update_category_rule(db: Session, rule_id: int, payload: CategoryRuleUpdate, scope: Scope) -> CategoryRuleModel:
    rule = _require_rule(db, rule_id, scope)
    if payload.pattern is not None:
        rule.pattern = _validate_pattern(payload.pattern)
    if payload.category_id is not None:
        new_cat = _require_own_category(db, payload.category_id, scope)
        old_cat = db.query(CategoryModel).filter(CategoryModel.id == rule.category_id).first()
        if old_cat and new_cat.kind != old_cat.kind:
            raise HTTPException(
                status_code=400,
                detail=f"'{new_cat.name}' is a {new_cat.kind} category; this rule is {old_cat.kind}.",
            )
        rule.category_id = payload.category_id
    db.commit()
    db.refresh(rule)
    return rule


def delete_category_rule(db: Session, rule_id: int, scope: Scope) -> None:
    rule = _require_rule(db, rule_id, scope)
    db.delete(rule)
    db.commit()
