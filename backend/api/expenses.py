from datetime import date
from typing import List, Optional

from fastapi import APIRouter, Depends, File, Form, Query, Response, UploadFile, status
from fastapi.concurrency import run_in_threadpool
from sqlalchemy.orm import Session

from api.imports import read_capped
from core import ignore_rules
from core.scope import Scope
from core.auth_deps import get_scope
from core.database import get_db
from core.trip_detection import detect_booking
from models.category import CategoryModel
from models.transaction import TransactionModel
from schemas.expense import (
    BudgetAmountsUpdate,
    BudgetCategoryCreate,
    BudgetCategoryUpdate,
    LedgerUpdate,
    TripBucketLink,
    CategoryCreate,
    CategoryRuleCreate,
    CategoryRuleUpdate,
    DescriptionRuleCreate,
    DescriptionRuleUpdate,
    IgnoreDescriptionRequest,
    PlaidCategoryApply,
    RecurringDismissRequest,
    TransactionBulkDelete,
    TransactionCreate,
    TransactionUpdate,
)
from services import card_payment_service, name_tidy_service
from services import budget_service, budget_snapshot_service, description_rule_service, ledger_service, trip_bucket_service, export_service, expense_import_service, expense_service, plaid_category_service, recurring_service, repayment_service, spread_service
from core import clock

router = APIRouter(prefix="/api/expenses", tags=["expenses"])


def _spread_info(t: TransactionModel, spreads: Optional[dict], repaid: Optional[dict]) -> Optional[dict]:
    """The plan of a spread expense (so the list can badge it without another request), else None."""
    s = (spreads or {}).get(t.id)
    if s is None or t.kind != "expense":
        return None
    net = max(abs(t.amount) - (repaid or {}).get(t.id, 0.0), 0.0)
    shares = spread_service.split(net, s.months)
    return {"start_month": s.start_month.strftime("%Y-%m"), "months": s.months, "monthly": shares[0]}


def _txn_dict(t: TransactionModel, repaid: Optional[dict] = None, allocated: Optional[dict] = None, spreads: Optional[dict] = None) -> dict:
    return {
        "id": t.id,
        "account_id": t.account_id,
        # The card/account the purchase was made on — shown next to the
        # category so a list mixing several cards stays readable.
        "account_name": t.account.name if t.account else None,
        "date": t.date.isoformat() if t.date else None,
        # The day a bank-synced charge settled, when it differs from `date` (the purchase day); else null.
        "posted_date": t.posted_date.isoformat() if t.posted_date and t.posted_date != t.date else None,
        "description": t.description,
        # The bank's wording, when a rename rule or an edit changed `description` (else null).
        "original_description": t.original_description,
        "amount": t.amount,
        "kind": t.kind,
        "category_id": t.category_id,
        "category_name": t.category.name if t.category else None,
        "source": t.source,
        "trip_id": t.trip_id,
        "trip_name": t.trip.name if t.trip else None,
        "carefree": t.carefree_fund_id is not None,
        "carefree_fund_id": t.carefree_fund_id,
        "carefree_fund_name": t.carefree_fund.name if getattr(t, "carefree_fund", None) else None,
        "spread": _spread_info(t, spreads, repaid),
        "is_shared": bool(t.is_shared),
        "others_share": t.others_share,
        "share_written_off": bool(t.share_written_off),
        # What has been repaid on a shared expense / matched from a credit, so the list can say so without another request.
        "repaid": round((repaid or {}).get(t.id, 0.0), 2) if t.kind == "expense" else None,
        "allocated": round((allocated or {}).get(t.id, 0.0), 2) if t.kind == "credit" else None,
        # Only computed for untagged rows — powers the "create a trip?"
        # prompt on the Expenses tab; once a transaction is on a trip there's
        # nothing left to prompt for.
        "booking_hint": detect_booking(t.description, t.raw_mcc) if t.trip_id is None else None,
    }


def _cat_dict(c: CategoryModel) -> dict:
    return {
        "id": c.id,
        "name": c.name,
        "kind": c.kind,
        "icon": c.icon,
        "color": c.color,
        "is_system": bool(c.is_system),
        "is_excluded_from_totals": bool(c.is_excluded_from_totals),
    }


@router.post("/import")
async def import_expenses(
    account_id: int = Form(...),
    apply: bool = Form(True),
    month_start: Optional[date] = Form(None),
    month_end: Optional[date] = Form(None),
    accept_unverified: bool = Form(False),
    section: Optional[int] = Form(None),
    file: UploadFile = File(...),
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Import a CSV/OFX/PDF statement (any bank, credit card or checking).
    Set apply=false to preview without writing anything. month_start/
    month_end (inclusive) scope the import to one calendar month — pass both
    when the statement's billing cycle doesn't line up with the calendar, so
    the user picks which month this import counts toward."""
    content = await read_capped(file)
    # Statement parsing (CSV/OFX/PDF) is synchronous and can be slow; running it
    # inline here would block the single-threaded event loop for every other
    # in-flight request. Offload to FastAPI's threadpool instead.
    return await run_in_threadpool(
        expense_import_service.import_expenses,
        db, account_id=account_id, filename=file.filename, content_bytes=content, apply=apply,
        month_start=month_start, month_end=month_end, scope=scope, accept_unverified=accept_unverified, section=section,
    )


@router.post("/transactions", status_code=status.HTTP_201_CREATED)
def create_transaction(
    payload: TransactionCreate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    txn = expense_service.create_manual_transaction(db, payload, scope)
    return _txn_dict(txn)


@router.get("/transactions")
def get_transactions(
    account_id: Optional[List[int]] = Query(None),
    category_id: Optional[List[int]] = Query(None),
    kind: Optional[str] = None,
    start: Optional[date] = None,
    end: Optional[date] = None,
    search: Optional[str] = None,
    limit: int = 100,
    offset: int = 0,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    rows = expense_service.list_transactions(
        db, scope=scope, account_ids=account_id, category_ids=category_id, kind=kind,
        start=start, end=end, search=search, limit=limit, offset=offset,
    )
    repaid = repayment_service.repaid_map(db, scope.ledger_id)
    allocated = repayment_service.allocated_map(db, scope.ledger_id)
    spreads = spread_service.spread_map(db, scope.ledger_id)
    return [_txn_dict(t, repaid, allocated, spreads) for t in rows]


@router.get("/export/count")
def get_export_count(
    account_id: Optional[List[int]] = Query(None),
    category_id: Optional[List[int]] = Query(None),
    kind: Optional[str] = None,
    start: Optional[date] = None,
    end: Optional[date] = None,
    search: Optional[str] = None,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """How many transactions the same filters would export — the confirmation
    line on the Export screen, before downloading."""
    return {"count": export_service.count_export(
        db, scope, account_ids=account_id, category_ids=category_id, kind=kind,
        start=start, end=end, search=search,
    )}


@router.get("/export")
def export_transactions(
    account_id: Optional[List[int]] = Query(None),
    category_id: Optional[List[int]] = Query(None),
    kind: Optional[str] = None,
    start: Optional[date] = None,
    end: Optional[date] = None,
    search: Optional[str] = None,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Your own transactions as a CSV file, same filters as the Expenses tab."""
    csv_text = export_service.export_transactions_csv(
        db, scope, account_ids=account_id, category_ids=category_id, kind=kind,
        start=start, end=end, search=search,
    )
    filename = f"moneyman-transactions-{clock.today().isoformat()}.csv"
    return Response(
        content=csv_text,
        media_type="text/csv",
        headers={"Content-Disposition": f'attachment; filename="{filename}"'},
    )


@router.patch("/transactions/{transaction_id}")
def patch_transaction(
    transaction_id: int,
    payload: TransactionUpdate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    txn = expense_service.update_transaction(db, transaction_id, payload, scope)
    return _txn_dict(txn, repayment_service.repaid_map(db, scope.ledger_id), repayment_service.allocated_map(db, scope.ledger_id),
                     spread_service.spread_map(db, scope.ledger_id))


@router.delete("/transactions")
def delete_transactions(
    payload: TransactionBulkDelete,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Bulk delete, used by the search + multi-select UI. A DELETE with a
    JSON body (ids to remove) rather than one call per id, since the whole
    point is deleting many at once after a single confirmation."""
    deleted = expense_service.delete_transactions(db, payload.ids, scope)
    return {"deleted": deleted}


@router.get("/card-payments")
def card_payments(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Each card's balance and the payments to it, paired with the bank side."""
    return card_payment_service.overview(db, scope)


@router.get("/summary")
def get_summary(
    account_id: Optional[List[int]] = Query(None),
    category_id: Optional[List[int]] = Query(None),
    start: Optional[date] = None,
    end: Optional[date] = None,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return expense_service.get_summary(
        db, scope=scope, start=start, end=end, account_ids=account_id, category_ids=category_id,
    )


@router.get("/plaid-categories")
def list_plaid_category_groups(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """The Plaid categories found in the user's synced transactions, with
    counts, sample merchants, the destination already chosen (if any) and a
    suggestion — the data behind the Auto-categorize screen."""
    return plaid_category_service.list_groups(db, scope)


@router.post("/plaid-categories")
def apply_plaid_category_mappings(
    payload: PlaidCategoryApply,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Save Plaid-category -> own-category choices and file the matching
    uncategorized transactions (never overwriting an existing category)."""
    return plaid_category_service.apply_mappings(db, scope, payload.choices)


@router.get("/categories")
def get_categories(
    kind: Optional[str] = None,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return [_cat_dict(c) for c in expense_service.list_categories(db, scope, kind=kind)]


@router.post("/categories", status_code=status.HTTP_201_CREATED)
def create_category(
    payload: CategoryCreate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    cat = expense_service.create_category(db, payload, scope)
    return _cat_dict(cat)


def _rule_dict(r) -> dict:
    return {
        "id": r.id,
        "pattern": r.pattern,
        "category_id": r.category_id,
        "category_name": r.category.name if r.category else None,
        "kind": r.category.kind if r.category else None,
        "color": r.category.color if r.category else None,
        "priority": r.priority,
        "is_user_defined": bool(r.is_user_defined),
    }


@router.get("/category-rules")
def list_category_rules(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Every merchant-pattern rule the categorizer checks (seeded and
    learned-from-correction alike), in the order they're tried."""
    return [_rule_dict(r) for r in expense_service.list_category_rules(db, scope)]


@router.post("/category-rules", status_code=status.HTTP_201_CREATED)
def create_category_rule(
    payload: CategoryRuleCreate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return _rule_dict(expense_service.create_category_rule(db, payload, scope))


@router.put("/category-rules/{rule_id}")
def update_category_rule(
    rule_id: int,
    payload: CategoryRuleUpdate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return _rule_dict(expense_service.update_category_rule(db, rule_id, payload, scope))


@router.delete("/category-rules/{rule_id}")
def delete_category_rule(
    rule_id: int,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    expense_service.delete_category_rule(db, rule_id, scope)
    return {"deleted": True}


# ── tidy existing names (v0.13.0) ────────────────────────────────────────────

@router.get("/tidy-names/preview")
def preview_tidy_names(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """How many EXISTING lines would get a readable name, with a few before/after examples. Writes nothing."""
    return name_tidy_service.preview(db, scope)


@router.post("/tidy-names")
def tidy_names(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Give existing, untouched lines a readable name. The bank's wording is kept as `original_description`."""
    return {"renamed": name_tidy_service.apply(db, scope)}


# ── rename rules (v0.10.3) ───────────────────────────────────────────────────

@router.get("/description-rules")
def list_description_rules(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return [description_rule_service.rule_dict(r) for r in description_rule_service.list_rules(db, scope)]


@router.get("/description-rules/preview")
def preview_description_rule(match_text: str, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """How many EXISTING transactions a match text would rename (for the "apply to existing" checkbox)."""
    return description_rule_service.preview(db, scope, match_text)


@router.post("/description-rules", status_code=status.HTTP_201_CREATED)
def create_description_rule(
    payload: DescriptionRuleCreate, db: Session = Depends(get_db), scope: Scope = Depends(get_scope),
):
    rule, updated = description_rule_service.create_rule(
        db, scope, payload.match_text, payload.new_name, payload.category_id,
        payload.apply_to_existing, payload.replace_conflicts,
    )
    return {**description_rule_service.rule_dict(rule), "updated_count": updated}


@router.put("/description-rules/{rule_id}")
def update_description_rule(
    rule_id: int, payload: DescriptionRuleUpdate, db: Session = Depends(get_db), scope: Scope = Depends(get_scope),
):
    rule, updated = description_rule_service.update_rule(
        db, scope, rule_id, payload.match_text, payload.new_name, payload.category_id, payload.clear_category,
        payload.apply_to_existing, payload.replace_conflicts,
    )
    return {**description_rule_service.rule_dict(rule), "updated_count": updated}


@router.delete("/description-rules/{rule_id}")
def delete_description_rule(rule_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    description_rule_service.delete_rule(db, scope, rule_id)
    return {"deleted": True}


@router.get("/transactions/{transaction_id}/rules")
def rules_for_transaction(transaction_id: int, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """The rename rules that match this transaction's original wording (the sheet's "Edit rule")."""
    return [description_rule_service.rule_dict(r)
            for r in description_rule_service.rules_matching_transaction(db, scope, transaction_id)]


@router.get("/recurring")
def get_recurring(
    kind: str = "expense",
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Subscriptions and bills detected from the user's own transaction
    history — same merchant, a consistent amount, a regular interval, at
    least twice. Nothing here is stored except a dismissal, if any."""
    return recurring_service.detect_recurring(db, scope, kind=kind)


@router.post("/recurring/dismiss", status_code=status.HTTP_201_CREATED)
def dismiss_recurring(
    payload: RecurringDismissRequest,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Mark a detected merchant as not actually recurring — a false match,
    not a real cancellation — so it stops appearing. Idempotent."""
    recurring_service.dismiss_recurring(db, scope, payload.merchant_normalized, payload.kind)
    return {"dismissed": True}


@router.delete("/recurring/dismiss")
def undismiss_recurring(
    merchant_normalized: str,
    kind: str = "expense",
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    recurring_service.undismiss_recurring(db, scope, merchant_normalized, kind)
    return {"dismissed": False}


@router.get("/budgets")
def get_budgets(
    account_id: Optional[List[int]] = Query(None),
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Every budget category (e.g. "Food"), each rolling up one or more of
    the user's real expense categories, with this calendar month's spend and
    a limit where one is set — plus any expense category not yet assigned to
    one. `account_id` narrows the spend scope the same way it does on the
    transaction list — omit it to use every account the caller can access."""
    return budget_service.list_budget_categories(db, scope, account_ids=account_id)


@router.get("/budgets/snapshot")
def get_budget_snapshot(
    month: Optional[str] = Query(None, description="YYYY-MM; default this month. For view=year, any month in the budget year."),
    view: str = Query("month", pattern="^(month|year)$"),
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """The budget-vs-actual table for one month, or for the ledger's budget
    year up to and including `month`."""
    target = budget_service.parse_month(month) if month else budget_service.month_start(clock.today())
    return budget_snapshot_service.snapshot(db, scope, target, view)


@router.post("/budgets", status_code=status.HTTP_201_CREATED)
def create_budget_category(
    payload: BudgetCategoryCreate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return budget_service.create_budget_category(
        db, scope, payload.name, payload.icon, payload.color, payload.monthly_limit, payload.category_ids,
        expense_type=payload.expense_type,
        effective_month=budget_service.parse_month(payload.effective_month) if payload.effective_month else None,
    )


@router.put("/budgets/{budget_category_id}")
def update_budget_category(
    budget_category_id: int,
    payload: BudgetCategoryUpdate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    return budget_service.update_budget_category(
        db, scope, budget_category_id, payload.name, payload.icon, payload.color,
        payload.monthly_limit, payload.category_ids, clear_limit=payload.clear_limit,
        expense_type=payload.expense_type, clear_expense_type=payload.clear_expense_type,
        effective_month=budget_service.parse_month(payload.effective_month) if payload.effective_month else None,
        apply_to=payload.scope,
    )


@router.put("/budgets/{budget_category_id}/amounts")
def set_budget_amounts(
    budget_category_id: int,
    payload: BudgetAmountsUpdate,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Set a budget category's amount for one or more months (each with an
    'only this month' / 'this month onwards' scope) — also what the "fill in
    missing months" flow calls."""
    return budget_service.set_amounts(db, scope, budget_category_id, [e.model_dump() for e in payload.entries])


@router.get("/ledger")
def get_ledger(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """The caller's ledger: its members and budget-year setting."""
    return ledger_service.view(db, scope)


@router.put("/ledger")
def update_ledger(payload: LedgerUpdate, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    return ledger_service.update_settings(db, scope, payload.budget_year_start_month)


@router.get("/ledger/trip-bucket")
def get_trip_bucket(db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """The bucket trip spend is deducted from (if linked) and every bucket
    that could be linked."""
    return trip_bucket_service.link_view(db, scope)


@router.get("/ledger/trip-bucket/preview")
def preview_trip_bucket(
    bucket_id: Optional[int] = Query(None, description="Bucket to link; omit to preview unlinking."),
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """What linking (or unlinking) would do to the bucket's balance — nothing is changed."""
    return trip_bucket_service.preview(db, scope, bucket_id)


@router.put("/ledger/trip-bucket")
def set_trip_bucket(payload: TripBucketLink, db: Session = Depends(get_db), scope: Scope = Depends(get_scope)):
    """Link a bucket (deducts ALL existing trip spend from it now; every future
    trip expense is deducted as it's recorded) or unlink with `bucket_id: null`
    (refunds everything deducted)."""
    return trip_bucket_service.set_link(db, scope, payload.bucket_id)


@router.delete("/budgets/{budget_category_id}")
def delete_budget_category(
    budget_category_id: int,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    budget_service.delete_budget_category(db, scope, budget_category_id)
    return {"deleted": True}


@router.post("/ignore-description", status_code=status.HTTP_201_CREATED)
def ignore_description(
    payload: IgnoreDescriptionRequest,
    db: Session = Depends(get_db),
    scope: Scope = Depends(get_scope),
):
    """Mark a statement line's description as 'not a real transaction' —
    e.g. a mis-parsed summary field like "Available Credit" that the
    built-in boilerplate filter didn't already catch. Applies to this
    import's remaining preview immediately, and to every future import,
    without needing to be re-flagged."""
    ignore_rules.add_ignore_rule(db, payload.description, scope)
    return {"status": "ok"}
