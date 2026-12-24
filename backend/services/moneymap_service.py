"""The Money Map (v0.12.0): where one period's money went, and each budget category against its budget.

Built on the budget snapshot, so the numbers always agree with it. One response holds:
  - `layers`: the donut: one slice for each budget category that has spending (fixed bills first, then flexible, biggest first; `id`
    "cat:<budget category id>", with `group` "fixed" or "flex"), Trips, one Unbudgeted slice for spending in no budget category, and
    Left over (money in minus spent, only when above zero). Each spending slice is exactly the amount the bars show for it, so the two
    always agree; `spent` is their total. Money in is what actually arrived in the accounts (deposits are net pay, money taken out of
    the HYSA counts as money in). So the slices add up to money in, or to `spent` when more went out than came in (`over_by` is the
    excess and there is no Left over slice). `pct` is each slice's share of the larger of the two.
  - `bars`: budget vs actual per budget category, grouped Fixed / Flexible / Unbudgeted, with an overall verdict. A category over its own
    budget is `covered` while total spending (unbudgeted included) is still within the overall budget, and a real overspend once it is not.

Periods: `month` (one calendar month), `ytd` (the budget year from its start through today) and `year` (the whole budget year, measured
against the full-year budget). A budget year other than the current one is complete, so ytd and year are the same for it.
"""
from datetime import date
from typing import Optional

from fastapi import HTTPException
from sqlalchemy import func
from sqlalchemy.orm import Session

from core.scope import Scope
from models.transaction import TransactionModel
from services import budget_service, ledger_service
from services.budget_service import add_months, month_key, month_start
from services.budget_snapshot_service import _budget_year_start, snapshot
from core import clock

PERIODS = ("month", "ytd", "year")


def _r(x: float) -> float:
    return round(x, 2)


def _first_data_month(db: Session, ledger, today: date) -> date:
    accounts = ledger_service.ledger_account_ids(db, ledger.id)
    first = db.query(func.min(TransactionModel.date)).filter(TransactionModel.account_id.in_(accounts)).scalar() if accounts else None
    return month_start(first or today)


def _first_data_year_start(db: Session, ledger, today: date) -> date:
    return _budget_year_start(ledger, _first_data_month(db, ledger, today))


def moneymap(db: Session, scope: Scope, period: str = "month", month: Optional[date] = None, year: Optional[int] = None,
             today: Optional[date] = None) -> dict:
    if period not in PERIODS:
        raise HTTPException(status_code=400, detail=f"period must be one of {', '.join(PERIODS)}.")
    today = today or clock.today()
    ledger = ledger_service.get_ledger(db, scope.ledger_id)
    cur_start = _budget_year_start(ledger, month_start(today))
    first_start = _first_data_year_start(db, ledger, today)
    years = list(range(min(first_start.year, cur_start.year), cur_start.year + 1))
    # every month from the first one with data to this one (newest last), for the Month view's picker
    months, m = [], min(_first_data_month(db, ledger, today), month_start(today))
    while m <= month_start(today):
        months.append(month_key(m))
        m = add_months(m, 1)

    if period == "month":
        ref = month_start(month or today)
        view, start, end = "month", ref, add_months(ref, 1)
        complete = ref < month_start(today)
        label, sub = ref.strftime("%B %Y"), "This month so far" if not complete else "Complete month"
    else:
        year_start = date(year, ledger.budget_year_start_month, 1) if year is not None else cur_start
        if year_start > cur_start:
            raise HTTPException(status_code=400, detail="That budget year has not started yet.")
        complete = year_start < cur_start
        ref = add_months(year_start, 11) if complete else month_start(today)
        view, start, end = "year", year_start, add_months(ref, 1)
        last = add_months(year_start, 11)
        span = year_start.strftime("%b %Y") + " to " + (last if complete else ref).strftime("%b %Y")
        if period == "ytd" and not complete:
            label, sub = span, "Budget year start to today"
        elif complete:
            label, sub = span, "Complete year"
        else:
            label, sub = span, f"Full-year budget, {(ref.year - year_start.year) * 12 + ref.month - year_start.month + 1} of 12 months spent"

    snap = snapshot(db, scope, ref, view)
    accounts = ledger_service.ledger_account_ids(db, ledger.id)
    excluded = budget_service.excluded_category_ids(db, ledger.id)
    totals = snap["totals"]
    use_annual = period == "year" and not complete

    # --- bars: each budget category against its budget for this period
    groups = {"fixed": [], "flex": [], "unb": []}
    budget_total = 0.0
    spent_total = 0.0
    over_rows = []
    unused = 0.0
    type_of = {}
    for row in snap["budget_categories"]:
        if view == "month":
            budget, actual = row["budget"], row["actual"]
        else:
            budget, actual = (row["annual_budget"] if use_annual else row["budget_to_date"]), row["actual_to_date"]
            if not row["budget_set"]:
                budget = None
        g = "fixed" if row["expense_type"] == "fixed" else "flex"
        type_of[row["id"]] = g
        groups[g].append({"id": row["id"], "name": row["name"], "icon": row["icon"], "color": row["color"],
                          "budget": None if budget is None else _r(budget), "actual": _r(actual)})
        spent_total += actual
        if budget is not None:
            budget_total += budget
            unused += max(budget - actual, 0.0)
            if actual > budget:
                over_rows.append(actual - budget)
    trips = snap["trips"]["actual"]
    if trips:
        groups["flex"].append({"id": None, "name": "Trips", "icon": None, "color": None, "budget": None, "actual": _r(trips)})
        spent_total += trips
    for u in snap["unbudgeted"]["categories"]:
        groups["unb"].append({"id": u["category_id"], "name": u["name"], "icon": None, "color": None, "budget": None, "actual": _r(u["spent"])})
    unb_total = snap["unbudgeted"]["actual"]
    spent_total += unb_total
    # v0.16.0: money set aside for Carefree funds is a bar and a slice of its own (the spending later paid from it is in neither a category
    # nor here: it was counted when it was set aside)
    carefree = snap["carefree"]["actual"]
    if carefree:
        groups["flex"].append({"id": None, "name": "Carefree", "icon": None, "color": None, "budget": None, "actual": _r(carefree), "carefree": True})
        spent_total += carefree
    over_all = spent_total > budget_total + 0.005
    for g in groups.values():
        for c in g:
            c["over"] = c["budget"] is not None and c["actual"] > c["budget"] + 0.005
            c["covered"] = c["over"] and not over_all
        g.sort(key=lambda c: (-(c["actual"] - c["budget"]) if c["budget"] is not None else 0.0, -c["actual"]))
    bars = {
        "groups": [{"id": gid, "name": {"fixed": "Fixed bills", "flex": "Flexible spending", "unb": "Unbudgeted"}[gid],
                    "budget": _r(sum(c["budget"] or 0.0 for c in cats)), "actual": _r(sum(c["actual"] for c in cats)),
                    "categories": cats} for gid, cats in groups.items()],
        "overall": {"budget": _r(budget_total), "spent": _r(spent_total), "diff": _r(budget_total - spent_total), "over": over_all,
                    "unbudgeted": _r(unb_total), "over_categories": len(over_rows), "over_sum": _r(sum(over_rows)), "unused": _r(unused),
                    "basis": "annual" if use_annual else "to_date"},
    }

    # --- donut layers: one slice per bar row that has spending, so the donut and the bars always agree. Budget categories first (fixed
    # bills, then flexible, biggest first), then Trips, then everything in no budget as one Unbudgeted slice. Money in is not a slice:
    # it is what the donut is compared with (`over_by`).
    layers = []
    money_in = totals["income"] + totals["credits"] + totals["hysa_from"]
    denom = max(money_in, spent_total) or 1.0

    unspent = []  # budget categories with nothing spent yet: listed after everything else, with no slice

    def add(lid, name, hint, group, amount, keep_zero=False):
        if amount > 0 or keep_zero:
            (layers if amount > 0 else unspent).append({"id": lid, "name": name, "hint": hint, "group": group, "amount": _r(amount), "pct": _r(amount / denom * 100)})

    for gid in ("fixed", "flex"):
        for c in sorted(groups[gid], key=lambda c: -c["actual"]):
            if c["id"] is None:
                continue  # Trips and Carefree are not budget categories: their own slices below
            add(f"cat:{c['id']}", c["name"],
                ("Fixed bill" if gid == "fixed" else "Flexible") + (f" · budget ${c['budget']:,.2f}" if c["budget"] is not None else " · no budget set"),
                gid, c["actual"], keep_zero=True)
    add("trips", "Trips", "Spending on trips", "flex", trips)
    add("carefree", "Carefree", "Money set aside for Carefree funds", "flex", carefree)
    add("unb", "Unbudgeted", "Spending in no budget category", "unb", unb_total)
    add("left", "Left over", "Came in but not spent", None, money_in - spent_total)
    layers.extend(unspent)  # a category with nothing spent yet still gets its legend row, so a new one shows up right away
    over_by = max(spent_total - money_in, 0.0) + 0.0  # + 0.0 turns -0.0 into 0.0

    return {
        "period": period, "label": label, "sub": sub, "complete": complete, "month": month_key(ref), "year": start.year if view == "year" else None,
        "years": years, "months": months, "budget_year_start_month": ledger.budget_year_start_month,
        "money_in": {"total": _r(money_in), "income": _r(totals["income"]),
                     "credits": _r(totals["credits"]), "funded_from_savings": _r(totals["hysa_from"])},
        "layers": layers, "spent": _r(spent_total), "over_by": _r(over_by),
        "strip": {"net_saved": totals["net_saved"], "next_month_start": totals["next_month_start"],
                  "hysa_from": totals["hysa_from"], "hysa_to": totals["hysa_to"]},
        "bars": bars,
    }
