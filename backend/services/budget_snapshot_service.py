"""The budget snapshot: the tabular budget-vs-actual comparison.

  - view="month": one calendar month — every budget category's budget (the
    amount in force that month, see budget_service.effective_amount) next to
    its actual spend, plus Trips, Unbudgeted, totals, income, net saved, and
    fixed/variable subtotals.
  - view="year": the ledger's BUDGET YEAR containing that month (Jan-Dec by
    default; configurable, e.g. Jul-Jun), measured up to and including the
    selected month — budget-to-date vs actual-to-date, the full-year budget,
    what's left, and any months with no budget entered.

Spend scope is every account any ledger member can access. Actuals mirror
get_summary's rules (Ignored-style categories excluded, uncategorized kept).
A transaction added to a trip counts under the Trips row, NOT under its
category, so it's never counted twice. Anything not covered by a budget
category that month lands in Unbudgeted, so the total is always the real
total.
"""
from datetime import date
from typing import List

from sqlalchemy import or_
from sqlalchemy.orm import aliased

from core.scope import Scope
from sqlalchemy.orm import Session

from models.budget_category import BudgetCategoryModel
from models.category import CategoryModel
from models.expense_repayment import ExpenseRepaymentModel
from models.ledger import LedgerModel
from models.transaction import TransactionModel
from services import budget_service, carefree_service, spread_service, ledger_service, repayment_service, trip_bucket_service
from services.budget_service import add_months, effective_amount, month_key, month_start

_TYPES = ("fixed", "variable", "unclassified")
_EMPTY_MONTH = {"cats": {}, "trips": 0.0, "income": 0.0, "credits": 0.0, "hysa_from": 0.0, "hysa_to": 0.0,
                "fronted": 0.0, "fronted_cats": {}, "carefree": 0.0, "carefree_funds": []}


def _actuals(db: Session, ledger_id: int, start: date, end: date) -> dict:
    """month_key -> {"cats": {category_id|None: spend}, "trips": spend, "income": total, "credits": total,
    "hysa_from": total, "hysa_to": total, "fronted": total, "fronted_cats": {category_id|None: owed}} for transactions dated in
    [start, end). All figures are positive. Repayments on shared expenses (v0.12.0) are applied: the repaid amount comes off the
    expense's own month and category, and off the month its credit arrived, so Net saved is unchanged and only attribution moves.
    `fronted` is what others still owe on shared expenses (shown on its own in the Money Map, still inside the category spend).
    From v0.16.0 an expense paid from a Carefree fund is left out of its category (`carefree_service.leaving_ids`), and `carefree` is what
    was set aside for the funds that month, a "Carefree" expense of its own, with `carefree_funds` saying which fund and how much."""
    accounts = ledger_service.ledger_account_ids(db, ledger_id)
    excluded = budget_service.excluded_category_ids(db, ledger_id)
    out: dict = {}

    def bucket(d: date) -> dict:
        return out.setdefault(month_key(d), dict(_EMPTY_MONTH, cats={}, fronted_cats={}, carefree_funds=[]))

    spreads = spread_service.spread_map(db, ledger_id)  # spread expenses count as monthly shares, not in the month paid (v0.14.0)
    leaving = carefree_service.leaving_ids(db, ledger_id)  # paid from a Carefree fund: counted when the money was set aside (v0.16.0)
    q = db.query(
        TransactionModel.date, TransactionModel.kind, TransactionModel.category_id,
        TransactionModel.amount, TransactionModel.trip_id, TransactionModel.id,
    ).filter(
        TransactionModel.account_id.in_(accounts),
        TransactionModel.kind.in_(["expense", "income", "credit", "hysa_from", "hysa_to"]),
        TransactionModel.date >= start,
        TransactionModel.date < end,
    )
    if excluded:
        # NOT IN is NULL for category_id IS NULL rows — keep uncategorized.
        q = q.filter(or_(TransactionModel.category_id.is_(None), TransactionModel.category_id.notin_(excluded)))
    for d, kind, category_id, amount, trip_id, txn_id in q.all():
        if kind == "expense" and (txn_id in spreads or txn_id in leaving):
            continue
        b = bucket(d)
        if kind == "income":
            b["income"] += amount
        elif kind == "credit":
            b["credits"] += amount
        elif kind == "hysa_from":
            b["hysa_from"] += amount
        elif kind == "hysa_to":
            b["hysa_to"] += -amount
        elif trip_id is not None:
            b["trips"] += -amount
        else:
            b["cats"][category_id] = b["cats"].get(category_id, 0.0) + (-amount)
    for t, m, share in spread_service.shares_in_window(db, ledger_id, start, end, excluded, spreads):
        if t.id in leaving:
            continue
        b = bucket(m)
        if t.trip_id is not None:
            b["trips"] += share
        else:
            b["cats"][t.category_id] = b["cats"].get(t.category_id, 0.0) + share
    _apply_repayments(db, ledger_id, start, end, excluded, bucket, set(spreads), leaving)
    for m, c in carefree_service.month_charges(db, ledger_id, start, end).items():
        b = bucket(m)
        b["carefree"], b["carefree_funds"] = c["charge"], c["funds"]
    return out


def _apply_repayments(db: Session, ledger_id: int, start: date, end: date, excluded: list, bucket, spread_ids: set = frozenset(),
                      leaving: set = frozenset()) -> None:
    exp, cred = aliased(TransactionModel), aliased(TransactionModel)
    rows = (
        db.query(ExpenseRepaymentModel.amount, exp.date, exp.category_id, exp.trip_id, cred.date, cred.category_id, exp.id)
        .join(exp, exp.id == ExpenseRepaymentModel.expense_id).join(cred, cred.id == ExpenseRepaymentModel.credit_id)
        .filter(ExpenseRepaymentModel.ledger_id == ledger_id).all()
    )
    for amount, exp_date, cat_id, trip_id, cred_date, cred_cat, exp_id in rows:
        if exp_id in leaving:
            continue  # paid from a Carefree fund: neither the expense nor its refund is netted here
        # A spread expense is already counted net of its refunds in every month it covers, so its own month is not reduced again.
        if exp_id not in spread_ids and start <= exp_date < end and (cat_id is None or cat_id not in excluded):
            b = bucket(exp_date)
            if trip_id is not None:
                b["trips"] -= amount
            else:
                b["cats"][cat_id] = b["cats"].get(cat_id, 0.0) - amount
        if start <= cred_date < end and (cred_cat is None or cred_cat not in excluded):
            bucket(cred_date)["credits"] -= amount
    # Money others still owe on shared expenses dated in the window (only when the member said how much they owe).
    accounts = ledger_service.ledger_account_ids(db, ledger_id)
    shared = (
        db.query(TransactionModel)
        .filter(TransactionModel.account_id.in_(accounts), TransactionModel.kind == "expense", TransactionModel.is_shared.is_(True),
                TransactionModel.share_written_off.is_(False), TransactionModel.others_share.isnot(None),
                TransactionModel.date >= start, TransactionModel.date < end).all()
    )
    for e in shared:
        if (e.category_id is not None and e.category_id in excluded) or e.id in leaving:
            continue
        owed = repayment_service.outstanding(e, repayment_service.repaid_for_expense(db, e.id))
        if owed > 0:
            b = bucket(e.date)
            b["fronted"] += owed
            b["fronted_cats"][e.category_id] = b["fronted_cats"].get(e.category_id, 0.0) + owed


def _r(x: float) -> float:
    return round(x, 2)


def _new_totals() -> dict:
    return {t: {"budget": 0.0, "actual": 0.0} for t in _TYPES}


def _finish_totals(by_type: dict) -> dict:
    return {t: {"budget": _r(v["budget"]), "actual": _r(v["actual"])} for t, v in by_type.items()}


def _budget_year_start(ledger: LedgerModel, month: date) -> date:
    sm = ledger.budget_year_start_month
    return date(month.year if month.month >= sm else month.year - 1, sm, 1)


def snapshot(db: Session, scope: Scope, month: date, view: str = "month") -> dict:
    ledger = ledger_service.get_ledger(db, scope.ledger_id)
    trip_bucket_service.reconcile_all(db)  # so the linked bucket's balance below is current
    db.refresh(ledger)
    month = month_start(month)
    bcs: List[BudgetCategoryModel] = (
        db.query(BudgetCategoryModel).filter(BudgetCategoryModel.ledger_id == ledger.id)
        .order_by(BudgetCategoryModel.name.asc()).all()
    )
    amounts = budget_service.load_amounts(db, [bc.id for bc in bcs])
    membership_rows = budget_service.load_membership(db, ledger.id)

    if view == "year":
        year_start = _budget_year_start(ledger, month)
        window = [add_months(year_start, i) for i in range(12)]
        elapsed = [m for m in window if m <= month]
        actuals = _actuals(db, ledger.id, year_start, add_months(month, 1))
    else:
        year_start, window, elapsed = None, [month], [month]
        actuals = _actuals(db, ledger.id, month, add_months(month, 1))

    cat_names: dict = {}

    def name_of(cid):
        if cid is None:
            return "Uncategorized"
        if cid not in cat_names:
            c = db.query(CategoryModel).filter(CategoryModel.id == cid).first()
            cat_names[cid] = c.name if c else "Unknown"
        return cat_names[cid]

    # Per elapsed month: which budget category each spent category rolls into.
    bc_actual = {bc.id: {} for bc in bcs}  # bc.id -> month_key -> spend
    unbudgeted: dict = {}  # category_id|None -> spend over `elapsed`
    trips_actual = 0.0
    income_total = credits_total = hysa_from_total = hysa_to_total = 0.0
    carefree_total, carefree_funds = 0.0, {}
    for m in elapsed:
        data = actuals.get(month_key(m), _EMPTY_MONTH)
        owners = budget_service.members_at(membership_rows, m)
        for cid, spend in data["cats"].items():
            bid = owners.get(cid)
            if bid is None:
                unbudgeted[cid] = unbudgeted.get(cid, 0.0) + spend
            else:
                bc_actual[bid][month_key(m)] = bc_actual[bid].get(month_key(m), 0.0) + spend
        trips_actual += data["trips"]
        income_total += data["income"]
        credits_total += data["credits"]
        hysa_from_total += data["hysa_from"]
        hysa_to_total += data["hysa_to"]
        carefree_total += data["carefree"]
        for f in data["carefree_funds"]:
            agg = carefree_funds.setdefault(f["fund_id"], {"fund_id": f["fund_id"], "name": f["name"], "monthly": 0.0, "extra": 0.0, "spent": 0.0, "charge": 0.0, "overspent": 0.0})
            for k in ("monthly", "extra", "spent", "charge"):
                agg[k] += f[k]
            agg["overspent"] = f["overspent"]  # what is still uncovered at the end of the last month shown

    elapsed_keys = {month_key(e) for e in elapsed}
    by_type = _new_totals()
    rows = []
    missing_union: set = set()
    for bc in bcs:
        entries = amounts[bc.id]
        per_month = []
        for m in window:
            in_elapsed = m in elapsed
            per_month.append({
                "month": month_key(m),
                "budget": effective_amount(entries, m),
                "actual": _r(bc_actual[bc.id].get(month_key(m), 0.0)) if in_elapsed else 0.0,
            })
        type_key = bc.expense_type or "unclassified"
        row = {
            "id": bc.id, "name": bc.name, "icon": bc.icon, "color": bc.color, "expense_type": bc.expense_type,
        }
        if view == "year":
            budget_to_date = sum((p["budget"] or 0.0) for p in per_month if p["month"] in elapsed_keys)
            annual = sum((p["budget"] or 0.0) for p in per_month)
            actual_to_date = sum(p["actual"] for p in per_month)
            budgeted_this_year = any(p["budget"] for p in per_month)
            # A category with no budget anywhere in the year is simply "not
            # set" — only gaps in an otherwise-budgeted year count as missing.
            missing = [p["month"] for p in per_month if p["budget"] is None] if budgeted_this_year else []
            missing_union.update(missing)
            row.update({
                "budget_set": budgeted_this_year,
                "budget_to_date": _r(budget_to_date),
                "actual_to_date": _r(actual_to_date),
                "annual_budget": _r(annual),
                "remaining": _r(annual - actual_to_date) if budgeted_this_year else None,
                "over": budgeted_this_year and actual_to_date > budget_to_date,
                "missing_months": missing,
                "monthly": per_month,
            })
            by_type[type_key]["budget"] += budget_to_date
            by_type[type_key]["actual"] += actual_to_date
        else:
            p = per_month[0]
            budget = p["budget"]
            owners = budget_service.members_at(membership_rows, month)
            row.update({
                "budget": budget,
                "budget_set": budget is not None,
                "actual": p["actual"],
                "remaining": _r(budget - p["actual"]) if budget is not None else None,
                "over": budget is not None and p["actual"] > budget,
                "categories": sorted(name_of(cid) for cid, bid in owners.items() if bid == bc.id),
            })
            by_type[type_key]["budget"] += budget or 0.0
            by_type[type_key]["actual"] += p["actual"]
        rows.append(row)

    unbudgeted_total = sum(unbudgeted.values())
    by_type["unclassified"]["actual"] += trips_actual + unbudgeted_total + carefree_total
    total_actual = sum(r["actual_to_date" if view == "year" else "actual"] for r in rows) + trips_actual + unbudgeted_total + carefree_total
    total_budget = sum(r["budget_to_date" if view == "year" else "budget"] or 0.0 for r in rows)

    result = {
        "view": view,
        "month": month_key(month),
        "month_label": month.strftime("%B %Y"),
        "budget_categories": rows,
        # `bucket`: the linked Travel bucket (None if not linked) — its
        # balance is what's LEFT after ALL trip spend, not just this period's.
        "trips": {"actual": _r(trips_actual), "bucket": trip_bucket_service.snapshot_info(db, ledger)},
        # What was set aside for Carefree funds (top-ups plus money added from income), the one budget line that is not spending itself.
        "carefree": {
            "actual": _r(carefree_total),
            "funds": [{k: (_r(v) if isinstance(v, float) else v) for k, v in f.items()} for f in carefree_funds.values()],
        },
        "unbudgeted": {
            "actual": _r(unbudgeted_total),
            "categories": sorted(
                ({"category_id": cid, "name": name_of(cid), "spent": _r(v)} for cid, v in unbudgeted.items()),
                key=lambda r: -r["spent"],
            ),
        },
        "totals": {
            "budget": _r(total_budget),
            "actual": _r(total_actual),
            "income": _r(income_total),
            "credits": _r(credits_total),
            # income + credits - expenses. HYSA moves are deliberately NOT in here.
            "net_saved": _r(income_total + credits_total - total_actual),
            "hysa_from": _r(hysa_from_total),
            "hysa_to": _r(hysa_to_total),
            # What the checking side carries into next month: saved, plus what came out of the HYSA, minus what went in.
            "next_month_start": _r(income_total + credits_total - total_actual + hysa_from_total - hysa_to_total),
            "by_type": _finish_totals(by_type),
        },
        "ledger": {"id": ledger.id, "budget_year_start_month": ledger.budget_year_start_month},
    }
    if view == "year":
        result["budget_year"] = {
            "start": month_key(window[0]), "end": month_key(window[-1]),
            "label": f"{window[0].strftime('%b %Y')} – {window[-1].strftime('%b %Y')}",
            "months_elapsed": len(elapsed), "months_remaining": 12 - len(elapsed),
        }
        result["missing_months"] = sorted(missing_union)
        result["has_missing_budgets"] = bool(missing_union)
        result["totals"]["annual_budget"] = _r(sum(r["annual_budget"] for r in rows))
        result["totals"]["remaining"] = _r(result["totals"]["annual_budget"] - total_actual)
    return result
