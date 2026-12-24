from datetime import datetime

from fastapi import HTTPException
from sqlalchemy.orm import Session

from core.scope import Scope
from services import account_scope_service, bucket_service, ledger_service
from models.account import AccountModel
from models.bucket import BucketAllocationModel, BucketSeedModel
from models.balance_history import BalanceHistoryModel
from models.plaid_item import PlaidItemModel
from schemas.account import (
    AccountCreate,
    AccountUpdate,
    BalanceHistoryEntryCreate,
    BalanceHistoryEntryUpdate,
    DepositRequest,
)


def list_accounts(db: Session, scope: Scope):
    accessible_ids = ledger_service.account_ids(db, scope)
    accounts = db.query(AccountModel).filter(AccountModel.id.in_(accessible_ids)).all()
    return account_scope_service.annotate_ledger_visibility(db, scope, accounts)


def create_account(db: Session, account_data: AccountCreate, scope: Scope) -> AccountModel:
    # Since v0.13.0 there is no global Manual/Auto mode: any account can be added by hand, and a bank-linked account is switched
    # between Synced and By hand on its own (Settings -> Accounts & syncing).
    existing = (
        db.query(AccountModel)
        .filter(AccountModel.name == account_data.name, AccountModel.ledger_id == scope.ledger_id)
        .first()
    )
    if existing:
        raise HTTPException(status_code=400, detail="Account identifier already deployed.")

    new_account = AccountModel(
        user_id=scope.user_id,
        ledger_id=scope.ledger_id,
        name=account_data.name,
        type=account_data.type,
        # A liability's visible balance is always derived (opening_balance
        # minus its transactions, both zero for a brand-new card) rather than
        # taken from the request — see recompute_liability_balance.
        balance=0.0 if account_data.is_liability else account_data.balance,
        is_investment=account_data.is_investment,
        is_liability=account_data.is_liability,
        opening_balance=account_data.opening_balance,
    )
    db.add(new_account)
    db.flush()
    db.commit()
    db.refresh(new_account)
    return new_account


def recompute_liability_balance(db: Session, account_id: int, scope: Scope) -> None:
    """Derive a liability account's balance (what's owed) from its opening
    balance plus every transaction against it since. Mirrors the
    derived-vs-manual split already used for lot_driven investment accounts.
    Called after any manual entry or statement import against the account —
    a no-op if the account isn't a liability."""
    from models.transaction import TransactionModel  # local import avoids a cycle

    if not ledger_service.has_account(db, account_id, scope):
        return
    account = db.query(AccountModel).filter(AccountModel.id == account_id).first()
    if not account or not account.is_liability:
        return
    total = db.query(TransactionModel).filter(TransactionModel.account_id == account_id).all()
    spent = sum(t.amount for t in total)
    # Convention: a charge is a negative transaction amount, a payment is
    # positive — so what's still owed is opening balance MINUS that sum.
    account.balance = round((account.opening_balance or 0.0) - spent, 2)
    db.commit()


def update_account(db: Session, account_id: int, account_data: AccountUpdate, scope: Scope) -> AccountModel:
    target_account = ledger_service.require_account(db, account_id, scope)
    if target_account.is_actively_synced:
        raise HTTPException(
            status_code=400,
            detail="This account's name and balance come from your bank and can't be edited while it syncs — "
                   "switch it to By hand in Settings → Accounts & syncing first.",
        )

    # Optional rename. Bucket allocations/seeds reference the account by id,
    # not name, so a rename no longer needs to cascade to those child rows.
    if account_data.name is not None:
        new_name = account_data.name.strip()
        if not new_name:
            raise HTTPException(status_code=400, detail="Account name cannot be empty.")
        if new_name != target_account.name:
            # Scoped to the account's ledger — matches create_account's dedup check.
            clash = (
                db.query(AccountModel)
                .filter(
                    AccountModel.name == new_name,
                    AccountModel.id != account_id,
                    AccountModel.ledger_id == target_account.ledger_id,
                )
                .first()
            )
            if clash:
                raise HTTPException(
                    status_code=400,
                    detail=f"An account named '{new_name}' already exists.",
                )
            target_account.name = new_name

    if target_account.is_liability:
        if account_data.opening_balance is not None:
            target_account.opening_balance = account_data.opening_balance
        db.commit()
        recompute_liability_balance(db, target_account.id, scope)
        db.refresh(target_account)
    else:
        if account_data.balance is not None:
            target_account.balance = account_data.balance
            db.add(BalanceHistoryModel(
                user_id=scope.user_id,
                account_id=target_account.id,
                balance=account_data.balance,
                source="manual",
            ))
        db.commit()
        db.refresh(target_account)
    return target_account


def delete_account(db: Session, account_id: int, scope: Scope) -> None:
    target_account = ledger_service.require_account(db, account_id, scope)

    allocations = (
        db.query(BucketAllocationModel)
        .filter(BucketAllocationModel.account_id == target_account.id)
        .all()
    )
    if allocations:
        raise HTTPException(
            status_code=400,
            detail="Cannot delete account with active bucket allocations. Delete associated buckets first.",
        )

    # Unlike update_account, delete IS allowed for a Plaid-linked account —
    # this is the "permanently remove this account and its history"
    # escape hatch, deliberately separate from disconnecting the bank in
    # Settings (which keeps history read-only instead). Its transactions
    # cascade-delete via the existing accounts.id FK, same as any account.
    plaid_item_id = target_account.plaid_item_id
    db.delete(target_account)
    db.commit()

    if plaid_item_id is not None:
        remaining = db.query(AccountModel).filter(AccountModel.plaid_item_id == plaid_item_id).count()
        if remaining == 0:
            # No accounts left under this Item — disconnect it too, so
            # Settings doesn't keep showing a "Connected" bank with nothing
            # under it while it silently still holds a Production Item slot.
            from services import plaid_service  # local import: avoids loading the Plaid SDK for every account_service caller

            # By the item's own owner (whoever ran the Link flow), not the
            # acting user — the account being deleted may have been shared
            # to a user who never linked the bank themselves.
            item = db.query(PlaidItemModel).filter(PlaidItemModel.id == plaid_item_id).first()
            if item is not None and item.status == "active":
                plaid_service.disconnect_item(db, item.id, scope)


# ---------------------------------------------------------------------------
# Balance history + per-account analysis (graphs, % change)
# ---------------------------------------------------------------------------

_MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun",
           "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]


def _pct(start, end):
    """Percent change from start → end, or None when it can't be defined."""
    if start is None or end is None or abs(start) < 1e-9:
        return None
    return round((end - start) / abs(start) * 100.0, 2)


def _balance_before(rows, cutoff):
    """Last recorded balance strictly before `cutoff` (rows sorted ascending)."""
    result = None
    for r in rows:
        if r.recorded_at < cutoff:
            result = r.balance
        else:
            break
    return result


def _history_rows(db: Session, account_id: int):
    return (
        db.query(BalanceHistoryModel)
        .filter(BalanceHistoryModel.account_id == account_id)
        .order_by(BalanceHistoryModel.recorded_at.asc())
        .all()
    )


def get_balance_history(db: Session, account_id: int, scope: Scope):
    account = ledger_service.require_account(db, account_id, scope)
    rows = _history_rows(db, account_id)
    series = [
        {"id": r.id, "recorded_at": r.recorded_at.isoformat(), "balance": r.balance, "source": r.source}
        for r in rows
    ]
    # Always anchor the series to the account's live balance so the chart's
    # last point matches what the user sees, even before any history exists.
    # This synthetic point has no backing row — "id": None — so the frontend
    # knows it can't be edited/deleted like a real manual entry.
    now = datetime.utcnow().isoformat()
    if not series or abs(series[-1]["balance"] - account.balance) > 1e-9:
        series.append({"id": None, "recorded_at": now, "balance": account.balance, "source": "current"})
    return {"account_id": account_id, "name": account.name, "points": series}


def add_balance_history_entry(
    db: Session, account_id: int, scope: Scope, entry_data: BalanceHistoryEntryCreate
) -> BalanceHistoryModel:
    """Backfill a past balance snapshot (e.g. a HYSA/401k balance from an
    earlier month) without touching the account's current live balance —
    purely adds a dated point to the history that powers the trend chart."""
    ledger_service.require_account(db, account_id, scope)

    entry = BalanceHistoryModel(
        user_id=scope.user_id,
        account_id=account_id,
        balance=entry_data.balance,
        recorded_at=entry_data.recorded_at,
        source="manual",
    )
    db.add(entry)
    db.commit()
    db.refresh(entry)
    return entry


def update_balance_history_entry(
    db: Session, account_id: int, entry_id: int, scope: Scope, entry_data: BalanceHistoryEntryUpdate
) -> BalanceHistoryModel:
    if not ledger_service.has_account(db, account_id, scope):
        raise HTTPException(status_code=404, detail="Account not found.")
    # No user filter on the entry itself — any member can edit an entry another member recorded.
    entry = (
        db.query(BalanceHistoryModel)
        .filter(
            BalanceHistoryModel.id == entry_id,
            BalanceHistoryModel.account_id == account_id,
        )
        .first()
    )
    if not entry:
        raise HTTPException(status_code=404, detail="Balance history entry not found.")

    if entry_data.balance is not None:
        entry.balance = entry_data.balance
    if entry_data.recorded_at is not None:
        entry.recorded_at = entry_data.recorded_at
    db.commit()
    db.refresh(entry)
    return entry


def delete_balance_history_entry(db: Session, account_id: int, entry_id: int, scope: Scope) -> None:
    if not ledger_service.has_account(db, account_id, scope):
        raise HTTPException(status_code=404, detail="Account not found.")
    entry = (
        db.query(BalanceHistoryModel)
        .filter(
            BalanceHistoryModel.id == entry_id,
            BalanceHistoryModel.account_id == account_id,
        )
        .first()
    )
    if not entry:
        raise HTTPException(status_code=404, detail="Balance history entry not found.")
    db.delete(entry)
    db.commit()


def get_net_worth_breakdown(db: Session, scope: Scope) -> dict:
    """Current net worth split into cash, investments and debt — the same
    accounts and the same total as get_net_worth_history's last point (and
    the dashboard's live figure), just grouped by what kind of holding each
    account is, for a single "what is this made of" snapshot rather than a
    trend."""
    visible_ids = account_scope_service.ledger_visible_account_ids(db, scope)
    accounts = db.query(AccountModel).filter(AccountModel.id.in_(visible_ids)).all()

    cash = investments = debt = 0.0
    for account in accounts:
        balance = account.balance or 0.0
        if account.is_liability:
            debt += balance
        elif account.is_investment:
            investments += balance
        else:
            cash += balance

    return {
        "cash": round(cash, 2),
        "investments": round(investments, 2),
        "debt": round(debt, 2),
        "net_worth": round(cash + investments - debt, 2),
    }


def get_net_worth_history(db: Session, scope: Scope):
    """Aggregate net-worth-over-time series across all of the user's eligible
    accounts, at every date any of them had a balance change.

    Mirrors the dashboard's live net-worth rule (see dashboard_screen.dart
    `_fetchData()`): Plaid-linked accounts are excluded entirely (not added,
    not subtracted); liabilities subtract their balance; everything else
    adds it. For each unified date, each account contributes its last known
    balance at-or-before that date (0 if it has none yet — an account
    "didn't exist" for net worth purposes before its first data point).
    """
    # Same visibility rule as the Ledger's account list, so the trend line
    # ends at exactly the net-worth figure shown on the dashboard.
    visible_ids = account_scope_service.ledger_visible_account_ids(db, scope)
    accounts = db.query(AccountModel).filter(AccountModel.id.in_(visible_ids)).all()

    now = datetime.utcnow()
    # Each entry: (sign, [(recorded_at, balance), ...] ascending) — mirrors
    # get_balance_history's live-balance anchor so the series' last point
    # matches what the user currently sees.
    account_series = []
    all_dates = set()

    for account in accounts:
        sign = -1.0 if account.is_liability else 1.0
        rows = _history_rows(db, account.id)
        points = [(r.recorded_at, r.balance) for r in rows]
        if not points or abs(points[-1][1] - account.balance) > 1e-9:
            points.append((now, account.balance))
        account_series.append((sign, points))
        all_dates.update(p[0] for p in points)

    if not all_dates:
        return {"points": []}

    def _balance_at_or_before(points, cutoff):
        result = None
        for dt, bal in points:
            if dt <= cutoff:
                result = bal
            else:
                break
        return result

    result_points = []
    for d in sorted(all_dates):
        net_worth = 0.0
        for sign, points in account_series:
            bal = _balance_at_or_before(points, d)
            if bal is not None:
                net_worth += sign * bal
        result_points.append({"date": d.isoformat(), "net_worth": round(net_worth, 2)})

    return {"points": result_points}


def get_account_analysis(db: Session, account_id: int, scope: Scope, year: int | None = None):
    """Graph-ready analysis for one account: month-to-month, YTD, total, and a
    specific-year breakdown — each as a % change plus the underlying balances.

    Built entirely from the existing `balance_history` snapshots (plus the live
    balance), so it needs no schema change and stays backward compatible.
    """
    account = ledger_service.require_account(db, account_id, scope)

    rows = _history_rows(db, account_id)
    current = account.balance
    now = datetime.utcnow()
    this_year = now.year
    sel_year = year or this_year

    # Years that actually have data, newest first, always including this year.
    years = sorted({r.recorded_at.year for r in rows} | {this_year}, reverse=True)

    def bal_end_of_month(y, m):
        boundary = datetime(y + 1, 1, 1) if m == 12 else datetime(y, m + 1, 1)
        # For the live (in-progress) month, prefer the account's real balance.
        if y == this_year and m == now.month:
            return current
        return _balance_before(rows, boundary)

    # --- Month to month, for the selected year ---
    prev = _balance_before(rows, datetime(sel_year, 1, 1))  # carried in from Dec prior
    last_month = 12 if sel_year != this_year else now.month
    m2m = []
    for m in range(1, last_month + 1):
        end = bal_end_of_month(sel_year, m)
        if end is None:
            continue  # before this account had any recorded balance
        m2m.append({
            "label": f"{_MONTHS[m - 1]} {sel_year}",
            "month": m,
            "balance": end,
            "change": None if prev is None else end - prev,
            "change_pct": _pct(prev, end),
        })
        prev = end

    # --- YTD (always the current calendar year) ---
    ytd_start = _balance_before(rows, datetime(this_year, 1, 1))
    if ytd_start is None:
        in_year = [r.balance for r in rows if r.recorded_at.year == this_year]
        ytd_start = in_year[0] if in_year else current
    ytd = {
        "year": this_year,
        "start": ytd_start,
        "current": current,
        "change": current - ytd_start,
        "change_pct": _pct(ytd_start, current),
    }

    # --- Total (all time) ---
    total_start = rows[0].balance if rows else current
    total = {
        "start": total_start,
        "start_at": rows[0].recorded_at.isoformat() if rows else now.isoformat(),
        "current": current,
        "change": current - total_start,
        "change_pct": _pct(total_start, current),
    }

    # --- Specific year (the selected year) ---
    yr_start = _balance_before(rows, datetime(sel_year, 1, 1))
    if yr_start is None:
        in_year = [r.balance for r in rows if r.recorded_at.year == sel_year]
        yr_start = in_year[0] if in_year else None
    if sel_year == this_year:
        yr_end = current
    else:
        yr_end = _balance_before(rows, datetime(sel_year + 1, 1, 1))
    year_block = {
        "year": sel_year,
        "start": yr_start,
        "end": yr_end,
        "change": None if (yr_start is None or yr_end is None) else yr_end - yr_start,
        "change_pct": _pct(yr_start, yr_end),
    }

    return {
        "account_id": account_id,
        "name": account.name,
        "current_balance": current,
        "available_years": years,
        "selected_year": sel_year,
        "month_to_month": m2m,
        "ytd": ytd,
        "total": total,
        "year": year_block,
    }


def deposit_to_account(account_id: int, deposit: DepositRequest, db: Session, scope: Scope):
    # 1. Confirm the account exists and this user has access to it.
    account = ledger_service.require_account(db, account_id, scope)
    if account.is_actively_synced:
        raise HTTPException(
            status_code=400,
            detail="This account's balance is synced from your bank — deposits can't be routed through it by hand.",
        )

    # 2. Trigger the routing logic! (This applies percentages and checks fixed amounts)
    return bucket_service.process_account_deposit(db, account.id, deposit.amount, scope, deposit.income_source_id)
