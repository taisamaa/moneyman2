"""Budget categories: a ledger-defined spending bucket (e.g. "Food") with a
per-month budget, rolling up spend from one or more of the ledger members'
real expense CATEGORIES (Groceries, Eating Out, Food Delivery, ...).
Deliberately a separate concept from those transaction categories — the app
keeps them split for rules/reporting reasons the budgeting UI doesn't care
about, so a budget needs its own grouping layer rather than forcing a 1:1
limit onto each one (the v1 shape this replaces — see decisions.md).

Two things are effective-dated (v0.10.1), each with an "only this month" /
"this month onwards" scope on every edit:
  - a budget category's AMOUNT (BudgetAmountModel) — carries forward until
    the next row; NULL = explicitly not set (0 is stored as NULL);
  - a budget category's MEMBER categories (BudgetCategoryMemberModel's
    start_month/end_month range) — so a category joining "Groceries" in
    September doesn't rewrite August.

Also separate from Buckets — a Bucket is a savings-goal ALLOCATION a
deposit actually routes money INTO; a budget just watches spend against a
number, no money moves anywhere. The monthly table / yearly snapshot lives
in budget_snapshot_service.py.
"""
from datetime import date
from typing import List, Optional

from fastapi import HTTPException
from sqlalchemy import or_

from core.scope import Scope
from sqlalchemy.orm import Session

from models.budget_category import BudgetAmountModel, BudgetCategoryMemberModel, BudgetCategoryModel
from models.category import CategoryModel
from models.transaction import TransactionModel
from services import ledger_service, repayment_service
from core import clock

# >=100% of the limit is over; >=this fraction is "close" — a lighter
# adaptation of YNAB's red/yellow, not a copy (YNAB's yellow means
# "underfunded", a different concept — this is purely %-of-limit-spent).
_WARNING_FRACTION = 0.85

SCOPES = ("this_month", "onwards")
EXPENSE_TYPES = ("fixed", "variable")


# ── month helpers ────────────────────────────────────────────────────────────

def month_start(d: date) -> date:
    return date(d.year, d.month, 1)


def add_months(d: date, n: int) -> date:
    idx = d.year * 12 + (d.month - 1) + n
    return date(idx // 12, idx % 12 + 1, 1)


def parse_month(value: str) -> date:
    """'YYYY-MM' -> the 1st of that month."""
    try:
        year, month = value.split("-")
        return date(int(year), int(month), 1)
    except (ValueError, AttributeError):
        raise HTTPException(status_code=400, detail=f"Invalid month '{value}' — expected YYYY-MM.")


def month_key(d: date) -> str:
    return f"{d.year:04d}-{d.month:02d}"


def _month_bounds(today: Optional[date] = None) -> tuple:
    start = month_start(today or clock.today())
    return start, add_months(start, 1)


# ── effective-dated amounts ──────────────────────────────────────────────────

def load_amounts(db: Session, budget_category_ids: List[int]) -> dict:
    """budget_category_id -> [(effective_month, amount|None)] sorted ascending."""
    out: dict = {bid: [] for bid in budget_category_ids}
    if not budget_category_ids:
        return out
    rows = (
        db.query(BudgetAmountModel)
        .filter(BudgetAmountModel.budget_category_id.in_(budget_category_ids))
        .order_by(BudgetAmountModel.effective_month.asc())
        .all()
    )
    for r in rows:
        out[r.budget_category_id].append((r.effective_month, r.amount))
    return out


def effective_amount(entries: list, month: date) -> Optional[float]:
    """The amount in force for `month`: the latest entry at or before it.
    None = no entry covers it, or the covering entry is an explicit
    "not set". (Zero never appears — it's stored as None.)"""
    amount = None
    for eff, amt in entries:
        if eff > month:
            break
        amount = amt
    return amount


def set_amount(db: Session, bc: BudgetCategoryModel, month: date, amount: Optional[float], scope: str) -> None:
    """Set `bc`'s budget for `month`. `amount` None or 0 = not set.
    scope 'onwards': applies from `month` until the next explicit entry.
    scope 'this_month': applies to `month` only — the month after gets a row
    restoring whatever was in force for it before, so it isn't dragged along.
    Does not commit."""
    if scope not in SCOPES:
        raise HTTPException(status_code=400, detail=f"scope must be one of {list(SCOPES)}.")
    if amount is not None and amount < 0:
        raise HTTPException(status_code=400, detail="Budget can't be negative.")
    if not amount:
        amount = None
    month = month_start(month)
    nxt = add_months(month, 1)
    rows = {r.effective_month: r for r in db.query(BudgetAmountModel).filter(
        BudgetAmountModel.budget_category_id == bc.id)}
    entries = sorted((m, r.amount) for m, r in rows.items())
    prev_next = effective_amount(entries, nxt)

    def upsert(m: date, a: Optional[float]) -> None:
        if m in rows:
            rows[m].amount = a
        else:
            rows[m] = BudgetAmountModel(budget_category_id=bc.id, effective_month=m, amount=a)
            db.add(rows[m])

    if month not in rows and effective_amount(entries, month) == amount:
        pass  # already in force — don't write a redundant row
    else:
        upsert(month, amount)
    if scope == "this_month" and nxt not in rows and prev_next != amount:
        upsert(nxt, prev_next)


# ── date-ranged membership ───────────────────────────────────────────────────

def _covers(row: BudgetCategoryMemberModel, month: date) -> bool:
    return (row.start_month is None or row.start_month <= month) and (row.end_month is None or month < row.end_month)


def _overlaps(row: BudgetCategoryMemberModel, lo: date, hi: Optional[date]) -> bool:
    """Does the row's [start, end) intersect [lo, hi)? (None hi = forever.)"""
    return (hi is None or row.start_month is None or row.start_month < hi) and (
        row.end_month is None or row.end_month > lo)


def load_membership(db: Session, ledger_id: int) -> List[BudgetCategoryMemberModel]:
    return (
        db.query(BudgetCategoryMemberModel)
        .join(BudgetCategoryModel, BudgetCategoryMemberModel.budget_category_id == BudgetCategoryModel.id)
        .filter(BudgetCategoryModel.ledger_id == ledger_id)
        .all()
    )


def members_at(rows: List[BudgetCategoryMemberModel], month: date) -> dict:
    """category_id -> budget_category_id, for `month`."""
    return {r.category_id: r.budget_category_id for r in rows if _covers(r, month)}


def _set_presence(db: Session, bc_id: int, category_id: int, lo: date, hi: Optional[date], present: bool) -> None:
    """Make `category_id` a member of `bc_id` (or not) across exactly [lo, hi),
    leaving every other month untouched: cut the range out of any existing
    row, then re-add it if `present`. Does not commit."""
    rows = db.query(BudgetCategoryMemberModel).filter(
        BudgetCategoryMemberModel.budget_category_id == bc_id,
        BudgetCategoryMemberModel.category_id == category_id,
    ).all()
    for r in rows:
        if not _overlaps(r, lo, hi):
            continue
        keeps_left = r.start_month is None or r.start_month < lo
        keeps_right = hi is not None and (r.end_month is None or r.end_month > hi)
        old_end = r.end_month
        if keeps_left:
            r.end_month = lo
            if keeps_right:
                db.add(BudgetCategoryMemberModel(
                    budget_category_id=bc_id, category_id=category_id, start_month=hi, end_month=old_end))
        elif keeps_right:
            r.start_month = hi
        else:
            db.delete(r)
    if present:
        db.add(BudgetCategoryMemberModel(
            budget_category_id=bc_id, category_id=category_id, start_month=lo, end_month=hi))
    db.flush()
    _merge_adjacent(db, bc_id, category_id)


def _merge_adjacent(db: Session, bc_id: int, category_id: int) -> None:
    rows = sorted(
        db.query(BudgetCategoryMemberModel).filter(
            BudgetCategoryMemberModel.budget_category_id == bc_id,
            BudgetCategoryMemberModel.category_id == category_id,
        ).all(),
        key=lambda r: (r.start_month or date.min),
    )
    prev = None
    for r in rows:
        if prev is None:
            prev = r
        elif prev.end_month is None:
            db.delete(r)  # prev is open-ended, so r is already covered
        elif r.start_month is not None and prev.end_month >= r.start_month:
            prev.end_month = None if r.end_month is None else max(prev.end_month, r.end_month)
            db.delete(r)
        else:
            prev = r
    db.flush()


def set_members(db: Session, ledger_id: int, bc: BudgetCategoryModel, category_ids: List[int],
                month: date, scope: str) -> None:
    """Make `category_ids` the exact member set of `bc` from `month` — for
    that month only ('this_month') or for every month from it on ('onwards').
    Months outside that window keep their existing membership. Rejects a
    category another budget category of this ledger already covers anywhere
    in the window. Does not commit."""
    month = month_start(month)
    lo, hi = month, (add_months(month, 1) if scope == "this_month" else None)
    _reject_already_claimed(db, ledger_id, category_ids, bc.id, lo, hi)
    current = {r.category_id for r in db.query(BudgetCategoryMemberModel).filter(
        BudgetCategoryMemberModel.budget_category_id == bc.id)}
    for cid in current | set(category_ids):
        _set_presence(db, bc.id, cid, lo, hi, present=cid in category_ids)


def _reject_already_claimed(db: Session, ledger_id: int, category_ids: List[int], exclude_bc_id: Optional[int],
                            lo: date, hi: Optional[date]) -> None:
    if not category_ids:
        return
    q = (
        db.query(BudgetCategoryMemberModel, BudgetCategoryModel.name)
        .join(BudgetCategoryModel, BudgetCategoryMemberModel.budget_category_id == BudgetCategoryModel.id)
        .filter(BudgetCategoryModel.ledger_id == ledger_id, BudgetCategoryMemberModel.category_id.in_(category_ids))
    )
    if exclude_bc_id is not None:
        q = q.filter(BudgetCategoryMemberModel.budget_category_id != exclude_bc_id)
    for member, name in q.all():
        if _overlaps(member, lo, hi):
            raise HTTPException(
                status_code=400,
                detail=f"One or more categories already belong to the '{name}' budget category for that period — "
                       "remove them there first.",
            )


# ── scoping helpers ──────────────────────────────────────────────────────────

def excluded_category_ids(db: Session, ledger_id: int) -> List[int]:
    """Ignored-style categories of every ledger member — never count toward
    totals (mirrors get_summary's exclusion, widened from one user to the
    ledger since any member may have categorized a shared transaction)."""
    return [
        c.id for c in db.query(CategoryModel.id)
        .filter(CategoryModel.ledger_id == ledger_id,
                CategoryModel.is_excluded_from_totals.is_(True))
        .all()
    ]


def ledger_expense_categories(db: Session, ledger_id: int) -> List[CategoryModel]:
    return (
        db.query(CategoryModel)
        .filter(CategoryModel.ledger_id == ledger_id,
                CategoryModel.kind == "expense", CategoryModel.is_excluded_from_totals.is_(False))
        .all()
    )


def _spent_by_category(db: Session, ledger_id: int, account_ids: Optional[List[int]] = None) -> dict:
    """This month's expense spend, grouped by the transaction's own
    category_id (including `None` for uncategorized). Deliberately unscoped
    by budget-category membership — every dollar in this dict has to be
    accounted for somewhere in the response (a budget category's own total,
    or the unassigned/uncategorized bucket), never silently dropped."""
    accessible = ledger_service.ledger_account_ids(db, ledger_id)
    scope = [a for a in account_ids if a in set(accessible)] if account_ids else accessible
    start, end = _month_bounds()
    excluded = excluded_category_ids(db, ledger_id)
    q = db.query(TransactionModel.category_id, TransactionModel.amount, TransactionModel.id).filter(
        TransactionModel.account_id.in_(scope),
        TransactionModel.kind == "expense",
        TransactionModel.date >= start,
        TransactionModel.date < end,
    )
    if excluded:
        # NOT IN evaluates to NULL (filtered out) for category_id IS NULL
        # rows — explicitly keep uncategorized spend, same as get_summary.
        q = q.filter(or_(
            TransactionModel.category_id.is_(None),
            TransactionModel.category_id.notin_(excluded),
        ))
    from services import carefree_service, spread_service  # local: both import this module's helpers

    spent: dict = {}
    repaid = repayment_service.repaid_map(db, ledger_id)  # the repaid part of a shared expense is not spend (v0.12.0)
    spreads = spread_service.spread_map(db, ledger_id)  # a spread expense counts as this month's share, not the whole charge (v0.14.0)
    leaving = carefree_service.leaving_ids(db, ledger_id)  # paid from a Carefree fund: counted when the money was set aside (v0.16.0)
    for category_id, amount, txn_id in q.all():
        if txn_id in spreads or txn_id in leaving:
            continue
        spent[category_id] = spent.get(category_id, 0.0) + (-amount - repaid.get(txn_id, 0.0))  # expense amounts are negative
    for t, _m, share in spread_service.shares_in_window(db, ledger_id, start, end, excluded, spreads):
        if t.id in leaving:
            continue
        spent[t.category_id] = spent.get(t.category_id, 0.0) + share
    return spent


def list_budget_categories(db: Session, scope: Scope, account_ids: Optional[List[int]] = None) -> dict:
    """The original progress view: THIS calendar month, per budget category."""
    ledger = ledger_service.get_ledger(db, scope.ledger_id)
    today = clock.today()
    this_month = month_start(today)
    budget_categories = (
        db.query(BudgetCategoryModel)
        .filter(BudgetCategoryModel.ledger_id == ledger.id)
        .order_by(BudgetCategoryModel.name.asc())
        .all()
    )
    categories = ledger_expense_categories(db, ledger.id)
    cat_by_id = {c.id: c for c in categories}
    spent = _spent_by_category(db, ledger.id, account_ids)
    amounts = load_amounts(db, [bc.id for bc in budget_categories])

    # A shared account's co-owner may have categorized a transaction under a
    # category that isn't in the ledger's own set — its spend is already
    # counted in `spent` (and therefore in total_spent below). Look those
    # specific categories up too so they get a real name/icon/color in
    # `unassigned` instead of just being invisible line items inside the
    # total (see decisions.md's shared-account category-resolution fix).
    foreign_ids = [cid for cid in spent if cid is not None and cid not in cat_by_id]
    if foreign_ids:
        for c in db.query(CategoryModel).filter(CategoryModel.id.in_(foreign_ids)).all():
            cat_by_id[c.id] = c

    # category_id -> the budget category it belongs to THIS month (at most
    # one — see set_members / _reject_already_claimed).
    membership = members_at(load_membership(db, ledger.id), this_month)
    members_by_budget: dict = {}
    for cid, bid in membership.items():
        members_by_budget.setdefault(bid, []).append(cid)
    claimed_category_ids = set(membership)

    rows = []
    total_budgeted = 0.0
    for bc in budget_categories:
        member_ids = members_by_budget.get(bc.id, [])
        member_views = []
        bc_spent = 0.0
        for cid in member_ids:
            cat = cat_by_id.get(cid)
            if cat is None:
                continue  # excluded-from-totals or otherwise not in the ledger's live set
            cat_spent = round(spent.get(cid, 0.0), 2)
            bc_spent += cat_spent
            member_views.append({
                "category_id": cid, "name": cat.name, "icon": cat.icon, "color": cat.color, "spent": cat_spent,
            })
        member_views.sort(key=lambda r: r["name"].lower())
        limit = effective_amount(amounts[bc.id], this_month)
        if limit is not None:
            total_budgeted += limit
        bc_spent = round(bc_spent, 2)
        pct = round(bc_spent / limit * 100, 1) if limit else None
        status = None
        if limit is not None:
            status = "over" if bc_spent > limit else ("warning" if bc_spent >= limit * _WARNING_FRACTION else "ok")
        rows.append({
            "id": bc.id,
            "name": bc.name,
            "icon": bc.icon,
            "color": bc.color,
            "expense_type": bc.expense_type,
            "monthly_limit": limit,
            "member_categories": member_views,
            "spent": bc_spent,
            "remaining": round(limit - bc_spent, 2) if limit is not None else None,
            "pct": pct,
            "status": status,
        })
    rows.sort(key=lambda r: (r["monthly_limit"] is None and r["spent"] == 0, r["name"].lower()))

    unassigned = [
        {
            "category_id": c.id, "name": c.name, "icon": c.icon, "color": c.color,
            "spent": round(spent.get(c.id, 0.0), 2),
        }
        for c in categories if c.id not in claimed_category_ids
    ] + [
        # A foreign (outside-the-ledger) category never counts as "claimed"
        # by one of this ledger's budget categories, so it always lands here.
        {
            "category_id": cid, "name": cat_by_id[cid].name, "icon": cat_by_id[cid].icon,
            "color": cat_by_id[cid].color, "spent": round(spent.get(cid, 0.0), 2),
        }
        for cid in foreign_ids
    ]
    unassigned.sort(key=lambda r: (-r["spent"], r["name"].lower()))

    # The hero total is ALL of this month's spend in scope — every budget
    # category's own total, PLUS unassigned categories, PLUS uncategorized
    # (category_id IS NULL) and any foreign category — never just the
    # budgeted subset.
    total_spent = sum(spent.values())
    # v0.16.0: what was set aside for Carefree funds this month is an expense of its own (not for a view narrowed to some accounts).
    from services import carefree_service
    charge = {} if account_ids else carefree_service.month_charges(db, ledger.id, this_month, add_months(this_month, 1)).get(this_month, {})
    carefree = {"actual": round(charge.get("charge", 0.0), 2), "funds": charge.get("funds", [])}
    total_spent += carefree["actual"]

    return {
        "budget_categories": rows,
        "unassigned_categories": unassigned,
        "carefree": carefree,
        "total_spent": round(total_spent, 2),
        "total_budgeted": round(total_budgeted, 2),
        "month": today.strftime("%B"),
    }


def _require_budget_category(db: Session, scope: Scope, budget_category_id: int) -> BudgetCategoryModel:
    ledger = ledger_service.get_ledger(db, scope.ledger_id)
    bc = db.query(BudgetCategoryModel).filter(
        BudgetCategoryModel.id == budget_category_id, BudgetCategoryModel.ledger_id == ledger.id,
    ).first()
    if not bc:
        raise HTTPException(status_code=404, detail="Budget category not found.")
    return bc


def _require_ledger_categories(db: Session, ledger_id: int, category_ids: List[int]) -> List[CategoryModel]:
    if not category_ids:
        return []
    found = (
        db.query(CategoryModel)
        .filter(
            CategoryModel.id.in_(category_ids),
            CategoryModel.ledger_id == ledger_id,
            CategoryModel.kind == "expense", CategoryModel.is_excluded_from_totals.is_(False),
        )
        .all()
    )
    missing = set(category_ids) - {c.id for c in found}
    if missing:
        raise HTTPException(status_code=404, detail=f"Category id(s) not found: {sorted(missing)}.")
    return found


def _check_expense_type(expense_type: Optional[str]) -> None:
    if expense_type is not None and expense_type not in EXPENSE_TYPES:
        raise HTTPException(status_code=400, detail=f"expense_type must be one of {list(EXPENSE_TYPES)}.")


def create_budget_category(
    db: Session, scope: Scope, name: str, icon: Optional[str], color: Optional[str],
    monthly_limit: Optional[float], category_ids: Optional[List[int]],
    expense_type: Optional[str] = None, effective_month: Optional[date] = None,
) -> dict:
    """A new budget category. Its members apply from `effective_month` onwards
    — or, when omitted, for ALL months (a brand-new grouping like "Food"
    should pick up its categories' history, not start empty). `monthly_limit`
    (if given) starts at `effective_month`, default this month — amounts are
    never backfilled."""
    ledger = ledger_service.get_ledger(db, scope.ledger_id)
    name = (name or "").strip()
    if not name:
        raise HTTPException(status_code=400, detail="Name cannot be empty.")
    if monthly_limit is not None and monthly_limit <= 0:
        raise HTTPException(status_code=400, detail="Budget must be greater than 0.")
    _check_expense_type(expense_type)
    existing = db.query(BudgetCategoryModel).filter(
        BudgetCategoryModel.ledger_id == ledger.id, BudgetCategoryModel.name == name,
    ).first()
    if existing:
        raise HTTPException(status_code=400, detail=f"A budget category named '{name}' already exists.")

    month = month_start(effective_month or clock.today())
    category_ids = category_ids or []
    _require_ledger_categories(db, ledger.id, category_ids)

    bc = BudgetCategoryModel(
        user_id=scope.user_id, ledger_id=ledger.id, name=name, icon=icon, color=color, expense_type=expense_type,
    )
    db.add(bc)
    db.flush()
    _reject_already_claimed(db, ledger.id, category_ids, None, effective_month and month or date.min, None)
    for cid in category_ids:
        db.add(BudgetCategoryMemberModel(
            budget_category_id=bc.id, category_id=cid, start_month=month if effective_month else None))
    if monthly_limit is not None:
        set_amount(db, bc, month, monthly_limit, "onwards")
    db.commit()
    db.refresh(bc)
    return {"id": bc.id, "name": bc.name}


def update_budget_category(
    db: Session, scope: Scope, budget_category_id: int, name: Optional[str] = None,
    icon: Optional[str] = None, color: Optional[str] = None, monthly_limit: Optional[float] = None,
    category_ids: Optional[List[int]] = None, clear_limit: bool = False,
    expense_type: Optional[str] = None, clear_expense_type: bool = False,
    effective_month: Optional[date] = None, apply_to: str = "onwards",
) -> dict:
    """`monthly_limit`/`clear_limit` and `category_ids` apply to
    `effective_month` (default: this month) per `apply_to` — 'this_month' or
    'onwards'. name/icon/color/expense_type are plain, undated attributes."""
    bc = _require_budget_category(db, scope, budget_category_id)
    if apply_to not in SCOPES:
        raise HTTPException(status_code=400, detail=f"scope must be one of {list(SCOPES)}.")
    month = month_start(effective_month or clock.today())
    if name is not None:
        name = name.strip()
        if not name:
            raise HTTPException(status_code=400, detail="Name cannot be empty.")
        dup = db.query(BudgetCategoryModel).filter(
            BudgetCategoryModel.ledger_id == bc.ledger_id, BudgetCategoryModel.name == name,
            BudgetCategoryModel.id != budget_category_id,
        ).first()
        if dup:
            raise HTTPException(status_code=400, detail=f"A budget category named '{name}' already exists.")
        bc.name = name
    if icon is not None:
        bc.icon = icon
    if color is not None:
        bc.color = color
    if clear_expense_type:
        bc.expense_type = None
    elif expense_type is not None:
        _check_expense_type(expense_type)
        bc.expense_type = expense_type
    if clear_limit:
        set_amount(db, bc, month, None, apply_to)
    elif monthly_limit is not None:
        if monthly_limit <= 0:
            raise HTTPException(status_code=400, detail="Budget must be greater than 0.")
        set_amount(db, bc, month, monthly_limit, apply_to)
    if category_ids is not None:
        _require_ledger_categories(db, bc.ledger_id, category_ids)
        set_members(db, bc.ledger_id, bc, category_ids, month, apply_to)
    db.commit()
    db.refresh(bc)
    return {"id": bc.id, "name": bc.name}


def set_amounts(db: Session, scope: Scope, budget_category_id: int, entries: List[dict]) -> dict:
    """Batch of {month: 'YYYY-MM', amount: float|None, scope} edits, applied
    in order, atomically — used by the "fill in missing months" flow."""
    bc = _require_budget_category(db, scope, budget_category_id)
    for e in entries:
        set_amount(db, bc, parse_month(e["month"]), e.get("amount"), e.get("scope", "this_month"))
        db.flush()
    db.commit()
    return {"id": bc.id, "updated": len(entries)}


def delete_budget_category(db: Session, scope: Scope, budget_category_id: int) -> None:
    bc = _require_budget_category(db, scope, budget_category_id)
    db.delete(bc)  # cascades to its member rows and its dated amounts
    db.commit()
