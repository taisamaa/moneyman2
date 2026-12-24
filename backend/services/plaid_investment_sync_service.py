"""Pull brokerage / 401k / IRA holdings from a linked Plaid Item into the
app's investment tables (HoldingModel + InvestmentLotModel), so they show up
in the Invest tab and in net worth.

Key design points:

* A Plaid investment account becomes an ordinary AccountModel with
  ``is_investment=True`` and ``plaid_account_id`` set — deliberately NOT
  ``is_plaid_linked``, which means "expense-only account, excluded from net
  worth" (see AccountModel). Plaid owns these accounts' balance and holdings,
  so they're read-only in the app (see investment_service's guards).
* Holdings are a *snapshot*, upserted by (account, ticker) on every sync:
  Plaid's positions replace whatever lots were there, and positions Plaid no
  longer reports are removed. No transaction-by-transaction reconstruction —
  Plaid only exposes ~2 years of investment transactions, so rebuilding
  cost basis from them would be wrong for older positions; the holding's own
  cost_basis / tax_lots from the institution is the source of truth.
* The whole thing is best-effort and isolated from the expense sync: any
  failure is recorded on the Item (investments_status / investments_error)
  and NEVER propagates — a holdings problem must not mark the bank "error"
  or stop its transactions from syncing.
"""
import json
import logging
import re
from datetime import date, datetime, timedelta, timezone
from typing import Dict, List, Optional

import plaid
from plaid.model.investments_holdings_get_request import InvestmentsHoldingsGetRequest
from plaid.model.investments_transactions_get_request import InvestmentsTransactionsGetRequest
from plaid.model.investments_transactions_get_request_options import InvestmentsTransactionsGetRequestOptions
from sqlalchemy.orm import Session

from models.account import AccountModel
from models.holding import HoldingModel
from models.balance_history import BalanceHistoryModel
from models.investment_lot import InvestmentLotModel
from models.investment_transaction import InvestmentTransactionModel
from models.plaid_item import PlaidItemModel
from core import clock

logger = logging.getLogger(__name__)

# Fidelity's cash-sweep / core money-market funds. In a TAXABLE brokerage these
# are the account's cash, not an investment the user picked — so they're
# carved out into a separate HYSA account (balance + activity) instead of
# cluttering the holdings and gain figures. (Retirement accounts keep theirs:
# IRA/401k cash has to stay inside the tax-advantaged account.)
CASH_SWEEP_TICKERS = {"SPAXX", "FDRXX", "FZFXX", "FZDXX", "FCASH"}
_TAXABLE_SUBTYPES = {"brokerage"}
_TAXABLE_LOCAL_TYPES = {"Stocks"}
HYSA_TYPE = "HYSA"
CASH_SUFFIX = ":cash"

# Plaid investment-transaction history horizon (its hard cap is 730 days).
_TXN_HISTORY_DAYS = 730
_TXN_PAGE = 500

_INVESTMENT_TYPES = {"investment", "brokerage"}

# Plaid account subtype -> the account "type" label the rest of the app
# already uses for manually created investment accounts (401k, Roth IRA,
# Stocks, ...), so icons/labels/sorting behave the same for both.
_SUBTYPE_LABELS = {
    "401k": "401k",
    "401a": "401a",
    "403b": "403b",
    "roth": "Roth IRA",
    "roth 401k": "Roth 401k",
    "ira": "IRA",
    "sep ira": "SEP IRA",
    "simple ira": "SIMPLE IRA",
    "brokerage": "Stocks",
    "529": "529",
    "hsa": "HSA",
    "pension": "Pension",
    "rollover": "Rollover IRA",
    # v0.14.0: more Plaid subtypes the Invest tab groups (Retirement vs Savings) instead of letting them fall back to title case
    "457b": "457(b)",
    "roth 403b": "Roth 403(b)",
    "retirement": "Retirement",
    "stock plan": "Stock plan",
    "thrift savings plan": "TSP",
    "profit sharing plan": "Profit sharing",
    "keogh": "Keogh",
    "crypto exchange": "Crypto",
    "mutual fund": "Mutual fund",
    "trust": "Trust",
    "ugma": "UGMA",
    "utma": "UTMA",
}


def is_investment_plaid_type(plaid_type: Optional[str]) -> bool:
    return (plaid_type or "").lower() in _INVESTMENT_TYPES


def account_type_label(subtype: Optional[str]) -> str:
    key = (subtype or "").lower().strip()
    if key in _SUBTYPE_LABELS:
        return _SUBTYPE_LABELS[key]
    return subtype.title() if subtype else "Stocks"


def _error_code(exc: plaid.ApiException) -> Optional[str]:
    try:
        return json.loads(exc.body).get("error_code")
    except Exception:
        return None


def _get(obj, key, default=None):
    """Plaid SDK models and plain dicts both support item access; .get() is
    only on some — this works on either."""
    try:
        value = obj[key]
    except (KeyError, TypeError, AttributeError):
        return default
    return default if value is None else value


def _holding_key(security) -> tuple[str, Optional[str]]:
    """(ticker, display name) for a Plaid security. Tickers are only a local
    grouping key here (prices come from Plaid, see investment_service), so a
    401k fund with no ticker still needs a stable, unique-per-account key."""
    name = _get(security, "name")
    symbol = (_get(security, "ticker_symbol") or "").strip().upper()
    if symbol and not symbol.startswith("CUR:"):
        return re.sub(r"\s+", "", symbol), name
    if _get(security, "is_cash_equivalent", False) or _get(security, "type") == "cash":
        return "CASH", name or "Cash"
    if name:
        slug = re.sub(r"[^A-Z0-9]+", "-", name.upper()).strip("-")[:24]
        if slug:
            return slug, name
    sec_id = _get(security, "security_id", "UNKNOWN")
    return f"SEC-{str(sec_id)[:8].upper()}", name


def _lots_for_position(holding, quantity: float, price: float) -> List[dict]:
    """Lots for one Plaid holding. Prefers the institution's real tax lots
    (dated, so short/long-term gains work) when they add up to the position;
    otherwise a single undated lot from the position's total cost basis
    (falling back to the current price — i.e. zero gain — when the
    institution doesn't report a basis, which is common for 401k funds)."""
    tax_lots = _get(holding, "tax_lots") or []
    dated = []
    for lot in tax_lots:
        q = _get(lot, "quantity")
        if not q or q <= 0:
            continue
        basis = _get(lot, "cost_basis")
        unit = _get(lot, "purchase_price")
        if unit is None and basis is not None:
            unit = basis / q
        purchased = _get(lot, "original_purchase_datetime")
        acquired = purchased.date() if hasattr(purchased, "date") else purchased
        dated.append({
            "shares": float(q), "price": float(unit if unit is not None else price),
            "acquired_on": acquired, "basis_known": unit is not None,
        })
    if dated and abs(sum(l["shares"] for l in dated) - quantity) <= max(0.01, quantity * 0.01):
        return dated

    basis = _get(holding, "cost_basis")
    known = basis is not None and bool(quantity)
    unit = (basis / quantity) if known else price
    return [{"shares": quantity, "price": float(unit), "acquired_on": None, "basis_known": known}]


def convert_investment_accounts(db: Session, local_accounts: Dict[str, AccountModel], plaid_accounts) -> int:
    """Self-heal: an investment account committed before this feature
    existed was created as a plain expense account (is_plaid_linked) that
    net worth ignores and the Invest tab can't see. Flip any account Plaid
    reports as an investment type over to a real investment account.
    Returns how many were converted."""
    converted = 0
    for pa in plaid_accounts or []:
        account = local_accounts.get(_get(pa, "account_id"))
        if account is None or not is_investment_plaid_type(str(_get(pa, "type", ""))):
            continue
        if not account.is_investment or account.is_plaid_linked:
            account.is_investment = True
            account.is_plaid_linked = False
            account.lot_driven = False  # balance stays Plaid's reported total
            account.type = account_type_label(str(_get(pa, "subtype")) if _get(pa, "subtype") else None)
            converted += 1
    if converted:
        db.commit()
        logger.info("Converted %s Plaid account(s) to investment accounts.", converted)
    return converted


def cash_account_plaid_id(parent: AccountModel) -> str:
    """Synthetic plaid_account_id for the HYSA carved out of `parent` —
    unique per parent, and never a real Plaid id, so a sync can tell it apart
    from an account Plaid itself reports."""
    return f"{parent.plaid_account_id}{CASH_SUFFIX}"


def is_carved_cash_account(account: AccountModel) -> bool:
    return bool(account.plaid_account_id and account.plaid_account_id.endswith(CASH_SUFFIX))


def _is_taxable(parent: AccountModel, plaid_subtypes: Dict[str, str]) -> bool:
    subtype = (plaid_subtypes.get(parent.plaid_account_id) or "").lower()
    return subtype in _TAXABLE_SUBTYPES or (not subtype and parent.type in _TAXABLE_LOCAL_TYPES)


def _record_balance(db: Session, account: AccountModel, balance: float) -> None:
    """One balance_history point when the balance moves (or on first sync)."""
    last = (
        db.query(BalanceHistoryModel)
        .filter(BalanceHistoryModel.account_id == account.id)
        .order_by(BalanceHistoryModel.id.desc())
        .first()
    )
    if last is None or abs((last.balance or 0.0) - balance) > 1e-9:
        db.add(BalanceHistoryModel(
            user_id=account.user_id, account_id=account.id, balance=balance, source="plaid",
        ))


def _upsert_cash_account(
    db: Session, item: PlaidItemModel, parent: AccountModel, cash_value: float
) -> AccountModel:
    """The HYSA account for a taxable brokerage's cash sweep — created on
    first sight, then kept in step with the SPAXX value on every sync."""
    plaid_id = cash_account_plaid_id(parent)
    child = db.query(AccountModel).filter(AccountModel.plaid_account_id == plaid_id).first()
    if child is None:
        base = f"{item.institution_name or 'Brokerage'} HYSA"
        name = base
        taken = {
            n for (n,) in db.query(AccountModel.name).filter(AccountModel.ledger_id == parent.ledger_id)
        }
        if name in taken:
            name = f"{base} ({parent.name})"
        child = AccountModel(
            user_id=parent.user_id, ledger_id=parent.ledger_id, name=name, type=HYSA_TYPE, balance=cash_value,
            is_investment=False, lot_driven=False, is_liability=False, is_plaid_linked=False,
            plaid_item_id=item.id, plaid_account_id=plaid_id,
        )
        db.add(child)
        db.flush()  # the cash account is in the brokerage's ledger, so whoever sees the brokerage sees its cash
    child.balance = cash_value
    _record_balance(db, child, cash_value)
    return child


def sync_item_investments(
    db: Session,
    client,
    item: PlaidItemModel,
    access_token: str,
    local_accounts: Dict[str, AccountModel],
    plaid_accounts,
) -> Optional[dict]:
    """Best-effort holdings + transactions sync for one Item. Never raises."""
    try:
        convert_investment_accounts(db, local_accounts, plaid_accounts)
        investment_accounts = {
            pid: a for pid, a in local_accounts.items()
            if a.is_investment and not is_carved_cash_account(a)
        }
        if not investment_accounts:
            return None
        plaid_subtypes = {
            _get(pa, "account_id"): str(_get(pa, "subtype", "") or "") for pa in plaid_accounts or []
        }
        plaid_totals = {}
        for pa in plaid_accounts or []:
            balances = _get(pa, "balances")
            current = _get(balances, "current") if balances is not None else None
            if current is not None:
                plaid_totals[_get(pa, "account_id")] = float(current)
        summary = _sync_holdings(
            db, client, item, access_token, investment_accounts, local_accounts,
            plaid_subtypes, plaid_totals,
        )
        if summary is not None:
            known_securities = summary.pop("securities", {})
            summary["investment_transactions"] = _sync_investment_transactions(
                db, client, item, access_token, investment_accounts, known_securities,
            )
        return summary
    except Exception as e:  # noqa: BLE001 — isolation is the whole point
        db.rollback()
        logger.warning(
            "Plaid investments sync failed for item %s (%s): %s",
            item.id, item.institution_name, e,
        )
        try:
            item.investments_status = "error"
            item.investments_error = str(e)[:500]
            db.commit()
        except Exception:  # noqa: BLE001
            db.rollback()
        return None


def _sync_holdings(
    db, client, item, access_token, investment_accounts, local_accounts, plaid_subtypes, plaid_totals,
) -> Optional[dict]:
    try:
        response = client.investments_holdings_get(
            InvestmentsHoldingsGetRequest(access_token=access_token)
        )
    except plaid.ApiException as e:
        code = _error_code(e)
        # These are expected states, not failures worth alarming over.
        if code in ("ADDITIONAL_CONSENT_REQUIRED", "INVALID_PRODUCT"):
            status_, msg = "needs_consent", (
                "This bank was linked before investments were requested — "
                "tap “Enable investments” to grant it."
            )
        elif code in ("PRODUCTS_NOT_SUPPORTED", "NO_INVESTMENT_ACCOUNTS"):
            status_, msg = "unsupported", "This institution doesn't provide investment holdings through Plaid."
        elif code == "PRODUCT_NOT_READY":
            status_, msg = "error", "Plaid is still preparing investment data — will retry next sync."
        else:
            status_, msg = "error", f"Plaid investments error: {code or e.body}"
        item.investments_status = status_
        item.investments_error = msg
        db.commit()
        logger.info("Plaid investments for item %s: %s (%s)", item.id, status_, code)
        return None

    securities = {_get(s, "security_id"): s for s in (_get(response, "securities") or [])}
    by_account: Dict[str, List] = {}
    for h in _get(response, "holdings") or []:
        by_account.setdefault(_get(h, "account_id"), []).append(h)

    summary = {"accounts": 0, "holdings": 0}
    now = datetime.now(timezone.utc).replace(tzinfo=None)

    for plaid_account_id, account in investment_accounts.items():
        taxable = _is_taxable(account, plaid_subtypes)
        positions: Dict[str, dict] = {}
        cash_value = 0.0
        for h in by_account.get(plaid_account_id, []):
            quantity = float(_get(h, "quantity", 0.0))
            if quantity == 0:
                continue
            security = securities.get(_get(h, "security_id"), {})
            ticker, name = _holding_key(security)
            price = float(_get(h, "institution_price", 0.0) or _get(security, "close_price", 0.0) or 0.0)
            if taxable and ticker in CASH_SWEEP_TICKERS:
                # The account's cash sweep — carved out into the HYSA below
                # instead of being listed as a holding.
                cash_value += float(_get(h, "institution_value", quantity * price))
                continue
            if ticker == "CASH":
                # Cash has no meaningful share price — model it as N dollars
                # at $1 so it sums correctly.
                quantity, price = float(_get(h, "institution_value", quantity)), 1.0
            lots = _lots_for_position(h, quantity, price)
            existing = positions.get(ticker)
            if existing:  # two Plaid positions collapsing to the same key
                existing["lots"].extend(lots)
            else:
                positions[ticker] = {
                    "name": name, "price": price, "lots": lots,
                    "security_type": _get(security, "type"),
                }

        existing_holdings = {
            h.ticker: h for h in db.query(HoldingModel).filter(HoldingModel.account_id == account.id)
        }
        for ticker, pos in positions.items():
            holding = existing_holdings.pop(ticker, None)
            if holding is None:
                holding = HoldingModel(user_id=account.user_id, account_id=account.id, ticker=ticker)
                db.add(holding)
                db.flush()
            holding.name = pos["name"] or holding.name
            holding.security_type = str(pos["security_type"]) if pos["security_type"] else None
            # Plaid's own price is what values the position (see
            # investment_service._current_price) — same figure as the
            # account's reported balance.
            holding.manual_price = pos["price"]
            holding.manual_price_at = now
            holding.unpriceable = False
            db.query(InvestmentLotModel).filter(InvestmentLotModel.holding_id == holding.id).delete()
            for lot in pos["lots"]:
                db.add(InvestmentLotModel(
                    user_id=account.user_id,
                    holding_id=holding.id,
                    shares=lot["shares"],
                    price_per_share=lot["price"],
                    acquired_on=lot["acquired_on"],
                    # "plaid_no_basis": the institution reported no cost basis, so the
                    # lot is carried at market price (zero gain). Marked so the UI can
                    # say "basis unavailable" rather than show a fake +$0.00 gain.
                    source="plaid" if lot["basis_known"] else "plaid_no_basis",
                ))
            summary["holdings"] += 1
        for stale in existing_holdings.values():  # no longer held at the institution
            db.delete(stale)

        # Cash-sweep -> HYSA. The brokerage's own balance is Plaid's total
        # MINUS the cash moved out, so nothing is counted twice.
        child_id = cash_account_plaid_id(account)
        if taxable and (cash_value > 0 or child_id in local_accounts):
            child = _upsert_cash_account(db, item, account, round(cash_value, 2))
            local_accounts[child_id] = child
            total = plaid_totals.get(plaid_account_id)
            if total is not None:
                account.balance = round(total - child.balance, 2)
                _record_balance(db, account, account.balance)
        summary["accounts"] += 1

    item.investments_status = "ok"
    item.investments_error = None
    item.last_investments_sync_at = now
    db.commit()
    logger.info("Plaid investments sync OK for item %s (%s): %s", item.id, item.institution_name, summary)
    # Handed to the transaction sync below so a transaction whose security
    # Plaid doesn't repeat in that response can still be given its ticker.
    summary["securities"] = securities
    return summary


def _sync_investment_transactions(
    db, client, item, access_token, investment_accounts, known_securities=None
) -> int:
    """Pull up to 730 days of brokerage/401k transactions (buys, sells,
    dividends, contributions, fees). Additive by (account, Plaid id) — Plaid's
    investment transactions are immutable once posted, so existing rows are
    left alone. A failure here NEVER undoes the holdings sync that already
    committed: it's noted on the Item and retried next sync."""
    end = clock.today()
    start = end - timedelta(days=_TXN_HISTORY_DAYS)
    by_plaid_id = investment_accounts
    added = 0
    try:
        offset, total = 0, None
        securities: Dict[str, dict] = dict(known_securities or {})
        while total is None or offset < total:
            response = client.investments_transactions_get(InvestmentsTransactionsGetRequest(
                access_token=access_token, start_date=start, end_date=end,
                options=InvestmentsTransactionsGetRequestOptions(count=_TXN_PAGE, offset=offset),
            ))
            for sec in _get(response, "securities") or []:
                securities[_get(sec, "security_id")] = sec
            batch = _get(response, "investment_transactions") or []
            total = int(_get(response, "total_investment_transactions", len(batch)))
            existing = {
                (r.account_id, r.plaid_transaction_id)
                for r in db.query(InvestmentTransactionModel.account_id, InvestmentTransactionModel.plaid_transaction_id)
                .filter(InvestmentTransactionModel.account_id.in_([a.id for a in by_plaid_id.values()]))
            }
            for t in batch:
                account = by_plaid_id.get(_get(t, "account_id"))
                if account is None:
                    continue
                tid = _get(t, "investment_transaction_id")
                if (account.id, tid) in existing:
                    continue
                ticker, _name = _holding_key(securities.get(_get(t, "security_id"), {})) if _get(t, "security_id") else (None, None)
                db.add(InvestmentTransactionModel(
                    user_id=account.user_id, account_id=account.id, plaid_transaction_id=tid,
                    date=_get(t, "date"), name=_get(t, "name"),
                    type=str(_get(t, "type")) if _get(t, "type") is not None else None,
                    subtype=str(_get(t, "subtype")) if _get(t, "subtype") is not None else None,
                    ticker=ticker, quantity=_get(t, "quantity"), price=_get(t, "price"),
                    amount=float(_get(t, "amount", 0.0)),
                ))
                existing.add((account.id, tid))
                added += 1
            if not batch:
                break
            offset += len(batch)
        db.commit()
    except plaid.ApiException as e:
        db.rollback()
        code = _error_code(e)
        logger.info("Plaid investment transactions for item %s: %s", item.id, code or e.body)
        if code not in ("PRODUCTS_NOT_SUPPORTED", "NO_INVESTMENT_ACCOUNTS", "ADDITIONAL_CONSENT_REQUIRED", "INVALID_PRODUCT"):
            item.investments_error = f"Holdings synced; transaction history failed ({code or 'error'}) — will retry."
            db.commit()
    except Exception as e:  # noqa: BLE001
        db.rollback()
        logger.warning("Plaid investment transactions failed for item %s: %s", item.id, e)
        item.investments_error = "Holdings synced; transaction history failed — will retry."
        db.commit()
    return added
