"""Money moved between the member's own accounts, found by structure rather than by any bank's wording (v0.14.0).

Two kinds of move, both proposals the member confirms (nothing is linked automatically):
  - checking -> a brokerage: a cash deposit that arrived in a (non-retirement) investment account, paired with the bank transaction of the
    same amount that left a few days earlier. Confirming it re-kinds the bank line to `hysa_to` ("money set aside") so it stops counting as
    spending, and lets the Savings tab say where the money went: moved, invested, still cash.
  - bank -> bank: an outflow and an equal inflow in two different accounts within a few days (checking to savings, to a card). Text such as
    "transfer" or an HYSA on one side is required, so two unrelated $50 items are not offered as a pair. Confirming re-kinds both lines.

The previous kinds are kept on the link so unlinking puts everything back (unless the member changed a line's kind meanwhile, which is left alone).
A rejected pair is remembered and never proposed again. Nothing here is Fidelity-specific.
"""
import re
from collections import defaultdict
from datetime import date, timedelta
from typing import Dict, List, Optional

from fastapi import HTTPException
from sqlalchemy import func
from sqlalchemy.orm import Session

from core import clock
from core.scope import Scope
from models.account import AccountModel
from models.holding import HoldingModel
from models.invest import TransferLinkModel
from models.investment_transaction import InvestmentTransactionModel
from models.transaction import TransactionModel
from services import invest_service, ledger_service
from services.plaid_investment_sync_service import is_carved_cash_account

_EPS = 0.015
_LOOKBACK_DAYS = 400
_DAYS_BEFORE = 5  # the bank line may be this many days before the arrival
_DAYS_AFTER = 1
_BANK_DAYS = 3
_OUT_KINDS = ("expense", "uncategorized", "hysa_to", "billpay")
_IN_KINDS = ("income", "credit", "uncategorized", "hysa_from")
_TRANSFER_TEXT = re.compile(r"transfer|xfer|\bach\b|internal|online banking|to savings|from savings|to checking|from checking|brokerage|move money", re.I)
_BUY_TOLERANCE = 1.0  # dollars: a fractional-share split of a dollar order sums to within this of the round amount
_DOLLAR_PCT = 0.001


def _bank_accounts(db: Session, scope: Scope) -> Dict[int, AccountModel]:
    ids = ledger_service.account_ids(db, scope)
    return {a.id: a for a in db.query(AccountModel).filter(AccountModel.id.in_(ids)).all() if not a.is_investment}


def _investment_accounts(db: Session, scope: Scope) -> Dict[int, AccountModel]:
    ids = ledger_service.account_ids(db, scope)
    tags = invest_service.load_tags(db, scope.ledger_id)
    return {a.id: a for a in db.query(AccountModel).filter(AccountModel.id.in_(ids), AccountModel.is_investment.is_(True)).all()
            if invest_service.account_group(a, tags) in ("cash", "invest")}


def _links(db: Session, ledger_id: int) -> List[TransferLinkModel]:
    return db.query(TransferLinkModel).filter(TransferLinkModel.ledger_id == ledger_id).all()


def _txn_dict(t: TransactionModel, accounts: Dict[int, AccountModel]) -> dict:
    a = accounts.get(t.account_id)
    return {"id": t.id, "date": t.date.isoformat(), "description": t.description, "amount": round(t.amount, 2), "kind": t.kind,
            "account_id": t.account_id, "account_name": a.name if a else None}


def _is_deposit(row: InvestmentTransactionModel) -> bool:
    """Cash that arrived in a brokerage account from outside (Plaid: type cash, subtype deposit, negative amount)."""
    return (row.type or "") == "cash" and (row.subtype or "") == "deposit" and (row.amount or 0) < 0 and not row.ticker


def deposits(db: Session, scope: Scope, since: Optional[date] = None) -> List[InvestmentTransactionModel]:
    accounts = _investment_accounts(db, scope)
    if not accounts:
        return []
    q = db.query(InvestmentTransactionModel).filter(InvestmentTransactionModel.account_id.in_(list(accounts)))
    if since:
        q = q.filter(InvestmentTransactionModel.date >= since)
    return [r for r in q.order_by(InvestmentTransactionModel.date.asc(), InvestmentTransactionModel.id.asc()).all() if _is_deposit(r)]


# ── suggestions ──────────────────────────────────────────────────────────────

def _to_brokerage(db: Session, scope: Scope, today: date) -> tuple:
    since = today - timedelta(days=_LOOKBACK_DAYS)
    banks = _bank_accounts(db, scope)
    inv_accounts = _investment_accounts(db, scope)
    links = _links(db, scope.ledger_id)
    done_inv = {l.inv_txn_id for l in links if l.inv_txn_id}
    used_out = {l.out_txn_id for l in links if l.status == "confirmed"}
    rejected = {(l.out_txn_id, l.inv_txn_id) for l in links if l.status == "rejected" and l.inv_txn_id}
    cands = []
    if banks:
        cands = db.query(TransactionModel).filter(
            TransactionModel.account_id.in_(list(banks)), TransactionModel.kind.in_(_OUT_KINDS),
            TransactionModel.amount < 0, TransactionModel.date >= since - timedelta(days=_DAYS_BEFORE)).all()
    suggestions, unmatched = [], []
    taken = set()
    for dep in deposits(db, scope, since):
        if dep.id in done_inv:
            continue
        amount = abs(dep.amount)
        best, best_days = None, None
        for t in cands:
            if t.id in used_out or t.id in taken or (t.id, dep.id) in rejected:
                continue
            if abs(abs(t.amount) - amount) > _EPS:
                continue
            gap = (dep.date - t.date).days
            if -_DAYS_AFTER <= gap <= _DAYS_BEFORE and (best is None or abs(gap) < abs(best_days) or (abs(gap) == abs(best_days) and t.id < best.id)):
                best, best_days = t, gap
        dep_view = {"inv_txn_id": dep.id, "date": dep.date.isoformat(), "amount": round(amount, 2), "name": dep.name,
                    "account_id": dep.account_id, "account_name": inv_accounts[dep.account_id].name}
        if best is None:
            unmatched.append(dep_view)
        else:
            taken.add(best.id)
            suggestions.append({"deposit": dep_view, "txn": _txn_dict(best, banks), "days": best_days})
    return suggestions, unmatched


def _between_banks(db: Session, scope: Scope, today: date) -> List[dict]:
    since = today - timedelta(days=_LOOKBACK_DAYS)
    banks = _bank_accounts(db, scope)
    if len(banks) < 2:
        return []
    links = _links(db, scope.ledger_id)
    used = {l.out_txn_id for l in links if l.status == "confirmed"} | {l.in_txn_id for l in links if l.status == "confirmed" and l.in_txn_id}
    rejected = {(l.out_txn_id, l.in_txn_id) for l in links if l.status == "rejected" and l.in_txn_id}
    rows = db.query(TransactionModel).filter(TransactionModel.account_id.in_(list(banks)), TransactionModel.date >= since).all()
    outs = [t for t in rows if t.amount < 0 and t.kind in _OUT_KINDS and t.id not in used]
    ins = [t for t in rows if t.amount > 0 and t.kind in _IN_KINDS and t.id not in used]
    out_pairs, taken_in = [], set()
    for o in sorted(outs, key=lambda t: (t.date, t.id)):
        best = None
        for i in ins:
            if i.id in taken_in or i.account_id == o.account_id or (o.id, i.id) in rejected:
                continue
            if abs(i.amount - abs(o.amount)) > _EPS or abs((i.date - o.date).days) > _BANK_DAYS:
                continue
            text = bool(_TRANSFER_TEXT.search(o.description or "") or _TRANSFER_TEXT.search(i.description or ""))
            hysa = invest_service.is_cash_like_account(banks[o.account_id]) or invest_service.is_cash_like_account(banks[i.account_id])
            if not (text or hysa):
                continue
            gap = abs((i.date - o.date).days)
            if best is None or gap < best[1]:
                best = (i, gap)
        if best:
            taken_in.add(best[0].id)
            out_pairs.append({"out": _txn_dict(o, banks), "in": _txn_dict(best[0], banks), "days": best[1]})
    return out_pairs


def suggestions(db: Session, scope: Scope, today: Optional[date] = None) -> dict:
    today = today or clock.today()
    to_b, unmatched = _to_brokerage(db, scope, today)
    return {"to_brokerage": to_b, "unmatched_deposits": unmatched, "between_banks": _between_banks(db, scope, today)}


# ── confirm / reject / unlink ────────────────────────────────────────────────

def _bank_txn(db: Session, scope: Scope, txn_id: int) -> TransactionModel:
    banks = _bank_accounts(db, scope)
    t = db.query(TransactionModel).filter(TransactionModel.id == txn_id, TransactionModel.account_id.in_(list(banks) or [-1])).first()
    if t is None:
        raise HTTPException(status_code=404, detail="Transaction not found.")
    return t


def _inv_txn(db: Session, scope: Scope, inv_txn_id: int) -> InvestmentTransactionModel:
    ids = ledger_service.account_ids(db, scope)
    r = db.query(InvestmentTransactionModel).filter(InvestmentTransactionModel.id == inv_txn_id, InvestmentTransactionModel.account_id.in_(ids)).first()
    if r is None:
        raise HTTPException(status_code=404, detail="Deposit not found.")
    return r


def _existing(db: Session, scope: Scope, out_id: int, in_id: Optional[int], inv_id: Optional[int]) -> Optional[TransferLinkModel]:
    q = db.query(TransferLinkModel).filter(TransferLinkModel.ledger_id == scope.ledger_id, TransferLinkModel.out_txn_id == out_id)
    q = q.filter(TransferLinkModel.in_txn_id.is_(None) if in_id is None else TransferLinkModel.in_txn_id == in_id)
    q = q.filter(TransferLinkModel.inv_txn_id.is_(None) if inv_id is None else TransferLinkModel.inv_txn_id == inv_id)
    return q.first()


def _view(db: Session, link: TransferLinkModel) -> dict:
    return {"id": link.id, "status": link.status, "amount": round(link.amount, 2), "date": link.moved_on.isoformat() if link.moved_on else None,
            "out_txn_id": link.out_txn_id, "in_txn_id": link.in_txn_id, "inv_txn_id": link.inv_txn_id}


def confirm_to_brokerage(db: Session, scope: Scope, out_txn_id: int, inv_txn_id: int) -> dict:
    out = _bank_txn(db, scope, out_txn_id)
    dep = _inv_txn(db, scope, inv_txn_id)
    if not _is_deposit(dep):
        raise HTTPException(status_code=400, detail="That is not a cash deposit into a brokerage account.")
    if out.amount >= 0 or abs(abs(out.amount) - abs(dep.amount)) > _EPS:
        raise HTTPException(status_code=400, detail="The two amounts do not match, so they cannot be the same move of money.")
    if db.query(TransferLinkModel).filter(TransferLinkModel.inv_txn_id == dep.id, TransferLinkModel.status == "confirmed").first():
        raise HTTPException(status_code=409, detail="That deposit is already linked.")
    if db.query(TransferLinkModel).filter(TransferLinkModel.out_txn_id == out.id, TransferLinkModel.status == "confirmed").first():
        raise HTTPException(status_code=409, detail="That payment is already linked.")
    row = _existing(db, scope, out.id, None, dep.id)
    if row is None:
        row = TransferLinkModel(ledger_id=scope.ledger_id, out_txn_id=out.id, inv_txn_id=dep.id, amount=round(abs(out.amount), 2))
        db.add(row)
    row.status, row.prev_out_kind, row.moved_on = "confirmed", out.kind, out.date
    out.kind = "hysa_to"  # money set aside: not spending
    db.commit()
    return _view(db, row)


def confirm_between_banks(db: Session, scope: Scope, out_txn_id: int, in_txn_id: int) -> dict:
    out, inn = _bank_txn(db, scope, out_txn_id), _bank_txn(db, scope, in_txn_id)
    if out.account_id == inn.account_id:
        raise HTTPException(status_code=400, detail="A move needs two different accounts.")
    if out.amount >= 0 or inn.amount <= 0 or abs(abs(out.amount) - inn.amount) > _EPS:
        raise HTTPException(status_code=400, detail="One must be money out and the other the same amount in.")
    for t in (out, inn):
        if db.query(TransferLinkModel).filter(TransferLinkModel.status == "confirmed",
                                              (TransferLinkModel.out_txn_id == t.id) | (TransferLinkModel.in_txn_id == t.id)).first():
            raise HTTPException(status_code=409, detail="One of those lines is already linked.")
    banks = _bank_accounts(db, scope)
    to_hysa = invest_service.is_cash_like_account(banks[inn.account_id])
    from_hysa = invest_service.is_cash_like_account(banks[out.account_id])
    row = _existing(db, scope, out.id, inn.id, None)
    if row is None:
        row = TransferLinkModel(ledger_id=scope.ledger_id, out_txn_id=out.id, in_txn_id=inn.id, amount=round(inn.amount, 2))
        db.add(row)
    row.status, row.prev_out_kind, row.prev_in_kind, row.moved_on = "confirmed", out.kind, inn.kind, out.date
    out.kind = "hysa_to" if to_hysa else "billpay"
    inn.kind = "hysa_from" if from_hysa else "billpay"
    db.commit()
    return _view(db, row)


def reject(db: Session, scope: Scope, out_txn_id: int, in_txn_id: Optional[int] = None, inv_txn_id: Optional[int] = None) -> dict:
    """Never propose this pair again."""
    if (in_txn_id is None) == (inv_txn_id is None):
        raise HTTPException(status_code=400, detail="Give either a bank transaction or a deposit to reject.")
    out = _bank_txn(db, scope, out_txn_id)
    if in_txn_id is not None:
        _bank_txn(db, scope, in_txn_id)
    else:
        _inv_txn(db, scope, inv_txn_id)
    row = _existing(db, scope, out.id, in_txn_id, inv_txn_id)
    if row is not None and row.status == "confirmed":
        raise HTTPException(status_code=409, detail="That pair is linked; unlink it first.")
    if row is None:
        db.add(TransferLinkModel(ledger_id=scope.ledger_id, out_txn_id=out.id, in_txn_id=in_txn_id, inv_txn_id=inv_txn_id,
                                 amount=round(abs(out.amount), 2), status="rejected"))
        db.commit()
    return {"rejected": True}


def unlink(db: Session, scope: Scope, link_id: int) -> dict:
    link = db.query(TransferLinkModel).filter(TransferLinkModel.id == link_id, TransferLinkModel.ledger_id == scope.ledger_id).first()
    if link is None:
        raise HTTPException(status_code=404, detail="Link not found.")
    if link.status == "confirmed":
        out = db.query(TransactionModel).filter(TransactionModel.id == link.out_txn_id).first()
        inn = db.query(TransactionModel).filter(TransactionModel.id == link.in_txn_id).first() if link.in_txn_id else None
        if out is not None and link.prev_out_kind and out.kind in ("hysa_to", "billpay"):
            out.kind = link.prev_out_kind
        if inn is not None and link.prev_in_kind and inn.kind in ("hysa_from", "billpay"):
            inn.kind = link.prev_in_kind
    db.delete(link)
    db.commit()
    return {"unlinked": True}


# ── what the Savings tab shows ───────────────────────────────────────────────

def moved_summary(db: Session, scope: Scope, year: int) -> dict:
    rows = [l for l in _links(db, scope.ledger_id) if l.status == "confirmed" and l.inv_txn_id and l.moved_on and l.moved_on.year == year]
    return {"year": year, "amount": round(sum(l.amount for l in rows), 2), "count": len(rows)}


def earned_this_year(db: Session, scope: Scope, account_ids: List[int], year: int) -> float:
    """Dividends and interest paid into these accounts in `year`: an investment account's cash row with that subtype (amount negative), or the
    interest line of a bank-type savings account."""
    ids = sorted(set(account_ids))
    if not ids:
        return 0.0
    total = db.query(func.coalesce(func.sum(-InvestmentTransactionModel.amount), 0.0)).filter(
        InvestmentTransactionModel.account_id.in_(ids), InvestmentTransactionModel.type == "cash",
        InvestmentTransactionModel.subtype.in_(["dividend", "interest", "qualified dividend", "non-qualified dividend"]),
        InvestmentTransactionModel.date >= date(year, 1, 1), InvestmentTransactionModel.date <= date(year, 12, 31)).scalar()
    # interest a bank-type savings account (an HYSA) was paid: Plaid files it as INCOME_INTEREST_EARNED on the bank line
    bank = db.query(func.coalesce(func.sum(TransactionModel.amount), 0.0)).filter(
        TransactionModel.account_id.in_(ids), TransactionModel.amount > 0,
        TransactionModel.plaid_category_detailed == "INCOME_INTEREST_EARNED",
        TransactionModel.date >= date(year, 1, 1), TransactionModel.date <= date(year, 12, 31)).scalar()
    return round(float(total or 0.0) + float(bank or 0.0), 2)


def _is_sweep_or_drip(row: InvestmentTransactionModel, cash_tickers: set, dividend_days: set) -> bool:
    return (row.ticker or "").upper() in cash_tickers or (row.ticker, row.date) in dividend_days


def flow(db: Session, scope: Scope, today: Optional[date] = None) -> dict:
    """Money flow for Savings: each confirmed move from checking to a brokerage, what has been bought with it (oldest cash first) and what is
    still cash, plus the pairs waiting for a yes and deposits that arrived with no matching bank line."""
    today = today or clock.today()
    banks = _bank_accounts(db, scope)
    inv_accounts = _investment_accounts(db, scope)
    links = [l for l in _links(db, scope.ledger_id) if l.status == "confirmed" and l.inv_txn_id]
    lots_by_account: Dict[int, List[dict]] = defaultdict(list)
    for l in sorted(links, key=lambda l: (l.moved_on or date.min, l.id)):
        dep = db.query(InvestmentTransactionModel).filter(InvestmentTransactionModel.id == l.inv_txn_id).first()
        out = db.query(TransactionModel).filter(TransactionModel.id == l.out_txn_id).first()
        if dep is None or out is None:
            continue
        lots_by_account[dep.account_id].append({
            "link_id": l.id, "date": (l.moved_on or dep.date).isoformat(), "arrived": dep.date.isoformat(), "amount": round(l.amount, 2),
            "from_account": banks[out.account_id].name if out.account_id in banks else None,
            "to_account": inv_accounts[dep.account_id].name if dep.account_id in inv_accounts else None,
            "from_description": out.description, "bought": [], "left": round(l.amount, 2), "_since": dep.date})
    for account_id, lots in lots_by_account.items():
        holdings = {h.ticker.upper() for h in db.query(HoldingModel).filter(HoldingModel.account_id == account_id).all()
                    if invest_service.holding_kind_hint(h.ticker, h.name, h.security_type) == "Money market fund"}
        cash_tickers = holdings | invest_service._MONEY_MARKET_TICKERS
        rows = db.query(InvestmentTransactionModel).filter(
            InvestmentTransactionModel.account_id == account_id, InvestmentTransactionModel.date >= min(l["_since"] for l in lots)
        ).order_by(InvestmentTransactionModel.date.asc(), InvestmentTransactionModel.id.asc()).all()
        dividend_days = {(r.ticker, r.date) for r in rows if r.type == "cash" and r.subtype in ("dividend", "qualified dividend", "non-qualified dividend") and r.ticker}
        grouped: Dict[tuple, float] = defaultdict(float)
        for r in rows:
            if r.type == "buy" and r.ticker and (r.amount or 0) > 0 and not _is_sweep_or_drip(r, cash_tickers, dividend_days) and (r.subtype or "") != "contribution":
                grouped[(r.ticker, r.date)] += r.amount
        for (ticker, day), amount in sorted(grouped.items(), key=lambda kv: (kv[0][1], kv[0][0])):
            remaining = amount
            for lot in lots:
                if remaining <= _DOLLAR_PCT * amount or lot["_since"] > day:
                    continue
                take = min(lot["left"], remaining)
                if take <= 0:
                    continue
                lot["bought"].append({"ticker": ticker, "date": day.isoformat(), "amount": round(take, 2)})
                lot["left"] = round(lot["left"] - take, 2)
                remaining -= take
            # a buy larger than all the cash moved in is funded by money that was already there: not part of this flow
    transfers = []
    for lots in lots_by_account.values():
        for lot in lots:
            lot.pop("_since")
            if lot["left"] < _BUY_TOLERANCE:
                lot["left"] = 0.0
            transfers.append(lot)
    transfers.sort(key=lambda t: t["date"], reverse=True)
    s = suggestions(db, scope, today)
    return {
        "year": today.year, "moved": moved_summary(db, scope, today.year), "transfers": transfers,
        "still_cash": round(sum(t["left"] for t in transfers), 2), "invested": round(sum(b["amount"] for t in transfers for b in t["bought"]), 2),
        "suggestions": s["to_brokerage"], "unmatched_deposits": s["unmatched_deposits"], "between_banks": s["between_banks"],
    }
