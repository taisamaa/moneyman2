"""Routing (v0.11.0): how each income is split between goals, what that adds up to per month, and what to change when a goal is short.

An *income stream* is the deposits that go through the same rules:
  - an income source (a named income arriving in one account, e.g. "Sam paycheck"), or
  - "every deposit into an account" — the rules that name no source (how rules worked before v0.11.0).
A deposit recorded as income source S is split by S's rules plus the account's "every deposit" rules, so both count against the
100% cap of S (see bucket_service.validate_percent_caps).

How much an income brings in each month: the source's own `monthly_amount` when the user set one, otherwise what the deposits
recorded in the last 90 days add up to per month. With neither, the amount is unknown and percentage rules have no dollar figure
(fixed-amount rules still do: the amount times how often deposits arrive, one a month when we have not seen any).

Nothing here moves money. `apply_fix` edits rules, the same edit the user could make by hand.
"""
import math
from datetime import date, datetime, time, timedelta
from typing import Dict, List, Optional, Tuple

from fastapi import HTTPException
from sqlalchemy.orm import Session

from core.scope import Scope
from models.account import AccountModel
from models.bucket import BucketAllocationModel, BucketModel
from models.category import CategoryModel
from models.income_source import AccountDepositModel, IncomeSourceModel
from services import bucket_history_service, goal_service
from core import clock

WINDOW_DAYS = 90
DAYS_PER_MONTH = 30.4

# (known monthly dollars or None, deposits per month)
Base = Tuple[Optional[float], float]


def _today(today: Optional[date]) -> date:
    return today or clock.today()


def deposit_base(db: Session, ledger_id: int, account_id: int, source_id: Optional[int], today: date) -> Base:
    """What the deposits recorded in the last 90 days bring in per month. `source_id` None = every deposit into the account."""
    since = datetime.combine(today - timedelta(days=WINDOW_DAYS), time.min)
    q = db.query(AccountDepositModel).filter(
        AccountDepositModel.ledger_id == ledger_id, AccountDepositModel.account_id == account_id,
        AccountDepositModel.created_at >= since)
    if source_id is not None:
        q = q.filter(AccountDepositModel.income_source_id == source_id)
    rows = q.all()
    if not rows:
        return None, 1.0
    first = min(r.created_at for r in rows)
    months = max(1.0, min(3.0, (datetime.combine(today, time.max) - first).days / DAYS_PER_MONTH))
    return sum(r.amount for r in rows) / months, len(rows) / months


def source_base(db: Session, source: IncomeSourceModel, today: date) -> Base:
    monthly, per_month = deposit_base(db, source.ledger_id, source.account_id, source.id, today)
    if source.monthly_amount is not None and source.monthly_amount > 0:
        return float(source.monthly_amount), per_month
    return monthly, per_month


def rule_active(alloc: BucketAllocationModel, today: date) -> bool:
    return not ((alloc.start_date and today < alloc.start_date) or (alloc.end_date and today > alloc.end_date))


def rule_monthly(alloc: BucketAllocationModel, base: Base) -> Optional[float]:
    """Dollars a month this rule sends to its bucket, or None when that depends on an income amount we do not know."""
    monthly, per_month = base
    if alloc.fixed_amount is not None:  # same precedence as the deposit routing: a fixed amount wins over a percentage
        return alloc.fixed_amount * per_month
    if alloc.percentage:
        return None if monthly is None else monthly * alloc.percentage / 100.0
    return 0.0


def _base_for_alloc(db: Session, alloc: BucketAllocationModel, ledger_id: int, today: date, cache: dict) -> Base:
    key = (alloc.account_id, alloc.income_source_id)
    if key not in cache:
        if alloc.income_source_id is not None:
            src = db.query(IncomeSourceModel).filter(IncomeSourceModel.id == alloc.income_source_id).first()
            cache[key] = source_base(db, src, today) if src else (None, 1.0)
        else:
            cache[key] = deposit_base(db, ledger_id, alloc.account_id, None, today)
    return cache[key]


def sources_monthly(db: Session, bucket: BucketModel, today: Optional[date] = None) -> Tuple[float, bool]:
    """(what this bucket's active rules add up to per month, whether every rule had a known amount)."""
    today = _today(today)
    cache: dict = {}
    total, complete = 0.0, True
    for alloc in bucket.allocations:
        if not rule_active(alloc, today):
            continue
        value = rule_monthly(alloc, _base_for_alloc(db, alloc, bucket.ledger_id, today, cache))
        if value is None:
            complete = False
        else:
            total += value
    return round(total, 2), complete


# ---------------------------------------------------------------------------
# Streams
# ---------------------------------------------------------------------------

def _active_buckets(db: Session, ledger_id: int) -> List[BucketModel]:
    return db.query(BucketModel).filter(BucketModel.ledger_id == ledger_id, BucketModel.status == "active").all()


def _rule_dict(alloc: BucketAllocationModel, bucket: BucketModel, base: Base, today: date) -> dict:
    fixed = alloc.fixed_amount is not None
    return {
        "allocation_id": alloc.id, "bucket_id": bucket.id, "bucket_name": bucket.name, "color": bucket.color, "icon": bucket.icon,
        "kind": "$" if fixed else "%", "value": alloc.fixed_amount if fixed else (alloc.percentage or 0),
        "monthly": None if rule_monthly(alloc, base) is None else round(rule_monthly(alloc, base), 2),
        "start_date": alloc.start_date.isoformat() if alloc.start_date else None,
        "end_date": alloc.end_date.isoformat() if alloc.end_date else None, "active": rule_active(alloc, today),
    }


def build_streams(db: Session, scope: Scope, today: Optional[date] = None) -> List[dict]:
    today = _today(today)
    sources = db.query(IncomeSourceModel).filter(IncomeSourceModel.ledger_id == scope.ledger_id).order_by(IncomeSourceModel.name).all()
    accounts = {a.id: a for a in db.query(AccountModel).filter(AccountModel.ledger_id == scope.ledger_id).all()}
    cats = {c.id: c.name for c in db.query(CategoryModel).filter(CategoryModel.ledger_id == scope.ledger_id).all()}
    buckets = {b.id: b for b in _active_buckets(db, scope.ledger_id)}
    allocs = [a for b in buckets.values() for a in b.allocations]

    # Rules that name no source apply to every deposit into their account; an account with no income named gets its own stream.
    any_by_account: Dict[int, List[BucketAllocationModel]] = {}
    by_source: Dict[int, List[BucketAllocationModel]] = {}
    for a in allocs:
        if a.income_source_id is None:
            any_by_account.setdefault(a.account_id, []).append(a)
        else:
            by_source.setdefault(a.income_source_id, []).append(a)

    def finish(stream: dict, base: Base, own: List[BucketAllocationModel], inherited: List[BucketAllocationModel]) -> dict:
        own_rules = [_rule_dict(a, buckets[a.bucket_id], base, today) for a in own]
        inh_rules = [_rule_dict(a, buckets[a.bucket_id], base, today) for a in inherited]
        known = base[0] is not None
        routed_own = sum(r["monthly"] or 0.0 for r in own_rules if r["active"])
        routed_inh = sum(r["monthly"] or 0.0 for r in inh_rules if r["active"])
        routed = routed_own + routed_inh
        stream.update({
            "base_monthly": None if base[0] is None else round(base[0], 2), "base_known": known,
            "deposits_per_month": round(base[1], 2), "rules": own_rules, "inherited_rules": inh_rules,
            "routed_monthly": round(routed, 2),
            "left_monthly": None if not known else round(base[0] - routed, 2),
            "routed_pct": None if not known or base[0] <= 0 else round(routed / base[0] * 100.0, 1),
        })
        stream["status"] = ("unknown" if not known else "over" if routed > base[0] + 0.005
                            else "full" if base[0] > 0 and routed >= base[0] * 0.95 else "ok")
        return stream

    streams: List[dict] = []
    for s in sources:
        acct = accounts.get(s.account_id)
        base = source_base(db, s, today)
        streams.append(finish({
            "key": f"source:{s.id}", "source_id": s.id, "name": s.name, "account_id": s.account_id,
            "account_name": acct.name if acct else "", "income_category_id": s.income_category_id,
            "income_category_name": cats.get(s.income_category_id), "monthly_amount": s.monthly_amount,
        }, base, by_source.get(s.id, []), any_by_account.get(s.account_id, [])))
    # An account that has named incomes already shows these rules under each of them (as inherited rules), and counting its
    # deposits again here would double the income and the amount routed. So this stream is only for accounts with no income named.
    accounts_with_sources = {s.account_id for s in sources}
    for account_id, rules in sorted(any_by_account.items()):
        if account_id in accounts_with_sources:
            continue
        acct = accounts.get(account_id)
        base = deposit_base(db, scope.ledger_id, account_id, None, today)
        streams.append(finish({
            "key": f"account:{account_id}", "source_id": None, "name": f"Every deposit into {acct.name if acct else '?'}",
            "account_id": account_id, "account_name": acct.name if acct else "", "income_category_id": None,
            "income_category_name": None, "monthly_amount": None,
        }, base, rules, []))
    return streams


# ---------------------------------------------------------------------------
# Issues and fixes
# ---------------------------------------------------------------------------

def _stream_for_allocation(streams: List[dict], alloc_id: int) -> Optional[dict]:
    for s in streams:
        if any(r["allocation_id"] == alloc_id for r in s["rules"]):
            return s
    return None


def fix_options(db: Session, scope: Scope, bucket: BucketModel, gap: float, streams: List[dict], today: date) -> List[dict]:
    """Ways to add `gap` dollars a month to `bucket`: raise a rule it already has, or start a rule on an income that has room."""
    options: List[dict] = []
    own_alloc_ids = {a.id for a in bucket.allocations}
    for s in streams:
        base_monthly = s["base_monthly"]
        if base_monthly is None or base_monthly <= 0 or s["left_monthly"] is None:
            continue
        per_month = s["deposits_per_month"] or 1.0
        mine = [r for r in s["rules"] if r["allocation_id"] in own_alloc_ids and r["active"]]
        for r in mine:
            if r["kind"] == "%":
                add = max(1, math.ceil(gap / base_monthly * 100.0))
                gain = base_monthly * add / 100.0
                new_value = int(r["value"]) + add
                title = f"Raise {s['name']} from {int(r['value'])}% to {new_value}%"
            else:
                add = max(1.0, math.ceil(gap / per_month))
                gain = add * per_month
                new_value = r["value"] + add
                title = f"Raise {s['name']} from ${r['value']:g} to ${new_value:g} per deposit"
            if gain <= s["left_monthly"] + 0.005 and (r["kind"] != "%" or new_value <= 100):
                options.append({"kind": "raise", "stream_key": s["key"], "allocation_id": r["allocation_id"],
                                "source_id": s["source_id"], "account_name": s["account_name"], "value_kind": r["kind"],
                                "from_value": r["value"], "to_value": new_value, "monthly_gain": round(gain, 2),
                                "title": title, "detail": f"Adds about ${gain:,.0f} a month. ${s['left_monthly'] - gain:,.0f} a month would still stay in {s['account_name']}."})
        if not mine and s["source_id"] is not None:
            add = max(1, math.ceil(gap / base_monthly * 100.0))
            gain = base_monthly * add / 100.0
            if gain <= s["left_monthly"] + 0.005 and add <= 100:
                options.append({"kind": "new", "stream_key": s["key"], "allocation_id": None, "source_id": s["source_id"],
                                "account_name": s["account_name"], "value_kind": "%", "from_value": None, "to_value": add,
                                "monthly_gain": round(gain, 2), "title": f"Send {add}% of {s['name']} here",
                                "detail": f"Starts a new rule. About ${s['left_monthly']:,.0f} a month of {s['name']} is not routed anywhere yet."})
    options.sort(key=lambda o: (o["kind"] != "raise", o["monthly_gain"]))
    return options[:3]


def build_routing(db: Session, scope: Scope, today: Optional[date] = None) -> dict:
    today = _today(today)
    streams = build_streams(db, scope, today)
    issues: List[dict] = []
    for b in sorted(_active_buckets(db, scope.ledger_id), key=lambda x: x.name):
        total, complete = sources_monthly(db, b, today)
        pace = goal_service.pace_info(
            b, bucket_history_service.list_history(db, b.id), total, complete, today)
        active_rules = [a for a in b.allocations if rule_active(a, today)]
        if not active_rules:
            issues.append({"type": "no_source", "bucket_id": b.id, "title": f"{b.name} has no income source",
                           "detail": "Nothing is being sent to it.", "gap": None, "options": []})
            continue
        needed = pace["needed_per_month"]
        if needed is not None and pace["pace"] not in ("complete", "no_target", "no_date") and complete and total < needed - 1:
            gap = math.ceil(needed - total)
            opts = fix_options(db, scope, b, gap, streams, today)
            issues.append({"type": "short", "bucket_id": b.id, "title": f"{b.name} is ${gap:,} a month short",
                           "detail": f"Sources add ${total:,.0f}. It needs ${needed:,.0f} to finish by {b.target_date.strftime('%b %Y')}.",
                           "gap": gap, "options": opts})
    for s in streams:
        if s["status"] == "over":
            issues.append({"type": "over", "bucket_id": None, "source_id": s["source_id"], "title": f"{s['name']} is over-committed",
                           "detail": "Its rules add up to more than it brings in.", "gap": None, "options": []})
    total_base = sum(s["base_monthly"] or 0.0 for s in streams)
    total_routed = sum(s["routed_monthly"] for s in streams if s["base_known"])
    return {"streams": streams, "issues": issues,
            "summary": {"base_monthly": round(total_base, 2), "routed_monthly": round(total_routed, 2),
                        "routed_pct": None if total_base <= 0 else round(total_routed / total_base * 100.0, 1)}}


def apply_fix(db: Session, scope: Scope, bucket_id: int, option_index: int = 0, today: Optional[date] = None) -> dict:
    """Apply one fix option for a short goal and commit. Returns what changed so the app can offer Undo."""
    from services import bucket_service  # local import: bucket_service uses this module for its pace figures

    today = _today(today)
    bucket = (db.query(BucketModel).filter(BucketModel.id == bucket_id, BucketModel.ledger_id == scope.ledger_id).first())
    if not bucket:
        raise HTTPException(status_code=404, detail="Bucket not found.")
    routing = build_routing(db, scope, today)
    issue = next((i for i in routing["issues"] if i["type"] == "short" and i["bucket_id"] == bucket_id), None)
    if not issue or option_index >= len(issue["options"]):
        raise HTTPException(status_code=400, detail="There is nothing to fix for this goal, or no income has room left.")
    option = issue["options"][option_index]
    before = bucket_service.allocation_snapshot(db, bucket)

    if option["kind"] == "raise":
        alloc = next(a for a in bucket.allocations if a.id == option["allocation_id"])
        new_pct = int(option["to_value"]) if option["value_kind"] == "%" else (alloc.percentage or 0)
        pending = [(a.income_source_id, new_pct if a.id == alloc.id else (a.percentage or 0))
                   for a in bucket.allocations if a.account_id == alloc.account_id]
        bucket_service.validate_percent_caps(db, alloc.account_id, option["account_name"], pending, exclude_bucket_id=bucket.id)
        if option["value_kind"] == "%":
            alloc.percentage = int(option["to_value"])
        else:
            alloc.fixed_amount = float(option["to_value"])
    else:
        src = db.query(IncomeSourceModel).filter(IncomeSourceModel.id == option["source_id"],
                                                 IncomeSourceModel.ledger_id == scope.ledger_id).first()
        if not src:
            raise HTTPException(status_code=404, detail="Income source not found.")
        pending = [(a.income_source_id, a.percentage or 0) for a in bucket.allocations if a.account_id == src.account_id]
        pending.append((src.id, int(option["to_value"])))
        bucket_service.validate_percent_caps(db, src.account_id, option["account_name"], pending, exclude_bucket_id=bucket.id)
        db.add(BucketAllocationModel(user_id=scope.user_id, bucket_id=bucket.id, account_id=src.account_id,
                                     percentage=int(option["to_value"]), income_source_id=src.id))
    db.commit()
    db.refresh(bucket)
    return {"applied": option, "undo": before, "bucket": bucket_service.bucket_response(db, bucket)}
