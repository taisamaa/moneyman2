from datetime import date
from typing import List, Optional, Tuple

from fastapi import HTTPException, status
from sqlalchemy import func

from core.scope import Scope
from sqlalchemy.orm import Session

from models.account import AccountModel
from models.bucket import BucketModel, BucketAllocationModel, BucketSeedModel, BucketLinkModel
from models.balance_history import BalanceHistoryModel
from models.income_source import AccountDepositModel, IncomeSourceModel
from schemas.bucket import BucketCreate, BucketUpdate, PaymentRecord
from services import bucket_history_service, goal_service, ledger_service, retirement_service, routing_service, trip_bucket_service
from core import clock


def _require_account_by_name(db: Session, name: str, scope: Scope) -> AccountModel:
    # Among this ledger's accounts (whoever in the ledger created them).
    accessible_ids = ledger_service.account_ids(db, scope)
    acct = (
        db.query(AccountModel)
        .filter(AccountModel.name == name, AccountModel.id.in_(accessible_ids))
        .first()
    )
    if not acct:
        raise HTTPException(status_code=400, detail=f"Target account node '{name}' does not exist.")
    return acct


def require_income_source(db: Session, scope: Scope, source_id: int, account_id: Optional[int] = None) -> IncomeSourceModel:
    """An income source of this ledger (and, when `account_id` is given, one that arrives in that account)."""
    src = (
        db.query(IncomeSourceModel)
        .filter(IncomeSourceModel.id == source_id, IncomeSourceModel.ledger_id == scope.ledger_id)
        .first()
    )
    if not src:
        raise HTTPException(status_code=400, detail="That income source does not exist.")
    if account_id is not None and src.account_id != account_id:
        raise HTTPException(status_code=400, detail=f"Income source '{src.name}' does not arrive in that account.")
    return src


def _worst_percent(rows: List[Tuple[Optional[int], int]]) -> int:
    """The most any one deposit could be asked to send out. A deposit recorded as income source S is split by S's rules plus the
    rules that name no source, so the check is: (rules with no source) + (rules of S), worst S, and the no-source rules alone."""
    none_total = sum(p for s, p in rows if s is None)
    sources = {s for s, _ in rows if s is not None}
    return max([none_total] + [none_total + sum(p for s2, p in rows if s2 == s) for s in sources])


def validate_percent_caps(db: Session, account_id: int, account_name: str, pending: List[Tuple[Optional[int], int]],
                          exclude_bucket_id: Optional[int] = None) -> None:
    """Reject rules that would send more than 100% of a deposit out of an account. `pending` = (income_source_id, percentage)
    for the rows about to exist for that account in the bucket being saved; the other buckets' rows are read from the database
    (account-wide, whoever owns those buckets, so a shared account can never be over-committed)."""
    q = db.query(BucketAllocationModel).filter(BucketAllocationModel.account_id == account_id)
    if exclude_bucket_id is not None:
        q = q.filter(BucketAllocationModel.bucket_id != exclude_bucket_id)
    existing = [(e.income_source_id, e.percentage or 0) for e in q.all()]
    if _worst_percent(existing + pending) > 100:
        available = max(0, 100 - _worst_percent(existing))
        requested = sum(p for _, p in pending)
        raise HTTPException(
            status_code=400,
            detail=(
                f"Account '{account_name}' cannot be allocated more than 100%. "
                f"Available: {available}%, Requested: {requested}%"
            ),
        )


def _check_liability(acct: AccountModel) -> None:
    if acct.is_liability:
        raise HTTPException(
            status_code=400,
            detail=(
                "Buckets cannot be linked to liability accounts — their balance "
                "is derived from transactions, not deposits/payments."
            ),
        )


def _no_money_moves(bucket: BucketModel) -> None:
    if bucket.kind == "retirement":
        raise HTTPException(status_code=400, detail="A retirement bucket just totals its linked accounts. Nothing is paid out of it.")


def _resolve_links(db: Session, scope: Scope, links) -> List[Tuple[AccountModel, Optional[float]]]:
    """The accounts a retirement bucket totals: each must be one of this ledger's non-liability accounts, listed once."""
    seen: set = set()
    out = []
    for l in links:
        acct = _require_account_by_name(db, l.account_name, scope)
        if acct.is_liability:
            raise HTTPException(status_code=400, detail=f"'{acct.name}' is a credit card or loan, so it can't count toward a retirement bucket.")
        if acct.id in seen:
            raise HTTPException(status_code=400, detail=f"'{acct.name}' is listed twice.")
        seen.add(acct.id)
        out.append((acct, l.counted_amount))
    return out


def allocation_snapshot(db: Session, bucket: BucketModel) -> List[dict]:
    """The bucket's rules in the shape PUT /buckets/{id} accepts — what Undo sends back."""
    names = {a.id: a.name for a in db.query(AccountModel).filter(
        AccountModel.id.in_({x.account_id for x in bucket.allocations})).all()} if bucket.allocations else {}
    return [
        {
            "account_name": names.get(a.account_id, ""), "percentage": a.percentage, "fixed_amount": a.fixed_amount,
            "start_date": a.start_date.isoformat() if a.start_date else None,
            "end_date": a.end_date.isoformat() if a.end_date else None, "income_source_id": a.income_source_id,
        }
        for a in bucket.allocations
    ]


def bucket_response(db: Session, bucket: BucketModel, today: Optional[date] = None) -> dict:
    """Build the public API shape (account_name-based) from the internal
    account_id-based rows, joining through AccountModel to recover the name."""
    account_ids = {a.account_id for a in bucket.allocations} | {s.account_id for s in bucket.seeds}
    names = {
        a.id: a.name
        for a in db.query(AccountModel).filter(AccountModel.id.in_(account_ids)).all()
    } if account_ids else {}
    source_ids = {a.income_source_id for a in bucket.allocations if a.income_source_id is not None}
    source_names = {
        s.id: s.name for s in db.query(IncomeSourceModel).filter(IncomeSourceModel.id.in_(source_ids)).all()
    } if source_ids else {}

    total, complete = routing_service.sources_monthly(db, bucket, today)
    history = bucket_history_service.list_history(db, bucket.id)
    return {
        "id": bucket.id,
        "name": bucket.name,
        "is_split_routing": bucket.is_split_routing,
        "global_weight": bucket.global_weight,
        "balance": retirement_service.total(db, bucket) if bucket.kind == "retirement" else bucket.balance,
        "max_limit": bucket.max_limit,
        "target_amount": bucket.target_amount,
        "target_date": bucket.target_date,
        "icon": bucket.icon,
        "color": bucket.color,
        "status": bucket.status or "active",
        "kind": bucket.kind or "standard",
        "linked_accounts": retirement_service.link_rows(db, bucket) if bucket.kind == "retirement" else [],
        "completed_at": bucket.completed_at,
        "started_on": bucket.started_on,
        "allocations": [
            {
                "account_name": names.get(a.account_id, ""),
                "percentage": a.percentage,
                "fixed_amount": a.fixed_amount,
                "start_date": a.start_date,
                "end_date": a.end_date,
                "income_source_id": a.income_source_id,
                "income_source_name": source_names.get(a.income_source_id),
            }
            for a in bucket.allocations
        ],
        "seeds": [
            {"account_name": names.get(s.account_id, ""), "amount": s.amount}
            for s in bucket.seeds
        ],
        "pace": goal_service.pace_info(bucket, history, total, complete, today),
    }


# Kept under its old name for the callers that predate v0.11.0.
_bucket_response = bucket_response


def list_buckets(db: Session, scope: Scope):
    trip_bucket_service.reconcile_all(db)  # a linked Travel bucket's balance nets out trip spend
    buckets = db.query(BucketModel).filter(BucketModel.ledger_id == scope.ledger_id).all()
    return [bucket_response(db, b) for b in buckets]


def _require_bucket(db: Session, bucket_id: int, scope: Scope) -> BucketModel:
    bucket = (
        db.query(BucketModel)
        .filter(BucketModel.id == bucket_id, BucketModel.ledger_id == scope.ledger_id)
        .first()
    )
    if not bucket:
        raise HTTPException(status_code=404, detail="Bucket not found.")
    return bucket


def get_history(db: Session, bucket_id: int, scope: Scope, limit: Optional[int] = None) -> List[dict]:
    """A bucket's balance changes, newest first."""
    _require_bucket(db, bucket_id, scope)
    return [
        {"id": h.id, "kind": h.kind, "amount": h.amount, "balance_after": h.balance_after, "note": h.note,
         "created_at": h.created_at}
        for h in bucket_history_service.list_history(db, bucket_id, limit)
    ]


def create_bucket(db: Session, bucket_data: BucketCreate, scope: Scope) -> dict:
    existing = (
        db.query(BucketModel)
        .filter(BucketModel.name == bucket_data.name, BucketModel.ledger_id == scope.ledger_id)
        .first()
    )
    if existing:
        raise HTTPException(status_code=400, detail="Bucket identifier already deployed.")

    if bucket_data.kind == "retirement":
        return _create_retirement(db, bucket_data, scope)

    # Track percentage requested per account within THIS bucket so that two
    # rows for the same account can't jointly exceed 100% (each row alone might
    # look fine against the DB). Fixed-amount rows have percentage=None and
    # contribute 0 to the percentage cap.
    pending: dict[int, List[Tuple[Optional[int], int]]] = {}
    account_by_name: dict[str, AccountModel] = {}
    for alloc in bucket_data.allocations:
        acct = _require_account_by_name(db, alloc.account_name, scope)
        account_by_name[alloc.account_name] = acct
        _check_liability(acct)
        if alloc.income_source_id is not None:
            require_income_source(db, scope, alloc.income_source_id, acct.id)
        pending.setdefault(acct.id, []).append((alloc.income_source_id, alloc.percentage or 0))
    # Account-wide, not scoped to this user — a shared account's 100% allocation cap has to be enforced across every bucket
    # that draws from it, whoever owns those buckets, or two users could each independently allocate up to 100%.
    for acct_id, rows in pending.items():
        acct = next(a for a in account_by_name.values() if a.id == acct_id)
        validate_percent_caps(db, acct_id, acct.name, rows)

    # Validate the per-account initial earmarks (seeds). Each seed must draw
    # from an account the bucket is linked to, and the total earmarked from an
    # account across ALL buckets must not exceed that account's balance.
    linked_accounts = {a.account_name for a in bucket_data.allocations}
    pending_seed: dict[int, float] = {}
    for seed in bucket_data.seeds:
        if seed.account_name not in linked_accounts:
            raise HTTPException(
                status_code=400,
                detail=(
                    f"Cannot seed from '{seed.account_name}' — the bucket is not "
                    f"linked to that account."
                ),
            )
        acct = account_by_name.get(seed.account_name) or _require_account_by_name(
            db, seed.account_name, scope
        )
        # Account-wide too — same over-earmarking risk as the percentage cap above.
        existing_earmark = (
            db.query(func.coalesce(func.sum(BucketSeedModel.amount), 0.0))
            .filter(BucketSeedModel.account_id == acct.id)
            .scalar()
        )
        pending_seed[acct.id] = pending_seed.get(acct.id, 0.0) + seed.amount
        total_earmark = existing_earmark + pending_seed[acct.id]
        if total_earmark > acct.balance + 1e-6:
            available = max(0.0, acct.balance - existing_earmark)
            raise HTTPException(
                status_code=400,
                detail=(
                    f"Initial balance exceeds what '{seed.account_name}' holds. "
                    f"Available to earmark: ${available:,.2f}, requested: ${seed.amount:,.2f}."
                ),
            )

    initial_balance = sum(s.amount for s in bucket_data.seeds)

    new_bucket = BucketModel(
        user_id=scope.user_id,
        ledger_id=scope.ledger_id,
        name=bucket_data.name,
        is_split_routing=bucket_data.is_split_routing,
        global_weight=bucket_data.global_weight,
        balance=initial_balance,
        max_limit=bucket_data.max_limit,
        target_amount=bucket_data.target_amount,
        target_date=bucket_data.target_date,
        icon=bucket_data.icon,
        color=bucket_data.color,
        status="active",
        started_on=clock.today(),
    )
    db.add(new_bucket)
    db.flush()

    for alloc in bucket_data.allocations:
        acct = account_by_name[alloc.account_name]
        db.add(
            BucketAllocationModel(
                user_id=scope.user_id,
                bucket_id=new_bucket.id,
                account_id=acct.id,
                percentage=alloc.percentage,
                fixed_amount=alloc.fixed_amount,
                start_date=alloc.start_date,
                end_date=alloc.end_date,
                income_source_id=alloc.income_source_id,
            )
        )

    for seed in bucket_data.seeds:
        acct = account_by_name[seed.account_name]
        db.add(
            BucketSeedModel(
                user_id=scope.user_id,
                bucket_id=new_bucket.id,
                account_id=acct.id,
                amount=seed.amount,
            )
        )
    if initial_balance:
        bucket_history_service.log_change(db, new_bucket, initial_balance, "seed", "Starting balance")

    db.commit()
    db.refresh(new_bucket)
    return bucket_response(db, new_bucket)

def _create_retirement(db: Session, bucket_data: BucketCreate, scope: Scope) -> dict:
    """A retirement bucket: no routing rules, no seeds; its balance is the total of the linked accounts."""
    resolved = _resolve_links(db, scope, bucket_data.linked_accounts)
    bucket = BucketModel(
        user_id=scope.user_id, ledger_id=scope.ledger_id, name=bucket_data.name, kind="retirement",
        is_split_routing=False, global_weight=0, balance=0.0, max_limit=None,
        target_amount=bucket_data.target_amount, target_date=bucket_data.target_date,
        icon=bucket_data.icon, color=bucket_data.color, status="active", started_on=clock.today(),
    )
    db.add(bucket)
    db.flush()
    for acct, amount in resolved:
        db.add(BucketLinkModel(bucket_id=bucket.id, account_id=acct.id, counted_amount=amount))
    db.flush()
    db.refresh(bucket)
    bucket.balance = retirement_service.total(db, bucket)
    if bucket.balance:
        bucket_history_service.log_change(db, bucket, bucket.balance, "seed", "Starting balance")
    db.commit()
    db.refresh(bucket)
    return bucket_response(db, bucket)


# ---------------------------------------------------------
# Delete a Bucket
# ---------------------------------------------------------
def delete_bucket(db: Session, bucket_id: int, scope: Scope) -> None:
    bucket = _require_bucket(db, bucket_id, scope)
    db.delete(bucket)
    db.commit()


# ---------------------------------------------------------
# Record a Payment (Deduction)
# ---------------------------------------------------------
def record_bucket_payment(db: Session, bucket_id: int, payment_data: PaymentRecord, scope: Scope) -> dict:
    _no_money_moves(_require_bucket(db, bucket_id, scope))
    trip_bucket_service.reconcile_all(db)
    bucket = _require_bucket(db, bucket_id, scope)

    allocations = (
        db.query(BucketAllocationModel)
        .filter(BucketAllocationModel.bucket_id == bucket_id)
        .all()
    )
    unique_account_ids = list({a.account_id for a in allocations})
    accounts_by_id = {
        a.id: a
        for a in db.query(AccountModel).filter(AccountModel.id.in_(unique_account_ids)).all()
    } if unique_account_ids else {}

    if len(unique_account_ids) > 1 or bucket.is_split_routing:
        if not payment_data.source_account_name:
            raise HTTPException(
                status_code=400,
                detail="source_account_name is required when a bucket has multiple linked accounts."
            )
        accessible_ids = ledger_service.account_ids(db, scope)
        source_account = (
            db.query(AccountModel)
            .filter(
                AccountModel.name == payment_data.source_account_name,
                AccountModel.id.in_(accessible_ids),
            )
            .first()
        )
        if not source_account or source_account.id not in unique_account_ids:
            raise HTTPException(
                status_code=400,
                detail=f"Bucket does not draw from account '{payment_data.source_account_name}'."
            )
        account = source_account
    else:
        if not unique_account_ids:
            raise HTTPException(
                status_code=400,
                detail="This bucket has no associated accounts to draw funds from."
            )
        account = accounts_by_id.get(unique_account_ids[0])

    if not account:
        raise HTTPException(status_code=404, detail="Target account not found.")

    # Deduct from both ledgers
    bucket.balance -= payment_data.amount
    account.balance -= payment_data.amount
    bucket_history_service.log_change(db, bucket, -payment_data.amount, "payment", account.name)

    # Snapshot the account's new balance so the value-over-time / analysis
    # charts capture payments, not just manual edits.
    db.add(BalanceHistoryModel(
        user_id=scope.user_id,
        account_id=account.id,
        balance=account.balance,
        source="payment",
    ))

    db.commit()
    db.refresh(bucket)
    db.refresh(account)

    return {"bucket": bucket_response(db, bucket), "account": account}

# ---------------------------------------------------------
# Process a Deposit (Upper Limit Logic)
# ---------------------------------------------------------
def process_account_deposit(db: Session, account_id: int, deposit_amount: float, scope: Scope,
                            income_source_id: Optional[int] = None):
    # Bring a linked bucket up to date FIRST — the max-limit gate below reads its balance.
    trip_bucket_service.reconcile_all(db)
    account = ledger_service.require_account(db, account_id, scope)
    source = require_income_source(db, scope, income_source_id, account.id) if income_source_id is not None else None

    # 2. Route the money to buckets based on target percentages, filtered to active rules.
    # Resolve + validate every active allocation FIRST, before mutating anything
    # (account balance or any bucket balance). Previously the fixed-amount check
    # raised mid-loop, after the account balance and any earlier buckets in this
    # same loop had already been mutated on the (uncommitted) session — an
    # exception there left a partially-applied deposit with no rollback.
    #
    # Allocations/buckets are looked up account-wide, not scoped to the
    # depositing user — routing rules on a shared account must apply
    # regardless of which shared user made the deposit, and whoever owns the
    # bucket that draws from it.
    # A deposit recorded as an income source is split by that source's rules plus the rules that name no source; a deposit
    # that names none is split by the no-source rules only.
    today = clock.today()
    allocations = (
        db.query(BucketAllocationModel)
        .filter(BucketAllocationModel.account_id == account_id)
        .all()
    )
    allocations = [a for a in allocations if a.income_source_id is None or a.income_source_id == income_source_id]

    to_apply: list[tuple[BucketModel, float]] = []
    fixed_committed = 0.0
    for alloc in allocations:
        # Skip allocations outside their active date window
        if alloc.start_date and today < alloc.start_date:
            continue
        if alloc.end_date and today > alloc.end_date:
            continue

        bucket = db.query(BucketModel).filter(BucketModel.id == alloc.bucket_id).first()
        if not bucket:
            continue
        # A completed or archived goal no longer receives money.
        if (bucket.status or "active") != "active":
            continue

        # Max-limit gate: once the bucket reaches its cap, contributions pause
        # entirely (effective 0%). They resume automatically once the balance
        # drops back below the cap (e.g. after a debit, or after the cap is
        # raised). Below the cap, the full contribution applies even if it
        # overshoots — the next deposit then contributes 0.
        if bucket.max_limit is not None and bucket.balance >= bucket.max_limit:
            continue

        if alloc.fixed_amount is not None:
            if deposit_amount < alloc.fixed_amount:
                raise HTTPException(
                    status_code=400,
                    detail=f"Deposit of ${deposit_amount} is too small to fulfill the fixed allocation rule (${alloc.fixed_amount}) for this account."
                )
            fixed_committed += alloc.fixed_amount
            if fixed_committed > deposit_amount:
                raise HTTPException(
                    status_code=400,
                    detail=f"Deposit of ${deposit_amount} is too small to fulfill the combined fixed allocation rules (${fixed_committed}) for this account."
                )
            target_addition = alloc.fixed_amount
        else:
            target_addition = deposit_amount * (alloc.percentage / 100.0)

        to_apply.append((bucket, target_addition))

    # 1. The physical account receives the full deposit
    account.balance += deposit_amount
    note = source.name if source else account.name
    for bucket, target_addition in to_apply:
        bucket.balance += target_addition
        bucket_history_service.log_change(db, bucket, target_addition, "deposit", note)
    db.add(AccountDepositModel(ledger_id=scope.ledger_id, account_id=account.id, income_source_id=income_source_id,
                               user_id=scope.user_id, amount=deposit_amount))

    # Snapshot the account's new balance for the analysis / history charts.
    db.add(BalanceHistoryModel(
        user_id=scope.user_id,
        account_id=account.id,
        balance=account.balance,
        source="deposit",
    ))

    db.commit()
    db.refresh(account)
    return account

# ---------------------------------------------------------
# Update bucket allocations
# ---------------------------------------------------------
def update_bucket(db: Session, bucket_id: int, bucket_data: BucketUpdate, scope: Scope) -> dict:
    trip_bucket_service.reconcile_all(db)
    # 1. Look up the existing bucket (404 if it isn't in this ledger)
    bucket = (
        db.query(BucketModel)
        .filter(BucketModel.id == bucket_id, BucketModel.ledger_id == scope.ledger_id)
        .first()
    )
    if not bucket:
        raise HTTPException(
            status_code=status.HTTP_404_NOT_FOUND,
            detail=f"Bucket with ID {bucket_id} not found"
        )

    update_dict = bucket_data.dict(exclude_unset=True)
    retirement = bucket.kind == "retirement"
    if retirement:
        if update_dict.get('allocations') or update_dict.get('balance') is not None:
            raise HTTPException(status_code=400, detail="A retirement bucket has no routing rules and its balance is the total of its linked accounts.")
        update_dict.pop('allocations', None)
        update_dict.pop('balance', None)
        update_dict.pop('max_limit', None)
    else:
        if update_dict.get('linked_accounts'):
            raise HTTPException(status_code=400, detail="Only a retirement bucket links accounts to total.")
        update_dict.pop('linked_accounts', None)
        if 'allocations' in update_dict and not update_dict['allocations']:
            raise HTTPException(status_code=400, detail="A bucket must be connected to at least one account.")
    if 'linked_accounts' in update_dict:
        links = bucket_data.linked_accounts or []
        if not links:
            raise HTTPException(status_code=400, detail="A retirement bucket needs at least one linked account.")
        resolved_links = _resolve_links(db, scope, links)
        update_dict.pop('linked_accounts')
        db.query(BucketLinkModel).filter(BucketLinkModel.bucket_id == bucket_id).delete()
        db.flush()
        for acct, amount in resolved_links:
            db.add(BucketLinkModel(bucket_id=bucket_id, account_id=acct.id, counted_amount=amount))
        db.flush()
        db.refresh(bucket)
        bucket.balance = retirement_service.total(db, bucket)

    # 2b. Handle an optional rename, enforcing name uniqueness across buckets.
    if 'name' in update_dict:
        new_name = (update_dict.pop('name') or '').strip()
        if not new_name:
            raise HTTPException(status_code=400, detail="Bucket name cannot be empty.")
        if new_name != bucket.name:
            clash = (
                db.query(BucketModel)
                .filter(
                    BucketModel.name == new_name,
                    BucketModel.id != bucket_id,
                    BucketModel.ledger_id == scope.ledger_id,
                )
                .first()
            )
            if clash:
                raise HTTPException(
                    status_code=400,
                    detail=f"A bucket named '{new_name}' already exists.",
                )
            bucket.name = new_name

    # 2c. Complete / archive / restore a goal.
    if 'status' in update_dict:
        new_status = update_dict.pop('status')
        if new_status is not None and new_status != (bucket.status or "active"):
            bucket.status = new_status
            bucket.completed_at = clock.today() if new_status == "completed" else None

    # 3. Intercept and handle allocations
    if 'allocations' in update_dict:
        allocations_data = update_dict.pop('allocations')

        # Enforce the per-account 100% cap before mutating anything. We exclude
        # THIS bucket's existing rows because they're about to be replaced.
        pending: dict[int, List[Tuple[Optional[int], int]]] = {}
        resolved: list[tuple[dict, AccountModel]] = []
        accounts: dict[int, AccountModel] = {}
        for alloc_dict in allocations_data:
            name = alloc_dict['account_name']
            acct = _require_account_by_name(db, name, scope)
            _check_liability(acct)
            if alloc_dict.get('income_source_id') is not None:
                require_income_source(db, scope, alloc_dict['income_source_id'], acct.id)
            pending.setdefault(acct.id, []).append((alloc_dict.get('income_source_id'), alloc_dict.get('percentage') or 0))
            accounts[acct.id] = acct
            resolved.append((alloc_dict, acct))
        # Account-wide (not scoped to this user) — see create_bucket's matching comment above.
        for acct_id, rows in pending.items():
            validate_percent_caps(db, acct_id, accounts[acct_id].name, rows, exclude_bucket_id=bucket_id)

        db.query(BucketAllocationModel).filter(
            BucketAllocationModel.bucket_id == bucket_id
        ).delete()

        for alloc_dict, acct in resolved:
            db.add(
                BucketAllocationModel(
                    user_id=scope.user_id,
                    bucket_id=bucket_id,
                    account_id=acct.id,
                    percentage=alloc_dict.get('percentage'),
                    fixed_amount=alloc_dict.get('fixed_amount'),
                    start_date=alloc_dict.get('start_date'),
                    end_date=alloc_dict.get('end_date'),
                    income_source_id=alloc_dict.get('income_source_id'),
                )
            )

    # 4. Update remaining basic fields (balance, max_limit, target, ...). A balance edited by hand is part of the history.
    old_balance = bucket.balance or 0.0
    for key, value in update_dict.items():
        setattr(bucket, key, value)
    if 'balance' in update_dict and bucket.balance is not None and abs(bucket.balance - old_balance) > 0.004:
        bucket_history_service.log_change(db, bucket, bucket.balance - old_balance, "manual", "Balance edited")

    # 5. Save the changes and refresh the object
    db.commit()
    db.refresh(bucket)

    return bucket_response(db, bucket)
