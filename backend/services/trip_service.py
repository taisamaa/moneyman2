"""Trip CRUD, auto-association of transactions by date+account scope (or, once
a trip has a location set, by location too — see find_active_trip_for below),
and trip-scoped spend summaries. See docs/FEATURE_BACKLOG.md for the feature
description and .claude/context/decisions.md for the design tradeoffs
(overlapping trips, widen-vs-narrow scope asymmetry).
"""

import re
from datetime import date as date_type, timedelta
from typing import List, Optional

from fastapi import HTTPException
from sqlalchemy import or_

from core.scope import Scope
from sqlalchemy.orm import Session

from models.account import AccountModel
from models.category import CategoryModel
from models.trip import TripAccountModel, TripModel
from models.transaction import TransactionModel
from schemas.trip import TripCreate, TripUpdate
from services import ledger_service


def _require_accounts(db: Session, account_ids: List[int], scope: Scope) -> List[AccountModel]:
    if not account_ids:
        raise HTTPException(status_code=400, detail="A trip needs at least one account.")
    accessible_ids = ledger_service.account_ids(db, scope)
    accounts = (
        db.query(AccountModel)
        .filter(AccountModel.id.in_(account_ids), AccountModel.id.in_(accessible_ids))
        .all()
    )
    if len(accounts) != len(set(account_ids)):
        raise HTTPException(status_code=404, detail="One or more accounts not found.")

    return accounts


def user_can_access_trip(db: Session, trip_id: int, scope: Scope) -> bool:
    """A trip belongs to a ledger, and every one of its accounts is one of that
    ledger's accounts (enforced when the trip is saved) — so a member of the
    ledger can see it, and nobody else can."""
    return db.query(TripModel.id).filter(
        TripModel.id == trip_id, TripModel.ledger_id == scope.ledger_id).first() is not None


def _require_trip(db: Session, trip_id: int, scope: Scope) -> TripModel:
    if not user_can_access_trip(db, trip_id, scope):
        raise HTTPException(status_code=404, detail="Trip not found.")
    return db.query(TripModel).filter(TripModel.id == trip_id).first()


def _location_matches(
    trip_location_lower: str,
    location_city: Optional[str],
    location_region: Optional[str],
    description: Optional[str],
) -> bool:
    """Best-effort text match between a trip's free-text `location` and
    whatever location signal a transaction has. There's no geocoding here —
    for Plaid-synced rows, location_city/location_region come straight from
    Plaid's own transaction data; for manual entries and statement imports
    (which have no structured location at all), this falls back to checking
    whether the trip's location shows up in the transaction description (e.g.
    a card statement line like "HOTEL DE PARIS FR").

    The trip's location is tokenized (split on commas/whitespace) rather than
    matched as one literal string — a user typing "Tokyo, Japan" should still
    match a description of "TOKYO STATION KIOSK", which doesn't contain the
    exact substring "tokyo, japan". Tokens under 3 characters are dropped to
    cut down on noise (e.g. "St" from "St. Louis"). This is inherently a
    fuzzy heuristic, not real geocoding — a common city name can produce a
    false-positive match against an unrelated transaction; accepted as a
    known limitation of a text-only signal.
    """
    if not trip_location_lower:
        return False
    haystack = " ".join(p for p in (location_city, location_region, description) if p).lower()
    if not haystack:
        return False
    tokens = [tok for tok in re.split(r"[,\s]+", trip_location_lower) if len(tok) >= 3]
    return any(tok in haystack for tok in tokens)


def find_active_trip_for(
    db: Session,
    scope: Scope,
    account_id: int,
    txn_date: date_type,
    description: Optional[str] = None,
    location_city: Optional[str] = None,
    location_region: Optional[str] = None,
) -> Optional[int]:
    """The ongoing auto-association hook, called from every transaction
    write path (manual entry, statement import, Plaid sync) so a new
    transaction lands in its trip the moment it's created.

    Two rules, tried in order:
    1. Date + account scope — the trip's own "accounts on this trip" list
       (set on the trip itself, see AddTripScreen). If more than one trip
       matches (overlapping date ranges sharing an account), picks the most
       recently created — overlapping trips are a documented edge case
       requiring manual reassignment via update_transaction's
       trip_id/clear_trip.
    2. Date + location — deliberately account-agnostic: once a trip has a
       `location` set, a matching transaction on ANY of the user's accounts
       during the trip's dates auto-tags to it, since the whole point is
       catching spend incurred while traveling regardless of which card was
       used. Only runs when the caller has a description/location to check
       (every real call site does) and rule 1 didn't already match.
    """
    # Matched purely by account_id, not by trip creator — a transaction
    # entered by either shared user on one of the trip's accounts must still
    # auto-associate, whoever created the trip.
    trip = (
        db.query(TripModel)
        .join(TripAccountModel, TripAccountModel.trip_id == TripModel.id)
        .filter(
            TripAccountModel.account_id == account_id,
            TripModel.start_date <= txn_date,
            TripModel.end_date >= txn_date,
        )
        # created_at has only second-resolution server-side default, so two
        # trips created within the same second would tie — id is a reliable
        # secondary sort since it's monotonically increasing.
        .order_by(TripModel.created_at.desc(), TripModel.id.desc())
        .first()
    )
    if trip:
        return trip.id

    if not (description or location_city or location_region):
        return None

    # The location rule stays scoped to trips THIS user can access (not
    # every trip system-wide) — it's account-agnostic by design, but still
    # shouldn't tag a transaction to a trip the acting user can't see.
    candidates = (
        db.query(TripModel)
        .filter(
            TripModel.start_date <= txn_date,
            TripModel.end_date >= txn_date,
            TripModel.location.isnot(None),
        )
        .order_by(TripModel.created_at.desc(), TripModel.id.desc())
        .all()
    )
    candidates = [t for t in candidates if user_can_access_trip(db, t.id, scope)]
    for candidate in candidates:
        loc = (candidate.location or "").strip().lower()
        if loc and _location_matches(loc, location_city, location_region, description):
            return candidate.id
    return None


def _backfill(db: Session, trip: TripModel, account_ids: List[int]) -> None:
    """Bulk-tag existing untagged transactions matching the trip's scope.
    Never steals a transaction already tagged to another trip."""
    if not account_ids:
        return
    # No user filter — a transaction entered by any member on one
    # of these accounts must still be swept in.
    db.query(TransactionModel).filter(
        TransactionModel.account_id.in_(account_ids),
        TransactionModel.date >= trip.start_date,
        TransactionModel.date <= trip.end_date,
        TransactionModel.trip_id.is_(None),
    ).update({TransactionModel.trip_id: trip.id}, synchronize_session=False)


def _backfill_by_location(db: Session, trip: TripModel) -> None:
    """Same idea as _backfill, but for the location rule in
    find_active_trip_for: when a trip's location is set (or changed), sweep
    every one of the user's still-untagged transactions in range — on any
    account, not just the trip's scoped ones — and tag the ones whose
    description/location text matches. Done in Python (not a single SQL
    UPDATE) since the match itself is a fuzzy text comparison; trip/
    transaction volumes on a personal-finance app make this fine.
    """
    loc = (trip.location or "").strip().lower()
    if not loc:
        return
    # Scoped to the trip's own ledger (not a system-wide sweep).
    accessible_ids = ledger_service.ledger_account_ids(db, trip.ledger_id)
    candidates = db.query(TransactionModel).filter(
        TransactionModel.account_id.in_(accessible_ids),
        TransactionModel.date >= trip.start_date,
        TransactionModel.date <= trip.end_date,
        TransactionModel.trip_id.is_(None),
    ).all()
    matched_ids = [
        t.id for t in candidates
        if _location_matches(loc, t.location_city, t.location_region, t.description)
    ]
    if matched_ids:
        db.query(TransactionModel).filter(TransactionModel.id.in_(matched_ids)).update(
            {TransactionModel.trip_id: trip.id}, synchronize_session=False
        )


def create_trip(db: Session, payload: TripCreate, scope: Scope) -> TripModel:
    if payload.end_date < payload.start_date:
        raise HTTPException(status_code=400, detail="End date must be on or after the start date.")
    accounts = _require_accounts(db, payload.account_ids, scope)

    trip = TripModel(
        user_id=scope.user_id,
        ledger_id=scope.ledger_id,
        name=payload.name.strip(),
        location=(payload.location or None),
        start_date=payload.start_date,
        end_date=payload.end_date,
    )
    db.add(trip)
    db.flush()  # need trip.id for the TripAccountModel rows below

    for account in accounts:
        db.add(TripAccountModel(user_id=scope.user_id, trip_id=trip.id, account_id=account.id))

    _backfill(db, trip, payload.account_ids)
    _backfill_by_location(db, trip)
    db.commit()
    db.refresh(trip)
    return trip


def update_trip(db: Session, trip_id: int, payload: TripUpdate, scope: Scope) -> TripModel:
    trip = _require_trip(db, trip_id, scope)

    if payload.name is not None:
        new_name = payload.name.strip()
        if not new_name:
            raise HTTPException(status_code=400, detail="Trip name cannot be empty.")
        trip.name = new_name
    if payload.location is not None:
        trip.location = payload.location or None

    new_start = payload.start_date or trip.start_date
    new_end = payload.end_date or trip.end_date
    if new_end < new_start:
        raise HTTPException(status_code=400, detail="End date must be on or after the start date.")
    trip.start_date = new_start
    trip.end_date = new_end

    account_ids = payload.account_ids
    if account_ids is not None:
        accounts = _require_accounts(db, account_ids, scope)
        db.query(TripAccountModel).filter(TripAccountModel.trip_id == trip.id).delete()
        for account in accounts:
            db.add(TripAccountModel(user_id=scope.user_id, trip_id=trip.id, account_id=account.id))
    else:
        account_ids = [ta.account_id for ta in trip.accounts]

    # Widening scope/dates re-backfills; narrowing does NOT auto-untag
    # existing matches (documented limitation — same asymmetry as stale
    # bucket allocations, edit the transaction directly to remove it). Same
    # asymmetry applies to setting/changing location: it re-sweeps for new
    # matches but never un-tags a transaction that matched an old location.
    _backfill(db, trip, account_ids)
    _backfill_by_location(db, trip)
    db.commit()
    db.refresh(trip)
    return trip


def delete_trip(db: Session, trip_id: int, scope: Scope) -> None:
    trip = _require_trip(db, trip_id, scope)
    db.delete(trip)  # trip_accounts cascade; transactions.trip_id SET NULLs via FK
    db.commit()


def list_trips(db: Session, scope: Scope) -> List[dict]:
    # Candidate set: any trip sharing at least one account with this user,
    # then verified with the real "access to ALL of its accounts" rule —
    # avoids a full table scan while staying correct.
    accessible_ids = ledger_service.account_ids(db, scope)
    candidate_trip_ids = {
        row.trip_id
        for row in db.query(TripAccountModel.trip_id)
        .filter(TripAccountModel.account_id.in_(accessible_ids))
        .all()
    }
    trips = (
        db.query(TripModel)
        .filter(TripModel.id.in_(candidate_trip_ids))
        .order_by(TripModel.start_date.desc())
        .all()
    )
    trips = [t for t in trips if user_can_access_trip(db, t.id, scope)]
    out = []
    for trip in trips:
        txns = db.query(TransactionModel).filter(TransactionModel.trip_id == trip.id).all()
        total_spend = round(sum(-t.amount for t in txns if t.kind == "expense"), 2)
        out.append({
            "id": trip.id,
            "name": trip.name,
            "location": trip.location,
            "start_date": trip.start_date.isoformat(),
            "end_date": trip.end_date.isoformat(),
            "account_ids": [ta.account_id for ta in trip.accounts],
            "total_spend": total_spend,
            "transaction_count": len(txns),
        })
    return out


# How far either side of a trip's own dates the "+ Add transaction" picker
# looks by default — bookings and settling charges routinely land a few days
# before departure or after return.
DEFAULT_CANDIDATE_MARGIN_DAYS = 3
_CANDIDATE_LIMIT = 500


def default_candidate_window(trip: TripModel) -> tuple:
    margin = timedelta(days=DEFAULT_CANDIDATE_MARGIN_DAYS)
    return trip.start_date - margin, trip.end_date + margin


def list_candidate_transactions(
    db: Session,
    trip_id: int,
    scope: Scope,
    start: Optional[date_type] = None,
    end: Optional[date_type] = None,
    search: Optional[str] = None,
    only_account_ids: Optional[List[int]] = None,
) -> List[dict]:
    """Transactions eligible for the "+ Add transaction" picker on trip
    detail: on one of the trip's own selected accounts, not already tagged to
    any trip, within a date window.

    * No params  -> the trip's dates ± DEFAULT_CANDIDATE_MARGIN_DAYS.
    * start / end -> that window instead (the picker widens it a week at a
      time so a booking made earlier or a charge posted later can be found).
    * only_account_ids -> restrict to some of the trip's cards (the picker's
      card chips). It can only NARROW: ids that aren't on the trip are
      ignored, never widen the pool to another card.
    * search     -> matches description or category name, and by default
      IGNORES the window entirely: a flight or hotel is often booked one or
      two months before the trip, and must be findable without first
      scrolling the window that far back. An explicit start/end still applies.

    Same account/untagged filter as _backfill's bulk UPDATE above — this is
    the read-only listing a user picks from before confirming, that query is
    the auto-tag-on-create/update equivalent.
    """
    trip = _require_trip(db, trip_id, scope)
    account_ids = [ta.account_id for ta in trip.accounts]
    if not account_ids:
        return []
    if only_account_ids is not None:
        account_ids = [a for a in account_ids if a in set(only_account_ids)]
        if not account_ids:
            return []
    default_start, default_end = default_candidate_window(trip)
    searching = bool(search and search.strip())
    if not searching:
        start = start or default_start
        end = end or default_end

    # No user_id filter — user_can_access_trip already guarantees the caller
    # has access to every one of these accounts, so a transaction either
    # shared user entered on them is a valid candidate.
    q = db.query(TransactionModel).filter(
        TransactionModel.account_id.in_(account_ids),
        TransactionModel.trip_id.is_(None),
    )
    if start:
        q = q.filter(TransactionModel.date >= start)
    if end:
        q = q.filter(TransactionModel.date <= end)
    if searching:
        escaped = search.strip().replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
        like = f"%{escaped}%"
        q = q.outerjoin(CategoryModel, TransactionModel.category_id == CategoryModel.id).filter(
            or_(
                TransactionModel.description.ilike(like, escape="\\"),
                CategoryModel.name.ilike(like, escape="\\"),
            )
        )
    txns = (
        q.order_by(TransactionModel.date.desc(), TransactionModel.id.desc())
        .limit(_CANDIDATE_LIMIT)
        .all()
    )
    return [
        {
            "id": t.id,
            "account_id": t.account_id,
            "account_name": t.account.name if t.account else None,
            "date": t.date.isoformat(),
            "description": t.description,
            "amount": t.amount,
            "kind": t.kind,
            "category_id": t.category_id,
            "category_name": t.category.name if t.category else None,
        }
        for t in txns
    ]


def get_trip_detail(db: Session, trip_id: int, scope: Scope) -> dict:
    trip = _require_trip(db, trip_id, scope)
    txns = (
        db.query(TransactionModel)
        .filter(TransactionModel.trip_id == trip.id)
        .order_by(TransactionModel.date.desc(), TransactionModel.id.desc())
        .all()
    )
    total_spend = round(sum(-t.amount for t in txns if t.kind == "expense"), 2)
    total_income = round(sum(t.amount for t in txns if t.kind == "income"), 2)

    by_cat: dict = {}
    for t in txns:
        if t.kind != "expense":
            continue
        key = t.category_id
        by_cat.setdefault(key, {"category_id": key, "amount": 0.0, "count": 0})
        by_cat[key]["amount"] += -t.amount
        by_cat[key]["count"] += 1
    cats = {c.id: c for c in db.query(CategoryModel).filter(CategoryModel.ledger_id == scope.ledger_id).all()}
    breakdown = []
    for key, agg in by_cat.items():
        cat = cats.get(key)
        breakdown.append({
            "category_id": key,
            "category_name": cat.name if cat else "Uncategorized",
            "color": cat.color if cat else None,
            "amount": round(agg["amount"], 2),
            "count": agg["count"],
        })
    breakdown.sort(key=lambda r: -r["amount"])

    return {
        "id": trip.id,
        "name": trip.name,
        "location": trip.location,
        "start_date": trip.start_date.isoformat(),
        "end_date": trip.end_date.isoformat(),
        "account_ids": [ta.account_id for ta in trip.accounts],
        "total_spend": total_spend,
        "total_income": total_income,
        "expense_by_category": breakdown,
        "transactions": [
            {
                "id": t.id,
                "account_id": t.account_id,
                "account_name": t.account.name if t.account else None,
                "date": t.date.isoformat(),
                "description": t.description,
                "amount": t.amount,
                "kind": t.kind,
                "category_id": t.category_id,
                "category_name": t.category.name if t.category else None,
            }
            for t in txns
        ],
    }
