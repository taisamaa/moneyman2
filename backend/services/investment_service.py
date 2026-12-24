"""Investment tracking: holdings, purchase lots, and gain computation.

An investment account (``AccountModel.is_investment == True``) owns a set of
``HoldingModel`` positions, each of which is made up of one or more
``InvestmentLotModel`` purchase lots. This module turns those lots into the
numbers the UI shows:

  cost basis   = Σ shares × price_per_share            (what you invested)
  market value = Σ shares × current_price              (what it's worth now)
  gain         = market value − cost basis             (all-time)
  short/long   = per-lot, held ≤1yr vs >1yr, "if sold today" (unrealized)
  YTD gain     = current value − value at Jan 1 − contributions this year

Current prices come from ``core.prices`` (cached, free provider) with a
per-holding manual-price fallback for tickers the API can't quote.
"""

from datetime import date, datetime
from typing import Dict, List, Optional

from fastapi import HTTPException
from sqlalchemy import or_
from sqlalchemy.orm import Session

from core.scope import Scope

from core import prices
from models.account import AccountModel
from models.balance_history import BalanceHistoryModel
from models.holding import HoldingModel
from models.investment_lot import InvestmentLotModel
from models.security_price import SecurityPriceModel
from services import settings_service, ledger_service
from core import clock

_LONG_TERM_DAYS = 365  # held strictly more than this = long-term


# ---------------------------------------------------------------------------
# Lookups
# ---------------------------------------------------------------------------

def _get_investment_account(db: Session, account_id: int, scope: Scope) -> AccountModel:
    return ledger_service.require_account(db, account_id, scope)


def reject_if_plaid_synced(account: Optional[AccountModel]) -> None:
    """Plaid owns a synced account's holdings, lots and balance — the next
    sync would silently overwrite any hand edit, so refuse it up front with
    a clear reason instead of letting the change quietly vanish."""
    if account is not None and account.is_actively_synced:
        raise HTTPException(
            status_code=400,
            detail="This account is synced from your brokerage, so its holdings can't be edited by hand — "
                   "they refresh on every sync. Switch it to By hand in Settings → Accounts & syncing to edit them.",
        )


def _get_holding_or_404(db: Session, holding_id: int, scope: Scope) -> HoldingModel:
    """Look up a holding and verify this user has access (via its account) —
    a holding row has no direct user_id semantics of its own that matter
    here, access is via account, so join through AccountModel."""
    accessible_ids = ledger_service.account_ids(db, scope)
    holding = (
        db.query(HoldingModel)
        .filter(HoldingModel.id == holding_id, HoldingModel.account_id.in_(accessible_ids))
        .first()
    )
    if not holding:
        raise HTTPException(status_code=404, detail="Holding not found.")
    return holding


def _get_lot_or_404(db: Session, lot_id: int, scope: Scope) -> InvestmentLotModel:
    accessible_ids = ledger_service.account_ids(db, scope)
    lot = (
        db.query(InvestmentLotModel)
        .join(HoldingModel, InvestmentLotModel.holding_id == HoldingModel.id)
        .filter(InvestmentLotModel.id == lot_id, HoldingModel.account_id.in_(accessible_ids))
        .first()
    )
    if not lot:
        raise HTTPException(status_code=404, detail="Lot not found.")
    return lot


def _get_or_create_holding(
    db: Session, account_id: int, ticker: str, scope: Scope, name: Optional[str] = None
) -> HoldingModel:
    ticker = ticker.strip().upper()
    if not ticker:
        raise HTTPException(status_code=400, detail="Ticker is required.")
    holding = (
        db.query(HoldingModel)
        .filter(HoldingModel.account_id == account_id, HoldingModel.ticker == ticker)
        .first()
    )
    if not holding:
        holding = HoldingModel(user_id=scope.user_id, account_id=account_id, ticker=ticker, name=name)
        db.add(holding)
        db.flush()  # assign id for lot FK
    elif name and not holding.name:
        holding.name = name
    return holding


def _current_price(db: Session, holding: HoldingModel, price_map: Dict[str, float]) -> Optional[float]:
    """Resolve a holding's current price: live/cached quote, else manual.
    For a Plaid-synced account the institution's own reported price wins
    (stored as manual_price by the holdings sync) so positions add up to the
    same balance the brokerage shows, whatever a free quote API says."""
    if holding.manual_price is not None and holding.account is not None and holding.account.is_actively_synced:
        return holding.manual_price
    p = price_map.get(holding.ticker)
    if p is not None:
        return p
    if holding.manual_price is not None:
        return holding.manual_price
    return None


def scoped_investment_accounts(db: Session, scope: Scope) -> List[AccountModel]:
    """Every investment account the Invest tab should show right now: the
    union of hand-entered and Plaid-synced accounts, together — never an
    either/or gated by some household-wide mode. A manual account and its
    own Plaid counterpart can't be double-counted because they're always
    two distinct account rows to begin with (accounts are never both at
    once); nothing here needs to choose between them."""
    return (
        db.query(AccountModel)
        .filter(
            AccountModel.is_investment.is_(True),
            AccountModel.id.in_(ledger_service.account_ids(db, scope)),
        )
        .all()
    )


# ---------------------------------------------------------------------------
# Computation
# ---------------------------------------------------------------------------

def _term_of(acquired_on: Optional[date], as_of: date) -> Optional[str]:
    if acquired_on is None:
        return None
    return "long" if (as_of - acquired_on).days > _LONG_TERM_DAYS else "short"


def _lot_view(lot: InvestmentLotModel, current_price: Optional[float], as_of: date) -> dict:
    cost_basis = lot.shares * lot.price_per_share
    price = current_price if current_price is not None else lot.price_per_share
    market_value = lot.shares * price
    return {
        "id": lot.id,
        "holding_id": lot.holding_id,
        "shares": lot.shares,
        "price_per_share": lot.price_per_share,
        "acquired_on": lot.acquired_on,
        "source": lot.source,
        "cost_basis": round(cost_basis, 2),
        "market_value": round(market_value, 2),
        "gain": round(market_value - cost_basis, 2),
        "term": _term_of(lot.acquired_on, as_of),
        "priced": current_price is not None,
    }


def _holding_view(
    db: Session,
    holding: HoldingModel,
    price_map: Dict[str, float],
    as_of: date,
    timestamp_map: Optional[Dict[str, datetime]] = None,
) -> dict:
    price = _current_price(db, holding, price_map)
    lots = [_lot_view(l, price, as_of) for l in holding.lots]
    shares = sum(l.shares for l in holding.lots)
    cost_basis = sum(lv["cost_basis"] for lv in lots)
    market_value = sum(lv["market_value"] for lv in lots)
    gain = market_value - cost_basis

    # When did this holding's price last actually get fetched? An API quote
    # takes priority (it's what "priced" means); for an unpriceable ticker
    # falling back to a manual price, show when that was last set instead —
    # either way the UI always has something to show for "last updated".
    api_fetched_at = (timestamp_map or {}).get(holding.ticker)
    plaid_synced = bool(holding.account is not None and holding.account.is_actively_synced)
    if plaid_synced and holding.manual_price_at is not None:
        price_updated_at = holding.manual_price_at
        price_source = "plaid"
    elif api_fetched_at is not None:
        price_updated_at = api_fetched_at
        price_source = "api"
    elif holding.manual_price_at is not None:
        price_updated_at = holding.manual_price_at
        price_source = "manual"
    else:
        price_updated_at = None
        price_source = None

    return {
        "id": holding.id,
        "ticker": holding.ticker,
        "name": holding.name,
        "shares": round(shares, 6),
        "current_price": price,
        "priced": price is not None,
        "unpriceable": bool(holding.unpriceable),
        # False when the institution reported no cost basis (lots carried at
        # market price) — gain/gain_pct are then meaningless, not zero.
        "basis_known": not (holding.lots and all(l.source == "plaid_no_basis" for l in holding.lots)),
        "manual_price": holding.manual_price,
        "price_updated_at": price_updated_at,
        "price_source": price_source,
        "cost_basis": round(cost_basis, 2),
        "market_value": round(market_value, 2),
        "gain": round(gain, 2),
        "gain_pct": round(gain / cost_basis * 100, 2) if cost_basis else 0.0,
        "lots": lots,
    }


# How close a self-cached daily snapshot must be to the anchor date (e.g. Jan 1)
# to stand in for a true historical close. Free price tiers (Finnhub included)
# don't offer historical daily candles, so this is the best data we can get
# without a paid API: every day the app refreshes prices it caches that day's
# close, so by the following year, opening the app within this window of
# Jan 1 gives a real (not reconstructed) anchor price automatically.
_ANCHOR_TOLERANCE_DAYS = 21


def _anchor_price(
    db: Session, ticker: str, on: date, scope: Scope
) -> tuple[Optional[float], Optional[str]]:
    """Best available price for ``ticker`` at/near ``on``, plus how it was
    sourced: 'historical' (a true close, when a provider supports it),
    'near_anchor_snapshot' (our own daily-cache snapshot close enough to count),
    or (None, None) when neither exists."""
    close = prices.get_historical_close(db, ticker, on, scope.user_id)
    if close is not None:
        return close, "historical"

    row = (
        db.query(SecurityPriceModel)
        .filter(
            SecurityPriceModel.ticker == ticker.strip().upper(),
            SecurityPriceModel.kind == "current",
            SecurityPriceModel.as_of >= on,
        )
        .order_by(SecurityPriceModel.as_of.asc())
        .first()
    )
    if row is not None and (row.as_of - on).days <= _ANCHOR_TOLERANCE_DAYS:
        return row.price, "near_anchor_snapshot"
    return None, None


def _value_at(
    db: Session, holdings: List[HoldingModel], on: date, scope: Scope
) -> tuple[Optional[float], str]:
    """Total market value of all lots that existed on ``on``, priced at that
    date's close (or our own nearest cached snapshot to it, or a manual price).

    Returns ``(value, basis)``:
      - 'full'        — every needed ticker resolved to a *true* historical close.
      - 'approximate' — every needed ticker resolved, but at least one came from
                        a near-anchor cached snapshot or a manual price rather
                        than a true close on ``on``. Using this is still far
                        more accurate than ignoring pre-period lots entirely,
                        but the number is an estimate, not an exact Jan-1 figure.
      - 'partial'     — at least one needed ticker had no price at all, so the
                        caller must fall back to a narrower calculation (and the
                        returned value is None).
    """
    total = 0.0
    basis = "full"
    any_needed = False
    for h in holdings:
        past_lots = [l for l in h.lots if l.acquired_on is not None and l.acquired_on <= on]
        if not past_lots:
            continue
        any_needed = True
        close, source = _anchor_price(db, h.ticker, on, scope)
        if close is None:
            close = h.manual_price  # best effort — today's manual price, not historical
            source = "manual" if close is not None else None
        if close is None:
            return None, "partial"
        if source != "historical":
            # A near-anchor snapshot or today's manual price approximates the
            # true Jan-1 close but isn't one — downgrade to 'approximate'
            # unless something already made it 'partial'.
            if basis == "full":
                basis = "approximate"
        total += sum(l.shares for l in past_lots) * close
    if not any_needed:
        return 0.0, "full"
    return total, basis


def summarize_account(
    db: Session,
    account: AccountModel,
    price_map: Dict[str, float],
    scope: Scope,
    as_of: Optional[date] = None,
    range_start: Optional[date] = None,
    timestamp_map: Optional[Dict[str, datetime]] = None,
) -> dict:
    """Full investment summary for one account.

    ``range_start`` anchors the period gain (defaults to Jan 1 of the current
    year → "YTD"). If historical anchor prices can't be fetched, period gain is
    returned as None but everything else (all-time + ST/LT) still resolves.
    """
    as_of = as_of or clock.today()
    holdings = list(account.holdings) if hasattr(account, "holdings") else (
        db.query(HoldingModel).filter(HoldingModel.account_id == account.id).all()
    )
    holding_views = [_holding_view(db, h, price_map, as_of, timestamp_map) for h in holdings]
    prices_last_updated = max(
        (hv["price_updated_at"] for hv in holding_views if hv["price_updated_at"] is not None),
        default=None,
    )

    cost_basis = sum(h["cost_basis"] for h in holding_views)
    market_value = sum(h["market_value"] for h in holding_views)
    gain = market_value - cost_basis

    # Unrealized short- vs long-term split, "if sold today".
    st_gain = lt_gain = undated_gain = 0.0
    for hv in holding_views:
        for lv in hv["lots"]:
            if lv["term"] == "short":
                st_gain += lv["gain"]
            elif lv["term"] == "long":
                lt_gain += lv["gain"]
            else:
                undated_gain += lv["gain"]

    # Period (YTD by default) gain.
    anchor = range_start or date(as_of.year, 1, 1)
    value_at_anchor, anchor_basis = _value_at(db, holdings, anchor, scope)
    period_contributions = 0.0
    period_value = 0.0  # current value of the lots bought within the period
    undated_market_value = 0.0  # current value of lots with no acquisition date
    for h in holdings:
        price = _current_price(db, h, price_map)
        for l in h.lots:
            if l.acquired_on is not None and l.acquired_on >= anchor:
                period_contributions += l.shares * l.price_per_share
                unit = price if price is not None else l.price_per_share
                period_value += l.shares * unit
            elif l.acquired_on is None:
                unit = price if price is not None else l.price_per_share
                undated_market_value += l.shares * unit
    if value_at_anchor is not None:
        # Full period return: today's value vs. the value at the period start
        # (true historical close, or our best-effort near-anchor/manual
        # estimate — see _value_at), net of what was contributed during it.
        # This correctly captures price movement on lots bought before the
        # period, unlike the fallback below.
        #
        # `market_value` (used below) totals every lot, including dateless
        # ones (e.g. from a Fidelity CSV import with no per-lot dates — see
        # investment_import_service). `value_at_anchor` and
        # `period_contributions` both only cover DATED lots (_value_at
        # filters on `acquired_on is not None`), so a dateless lot's entire
        # current value used to leak into this formula as pure "period gain"
        # with nothing on the other side to net it against. Subtract it out
        # here — consistent with the fallback branch below, which already
        # documents excluding undated/pre-period price movement as an
        # accepted understatement rather than an overstatement.
        period_gain = round(market_value - undated_market_value - value_at_anchor - period_contributions, 2)
        period_start_value = round(value_at_anchor, 2)
        period_gain_basis = anchor_basis  # 'full' or 'approximate'
    else:
        # No reliable price at the period start (free tiers don't offer
        # historical closes, and we haven't yet cached a same-day snapshot from
        # a prior year) — fall back to the exact unrealized gain on the lots
        # purchased *within* the period. This is precise for those lots, but
        # excludes any price movement on lots bought before the period, so it
        # UNDERSTATES the true period gain for an account with older holdings.
        # Flagged via period_gain_basis so the UI can caveat it honestly.
        period_gain = round(period_value - period_contributions, 2)
        period_start_value = 0.0
        period_gain_basis = "partial"

    def pct(part: float) -> float:
        return round(part / gain * 100, 2) if gain else 0.0

    # While an account is still being itemized (`lot_driven` False) its headline
    # balance stays the user-maintained total; the holdings' live value is shown
    # separately as `itemized_value`. Once "fully itemized", the account's value
    # IS the holdings' value.
    lot_driven = bool(getattr(account, "lot_driven", False))
    itemized_value = round(market_value, 2)
    tracked_total = round(account.balance or 0.0, 2)
    current_value = itemized_value if lot_driven else tracked_total

    return {
        "id": account.id,
        "name": account.name,
        "type": account.type,
        "is_investment": True,
        "is_plaid_synced": bool(account.plaid_account_id),
        # True when there are holdings but NONE has a cost basis (e.g. a 401k
        # that doesn't report one) — the UI shows "basis unavailable" instead
        # of a misleading +$0.00.
        "basis_unavailable": bool(holding_views) and not any(hv["basis_known"] for hv in holding_views),
        "lot_driven": lot_driven,
        "tracked_total": tracked_total,
        "itemized_value": itemized_value,
        "cost_basis": round(cost_basis, 2),
        "current_value": current_value,
        "prices_last_updated": prices_last_updated,
        "gain": round(gain, 2),
        "gain_pct": round(gain / cost_basis * 100, 2) if cost_basis else 0.0,
        "short_term_gain": round(st_gain, 2),
        "short_term_pct": pct(st_gain),
        "long_term_gain": round(lt_gain, 2),
        "long_term_pct": pct(lt_gain),
        "undated_gain": round(undated_gain, 2),
        "period_start": anchor,
        "period_gain": period_gain,
        "period_gain_basis": period_gain_basis,
        "period_start_value": period_start_value,
        "period_contributions": round(period_contributions, 2),
        "holdings": holding_views,
    }


# ---------------------------------------------------------------------------
# Price map + refresh
# ---------------------------------------------------------------------------

def _account_tickers(db: Session, account_ids: List[int]) -> List[str]:
    if not account_ids:
        return []
    # Plaid-synced holdings are priced by Plaid itself — don't spend the
    # free quote API's daily budget (or risk a wrong match on a made-up
    # 401k-fund key) fetching them.
    rows = (
        db.query(HoldingModel.ticker)
        .join(AccountModel, HoldingModel.account_id == AccountModel.id)
        .filter(HoldingModel.account_id.in_(account_ids), or_(AccountModel.plaid_account_id.is_(None), AccountModel.sync_enabled.is_(False)))
        .distinct()
        .all()
    )
    return [r[0] for r in rows]


def build_price_map(
    db: Session, account_ids: List[int], scope: Scope, force: bool = False
) -> Dict[str, float]:
    tickers = _account_tickers(db, account_ids)
    return prices.get_current_prices(db, tickers, scope.user_id, force=force)


def build_price_and_timestamp_maps(
    db: Session, account_ids: List[int], scope: Scope, force: bool = False
) -> tuple[Dict[str, float], Dict[str, datetime]]:
    """Price map + "when was this ticker's price last fetched" map together,
    computing the ticker list once instead of twice. Every caller that needs
    both (most of them — anywhere a holding's `price_updated_at` is shown)
    should use this rather than two separate calls."""
    tickers = _account_tickers(db, account_ids)
    return (
        prices.get_current_prices(db, tickers, scope.user_id, force=force),
        prices.get_price_timestamps(db, tickers),
    )


def list_investment_accounts(
    db: Session, scope: Scope, range_start: Optional[date] = None
) -> List[dict]:
    accounts = scoped_investment_accounts(db, scope)
    account_ids = [a.id for a in accounts]
    price_map, timestamp_map = build_price_and_timestamp_maps(db, account_ids, scope)
    return [
        summarize_account(
            db, a, price_map, scope, range_start=range_start, timestamp_map=timestamp_map
        )
        for a in accounts
    ]


def value_history(
    db: Session,
    scope: Scope,
    account_id: Optional[int] = None,
    start: Optional[date] = None,
    end: Optional[date] = None,
) -> List[dict]:
    """Value-over-time series from balance-history snapshots, for the chart.

    When ``account_id`` is given, returns that account's snapshots; otherwise
    returns the combined portfolio value across all investment accounts,
    forward-filling each account's most recent value at every date a snapshot
    exists (so the total reflects all accounts, not just the one that changed).
    """
    if account_id is not None:
        _get_investment_account(db, account_id, scope)  # 404 for an account in another ledger, not an empty series
    inv_ids = [a.id for a in scoped_investment_accounts(db, scope)]
    if not inv_ids:
        return []

    q = db.query(BalanceHistoryModel).filter(BalanceHistoryModel.account_id.in_(inv_ids))
    if account_id is not None:
        q = q.filter(BalanceHistoryModel.account_id == account_id)
    if start is not None:
        q = q.filter(BalanceHistoryModel.recorded_at >= datetime(start.year, start.month, start.day))
    if end is not None:
        q = q.filter(BalanceHistoryModel.recorded_at <= datetime(end.year, end.month, end.day, 23, 59, 59))
    rows = q.order_by(BalanceHistoryModel.recorded_at.asc()).all()

    if account_id is not None:
        return [
            {"date": r.recorded_at.date().isoformat(), "value": round(r.balance, 2)}
            for r in rows
        ]

    # Portfolio total: walk snapshots in time order, keeping the latest known
    # value per account, and emit the running sum at each snapshot timestamp.
    latest: Dict[int, float] = {}
    series: List[dict] = []
    for r in rows:
        latest[r.account_id] = r.balance
        series.append(
            {"date": r.recorded_at.date().isoformat(), "value": round(sum(latest.values()), 2)}
        )
    return series


def get_account_detail(
    db: Session, account_id: int, scope: Scope, range_start: Optional[date] = None
) -> dict:
    account = _get_investment_account(db, account_id, scope)
    price_map, timestamp_map = build_price_and_timestamp_maps(db, [account.id], scope)
    return summarize_account(
        db, account, price_map, scope, range_start=range_start, timestamp_map=timestamp_map
    )


def rename_ticker(db: Session, holding_id: int, new_ticker: str, scope: Scope) -> dict:
    """Correct a holding's ticker symbol (e.g. a typo like APPL → AAPL). If the
    account already has a holding under the corrected symbol, the lots are merged
    into it; otherwise the symbol is updated in place. Any stale manual price
    (set for the wrong symbol) is cleared so the API can quote the real one."""
    new_ticker = (new_ticker or "").strip().upper()
    if not new_ticker:
        raise HTTPException(status_code=400, detail="Ticker cannot be empty.")

    holding = _get_holding_or_404(db, holding_id, scope)
    reject_if_plaid_synced(holding.account)

    if new_ticker == (holding.ticker or "").upper():
        return {"holding_id": holding.id, "ticker": new_ticker, "merged": False}

    existing = (
        db.query(HoldingModel)
        .filter(
            HoldingModel.account_id == holding.account_id,
            HoldingModel.ticker == new_ticker,
            HoldingModel.id != holding.id,
        )
        .first()
    )
    if existing:
        # Re-point the lots at the existing holding with a direct UPDATE, then
        # forget the stale in-memory collection so deleting the old holding
        # doesn't cascade-delete the (now-moved) lots.
        db.query(InvestmentLotModel).filter(
            InvestmentLotModel.holding_id == holding.id
        ).update({"holding_id": existing.id}, synchronize_session=False)
        db.expire(holding)
        db.delete(holding)
        db.flush()
        existing.unpriceable = False
        existing.manual_price = None
        existing.manual_price_at = None
        target_id = existing.id
        merged = True
    else:
        holding.ticker = new_ticker
        holding.unpriceable = False
        holding.manual_price = None
        holding.manual_price_at = None
        target_id = holding.id
        merged = False
    db.commit()
    return {"holding_id": target_id, "ticker": new_ticker, "merged": merged}


def year_breakdown(db: Session, account_id: Optional[int], scope: Scope) -> dict:
    """Money invested / current value / gain grouped by the *purchase year* of
    each lot (from the acquisition dates the user entered), plus a per-ticker
    rollup within each year. Lots with no date fall in an 'Undated' bucket.

    Everything is exact from the entered lots priced at the latest (once-a-day)
    close — no historical-price reconstruction needed.

    ``account_id=None`` aggregates across *every* investment-tracked account
    (the portfolio view) instead of one — same grouping logic either way, so
    the per-account and portfolio views can never drift out of sync.
    """
    if account_id is not None:
        account = _get_investment_account(db, account_id, scope)
        holdings = db.query(HoldingModel).filter(HoldingModel.account_id == account.id).all()
        price_map = build_price_map(db, [account.id], scope)
    else:
        account = None
        inv_ids = [a.id for a in scoped_investment_accounts(db, scope)]
        holdings = (
            db.query(HoldingModel).filter(HoldingModel.account_id.in_(inv_ids)).all()
            if inv_ids
            else []
        )
        price_map = build_price_map(db, inv_ids, scope)

    # year(str) -> {"invested","value","tickers": {ticker: {...}}}
    years: Dict[str, dict] = {}
    for h in holdings:
        price = _current_price(db, h, price_map)
        for l in h.lots:
            key = str(l.acquired_on.year) if l.acquired_on is not None else "Undated"
            cost = (l.shares or 0.0) * (l.price_per_share or 0.0)
            unit = price if price is not None else (l.price_per_share or 0.0)
            value = (l.shares or 0.0) * unit
            yb = years.setdefault(key, {"invested": 0.0, "value": 0.0, "tickers": {}})
            yb["invested"] += cost
            yb["value"] += value
            tb = yb["tickers"].setdefault(h.ticker, {"invested": 0.0, "value": 0.0})
            tb["invested"] += cost
            tb["value"] += value

    def _pct(inv: float, gain: float) -> float:
        return round(gain / inv * 100, 2) if inv else 0.0

    rows = []
    for key, yb in years.items():
        invested = round(yb["invested"], 2)
        value = round(yb["value"], 2)
        gain = round(value - invested, 2)
        tickers = [
            {
                "ticker": t,
                "invested": round(tb["invested"], 2),
                "value": round(tb["value"], 2),
                "gain": round(tb["value"] - tb["invested"], 2),
                "gain_pct": _pct(tb["invested"], tb["value"] - tb["invested"]),
            }
            for t, tb in sorted(yb["tickers"].items())
        ]
        rows.append({
            "year": key,
            "invested": invested,
            "value": value,
            "gain": gain,
            "gain_pct": _pct(invested, gain),
            "tickers": sorted(tickers, key=lambda x: -x["value"]),
        })

    # Newest year first; keep 'Undated' at the end.
    rows.sort(key=lambda r: (r["year"] != "Undated", r["year"]), reverse=True)

    total_invested = round(sum(r["invested"] for r in rows), 2)
    total_value = round(sum(r["value"] for r in rows), 2)
    total_gain = round(total_value - total_invested, 2)
    return {
        "account_id": account_id,
        "name": account.name if account is not None else "Portfolio",
        "total_invested": total_invested,
        "total_value": total_value,
        "total_gain": total_gain,
        "total_gain_pct": _pct(total_invested, total_gain),
        "years": rows,
    }


def set_lot_driven(db: Session, account_id: int, lot_driven: bool, scope: Scope) -> dict:
    """Flip an account between user-maintained total and holdings-driven balance.

    Turning it ON ("fully itemized") immediately recomputes the balance from the
    holdings' live value and records a history point, so the switch takes effect
    right away. Turning it OFF just hands the balance back to the user (their
    next monthly entry becomes the total again) without changing the number.
    """
    account = _get_investment_account(db, account_id, scope)
    reject_if_plaid_synced(account)
    account.lot_driven = lot_driven
    if lot_driven:
        price_map = build_price_map(db, [account.id], scope, force=True)
        holdings = db.query(HoldingModel).filter(HoldingModel.account_id == account.id).all()
        value = 0.0
        for h in holdings:
            price = _current_price(db, h, price_map)
            for l in h.lots:
                value += l.shares * (price if price is not None else l.price_per_share)
        value = round(value, 2)
        if account.balance != value:
            account.balance = value
            db.add(BalanceHistoryModel(
                user_id=scope.user_id, account_id=account.id, balance=value, source="investment"
            ))
    db.commit()
    return {"account_id": account_id, "lot_driven": lot_driven, "balance": account.balance}


def refresh_prices(db: Session, scope: Scope, force: bool = False) -> dict:
    """Refresh quotes for all investment holdings, then recompute each account's
    derived ``balance`` (= current value) and append a balance-history point."""
    accounts = scoped_investment_accounts(db, scope)
    price_map = build_price_map(db, [a.id for a in accounts], scope, force=force)

    updated = []
    for account in accounts:
        holdings = db.query(HoldingModel).filter(HoldingModel.account_id == account.id).all()
        value = 0.0
        for h in holdings:
            price = _current_price(db, h, price_map)
            for l in h.lots:
                value += l.shares * (price if price is not None else l.price_per_share)
        value = round(value, 2)
        # Only "fully itemized" accounts have their balance driven by holdings.
        # While an account is still being itemized we leave its user-maintained
        # total untouched so the monthly number the user enters isn't clobbered.
        if getattr(account, "lot_driven", False) and account.balance != value:
            account.balance = value
            db.add(
                BalanceHistoryModel(
                    user_id=scope.user_id, account_id=account.id, balance=value, source="investment"
                )
            )
        updated.append({
            "account_id": account.id,
            "current_value": value,
            "lot_driven": bool(getattr(account, "lot_driven", False)),
        })
    db.commit()
    return {
        "priced_tickers": len(price_map),
        "price_api_configured": settings_service.price_api_configured(db, scope.user_id),
        "accounts": updated,
    }


# ---------------------------------------------------------------------------
# Lot / holding mutations
# ---------------------------------------------------------------------------

def add_lot(
    db: Session,
    account_id: int,
    ticker: str,
    shares: float,
    price_per_share: float,
    acquired_on: Optional[date],
    scope: Scope,
    name: Optional[str] = None,
    source: str = "manual",
) -> dict:
    account = _get_investment_account(db, account_id, scope)
    reject_if_plaid_synced(account)
    if shares <= 0 or price_per_share < 0:
        raise HTTPException(status_code=400, detail="Shares must be > 0 and price ≥ 0.")
    if not account.is_investment:
        account.is_investment = True  # first lot opts the account into investment tracking
    holding = _get_or_create_holding(db, account_id, ticker, scope, name)
    lot = InvestmentLotModel(
        user_id=scope.user_id,
        holding_id=holding.id,
        shares=shares,
        price_per_share=price_per_share,
        acquired_on=acquired_on,
        source=source,
    )
    db.add(lot)
    db.commit()
    db.refresh(holding)
    price_map, timestamp_map = build_price_and_timestamp_maps(db, [account_id], scope)
    return _holding_view(db, holding, price_map, clock.today(), timestamp_map)


def update_lot(
    db: Session,
    lot_id: int,
    scope: Scope,
    shares: Optional[float] = None,
    price_per_share: Optional[float] = None,
    acquired_on: Optional[date] = None,
) -> dict:
    lot = _get_lot_or_404(db, lot_id, scope)
    reject_if_plaid_synced(lot.holding.account)
    if shares is not None:
        if shares <= 0:
            raise HTTPException(status_code=400, detail="Shares must be > 0.")
        lot.shares = shares
    if price_per_share is not None:
        lot.price_per_share = price_per_share
    if acquired_on is not None:
        lot.acquired_on = acquired_on
    db.commit()
    holding = db.query(HoldingModel).filter(HoldingModel.id == lot.holding_id).first()
    price_map, timestamp_map = build_price_and_timestamp_maps(db, [holding.account_id], scope)
    return _holding_view(db, holding, price_map, clock.today(), timestamp_map)


def delete_lot(db: Session, lot_id: int, scope: Scope) -> dict:
    lot = _get_lot_or_404(db, lot_id, scope)
    reject_if_plaid_synced(lot.holding.account)
    holding = db.query(HoldingModel).filter(HoldingModel.id == lot.holding_id).first()
    db.delete(lot)
    db.flush()
    # Drop the holding too if it has no lots left.
    remaining = (
        db.query(InvestmentLotModel).filter(InvestmentLotModel.holding_id == holding.id).count()
    )
    if remaining == 0:
        db.delete(holding)
    db.commit()
    return {"deleted_lot": lot_id, "holding_removed": remaining == 0}


def set_manual_price(db: Session, holding_id: int, price: float, scope: Scope) -> dict:
    holding = _get_holding_or_404(db, holding_id, scope)
    reject_if_plaid_synced(holding.account)
    holding.manual_price = price
    holding.manual_price_at = datetime.utcnow()
    holding.unpriceable = True
    db.commit()
    price_map, timestamp_map = build_price_and_timestamp_maps(db, [holding.account_id], scope)
    return _holding_view(db, holding, price_map, clock.today(), timestamp_map)


def add_contribution(
    db: Session,
    account_id: int,
    amount: float,
    on: date,
    splits: List[dict],
    scope: Scope,
) -> dict:
    """Record a dollar contribution split across holdings by percentage.

    Each split ``{"ticker": str, "pct": float}`` becomes a lot: its dollar share
    of the contribution is converted to shares using the security's closing
    price on ``on`` (falls back to any manual price). Models 401k monthly and
    Roth annual contributions with a %-split into investments.
    """
    account = _get_investment_account(db, account_id, scope)
    reject_if_plaid_synced(account)
    total_pct = sum(s.get("pct", 0) for s in splits)
    if amount <= 0:
        raise HTTPException(status_code=400, detail="Contribution amount must be > 0.")
    if round(total_pct, 2) != 100.0:
        raise HTTPException(status_code=400, detail=f"Split percentages must sum to 100 (got {total_pct}).")
    if not account.is_investment:
        account.is_investment = True

    created = []
    warnings = []
    for s in splits:
        ticker = s["ticker"].strip().upper()
        dollars = amount * (s["pct"] / 100.0)
        holding = _get_or_create_holding(db, account_id, ticker, scope, s.get("name"))
        close = prices.get_historical_close(db, ticker, on, scope.user_id) or holding.manual_price
        if not close:
            warnings.append(
                f"No price for {ticker} on {on.isoformat()}; enter shares/price manually."
            )
            continue
        shares = dollars / close
        db.add(
            InvestmentLotModel(
                user_id=scope.user_id,
                holding_id=holding.id,
                shares=shares,
                price_per_share=close,
                acquired_on=on,
                source="contribution",
            )
        )
        created.append({"ticker": ticker, "shares": round(shares, 6), "price": close})
    db.commit()
    return {"account_id": account_id, "created": created, "warnings": warnings}


# ---------------------------------------------------------------------------
# Auto (Plaid) mode metrics — only what Plaid's data can actually support
# ---------------------------------------------------------------------------
#
# Price-based YTD gain, the short/long-term split and the by-purchase-year
# breakdown all need per-lot purchase dates, which brokerages don't send
# through Plaid — so Auto mode drops them. What Plaid DOES give reliably:
# current value, cost basis (where the institution reports it), security
# types (allocation), and investment transactions (dividends/interest,
# contributions, and the cash-sweep buys/sells that make up the HYSA).

_ALLOCATION_LABELS = {
    "equity": "Stocks",
    "etf": "ETFs",
    "mutual fund": "Mutual funds",
    "cash": "Cash & money market",
    "fixed income": "Bonds",
    "cryptocurrency": "Crypto",
}
_DIVIDEND_SUBTYPES = {
    "dividend", "qualified dividend", "non-qualified dividend", "interest",
    "long-term capital gain", "short-term capital gain", "interest receivable",
}
_CASH_FLOW_SUBTYPES = {"contribution", "deposit", "rollover", "withdrawal", "distribution", "transfer"}


def get_auto_insights(db: Session, scope: Scope) -> dict:
    """Allocation by asset class, dividend/interest income and net
    contributions (year-to-date and trailing 12 months) for the synced
    investment accounts. Returns zeros/empty lists — never errors — when
    there's nothing synced yet."""
    from models.investment_transaction import InvestmentTransactionModel

    accounts = [a for a in scoped_investment_accounts(db, scope) if a.plaid_account_id]
    ids = [a.id for a in accounts]
    price_map: Dict[str, float] = {}

    allocation: Dict[str, float] = {}
    total = 0.0
    for h in db.query(HoldingModel).filter(HoldingModel.account_id.in_(ids)).all() if ids else []:
        price = _current_price(db, h, price_map)
        for lot in h.lots:
            value = lot.shares * (price if price is not None else lot.price_per_share)
            label = _ALLOCATION_LABELS.get((h.security_type or "").lower(), "Other")
            allocation[label] = allocation.get(label, 0.0) + value
            total += value

    today = clock.today()
    year_start = date(today.year, 1, 1)
    twelve_months_ago = date(today.year - 1, today.month, min(today.day, 28))
    dividends_ytd = dividends_12m = contributions_ytd = contributions_12m = 0.0
    have_transactions = False
    if ids:
        rows = db.query(InvestmentTransactionModel).filter(InvestmentTransactionModel.account_id.in_(ids)).all()
        have_transactions = bool(rows)
        for t in rows:
            sub = (t.subtype or "").lower()
            typ = (t.type or "").lower()
            # Plaid's sign: negative amount = cash credited to the account.
            if typ == "cash" and sub in _DIVIDEND_SUBTYPES:
                income = -t.amount
                if t.date >= year_start:
                    dividends_ytd += income
                if t.date >= twelve_months_ago:
                    dividends_12m += income
            elif typ in ("cash", "transfer") and sub in _CASH_FLOW_SUBTYPES:
                flow = -t.amount
                if t.date >= year_start:
                    contributions_ytd += flow
                if t.date >= twelve_months_ago:
                    contributions_12m += flow

    return {
        "allocation": [
            {"label": label, "value": round(v, 2), "pct": round(v / total * 100, 1) if total else 0.0}
            for label, v in sorted(allocation.items(), key=lambda kv: -kv[1])
        ],
        "dividends_ytd": round(dividends_ytd, 2),
        "dividends_12m": round(dividends_12m, 2),
        "net_contributions_ytd": round(contributions_ytd, 2),
        "net_contributions_12m": round(contributions_12m, 2),
        "have_transactions": have_transactions,
    }


def get_cash_activity(db: Session, account_id: int, scope: Scope, limit: int = 100) -> List[dict]:
    """Activity feed for a HYSA carved out of a brokerage's cash sweep: the
    buys (money in) and sells (money out) of the sweep fund. Only buys/sells
    are listed — the matching dividend rows would double-count, since Plaid
    also reports the reinvestment as a buy of the same fund."""
    from models.investment_transaction import InvestmentTransactionModel
    from services.plaid_investment_sync_service import CASH_SUFFIX, CASH_SWEEP_TICKERS

    account = ledger_service.require_account(db, account_id, scope)
    if not (account.plaid_account_id or "").endswith(CASH_SUFFIX):
        return []
    parent_plaid_id = account.plaid_account_id[: -len(CASH_SUFFIX)]
    parent = db.query(AccountModel).filter(AccountModel.plaid_account_id == parent_plaid_id).first()
    if parent is None:
        return []
    rows = (
        db.query(InvestmentTransactionModel)
        .filter(
            InvestmentTransactionModel.account_id == parent.id,
            InvestmentTransactionModel.ticker.in_(CASH_SWEEP_TICKERS),
            InvestmentTransactionModel.type.in_(["buy", "sell"]),
        )
        .order_by(InvestmentTransactionModel.date.desc(), InvestmentTransactionModel.id.desc())
        .limit(limit)
        .all()
    )
    out = []
    for t in rows:
        value = abs((t.quantity or 0.0) * (t.price or 1.0))
        signed = value if t.type == "buy" else -value
        out.append({
            "id": t.id, "date": t.date.isoformat(), "description": t.name or t.ticker,
            "amount": round(signed, 2), "kind": "deposit" if signed >= 0 else "withdrawal",
        })
    return out
