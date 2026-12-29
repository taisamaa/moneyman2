"""Card payments tallied against the card (#11).

A payment to a credit card is one move seen twice: money leaves a bank account and arrives on the card. Neither side is spending (both are
hidden, `billpay`). This pairs the two sides so the member can see that each payment arrived, and says so when one side is missing.

Nothing is stored or changed here: the pairs are worked out from the transactions each time. A bank line of the same amount that is still
counted as spending is reported, and the member decides (it is re-kinded with the ordinary transaction edit).
"""
from datetime import date, timedelta
from typing import List, Optional

from sqlalchemy.orm import Session

from core import clock
from core.scope import Scope
from models.account import AccountModel
from models.plaid_item import PlaidItemModel
from models.transaction import TransactionModel
from services import ledger_service

_EPS = 0.015
WINDOW_DAYS = 90
_GAP_DAYS = 5     # the two sides may post this far apart
_SETTLE_DAYS = 5  # a side younger than this may simply not have its partner yet


def is_card(account: AccountModel) -> bool:
    return bool(account.is_liability) or (bool(account.is_plaid_linked) and "credit" in (account.type or "").lower())


def _line(t: TransactionModel, accounts: dict) -> dict:
    return {"id": t.id, "date": t.date.isoformat(), "amount": round(abs(t.amount), 2), "description": t.description,
            "account_name": accounts[t.account_id].name}


def _nearest(target: TransactionModel, candidates: list, used: set) -> Optional[TransactionModel]:
    fits = [c for c in candidates if c.id not in used and abs(abs(c.amount) - abs(target.amount)) <= _EPS and abs((c.date - target.date).days) <= _GAP_DAYS]
    return min(fits, key=lambda c: (abs((c.date - target.date).days), c.id), default=None)


def _as_of(db: Session, account: AccountModel) -> Optional[str]:
    """The day the bank last reported this card's balance. None for a card kept by hand: its balance is its own entries."""
    if not account.is_actively_synced or account.plaid_item_id is None:
        return None
    item = db.query(PlaidItemModel).filter(PlaidItemModel.id == account.plaid_item_id).first()
    return item.last_success_at.date().isoformat() if item and item.last_success_at else None


def overview(db: Session, scope: Scope, today: Optional[date] = None) -> dict:
    today = today or clock.today()
    since = today - timedelta(days=WINDOW_DAYS)
    ids = ledger_service.account_ids(db, scope)
    accounts = {a.id: a for a in db.query(AccountModel).filter(AccountModel.id.in_(ids)).all()}
    cards = sorted((a for a in accounts.values() if is_card(a)), key=lambda a: a.name.lower())
    if not cards:
        return {"cards": [], "not_arrived": [], "window_days": WINDOW_DAYS}
    card_ids = {a.id for a in cards}
    bank_ids = [a.id for a in accounts.values() if a.id not in card_ids and not a.is_investment]
    q = db.query(TransactionModel).filter(TransactionModel.date >= since - timedelta(days=_GAP_DAYS))
    received = q.filter(TransactionModel.account_id.in_(list(card_ids)), TransactionModel.kind == "billpay", TransactionModel.amount > 0).all()
    outgoing = q.filter(TransactionModel.account_id.in_(bank_ids), TransactionModel.amount < 0,
                        TransactionModel.kind.in_(["billpay", "expense", "uncategorized"])).all() if bank_ids else []
    hidden = [t for t in outgoing if t.kind == "billpay"]
    counted = [t for t in outgoing if t.kind != "billpay"]

    used: set = set()
    per_card = {a.id: {"paired": [], "unmatched": []} for a in cards}
    for r in sorted(received, key=lambda t: (t.date, t.id)):
        # A hidden bank line is preferred; a line still counted as spending is only paired when there is no hidden one.
        match = _nearest(r, hidden, used) or _nearest(r, counted, used)
        if match:
            used.add(match.id)
        if r.date < since:
            continue
        if match:
            per_card[r.account_id]["paired"].append({"card": _line(r, accounts), "bank": _line(match, accounts),
                                                     "counted_as_spending": match.kind != "billpay"})
        elif r.date <= today - timedelta(days=_SETTLE_DAYS):
            per_card[r.account_id]["unmatched"].append(_line(r, accounts))

    return {
        "cards": [{"account_id": a.id, "name": a.name, "owed": round(a.balance or 0.0, 2), "as_of": _as_of(db, a),
                   "paired": sorted(per_card[a.id]["paired"], key=lambda p: p["card"]["date"], reverse=True),
                   "unmatched": sorted(per_card[a.id]["unmatched"], key=lambda t: t["date"], reverse=True)} for a in cards],
        # Payments that left a bank and have not shown up on any card here.
        "not_arrived": [_line(t, accounts) for t in sorted(hidden, key=lambda t: (t.date, t.id), reverse=True)
                        if t.id not in used and since <= t.date <= today - timedelta(days=_SETTLE_DAYS)],
        "window_days": WINDOW_DAYS,
    }
