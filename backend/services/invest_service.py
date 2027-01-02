"""The Invest tab's Savings view (v0.14.0): everything the member is saving, in two groups.

  - HYSA & cash: an HYSA account, a cash sweep fund like SPAXX, T-bills, CDs, a money market fund.
  - Investments: stocks, ETFs, funds, bonds the member means as investing.

Retirement accounts (401k, IRAs, ...) live in their own tab (services/retirement_growth_service.py), and anything can be hidden.

Which group something belongs to is the member's choice, never a guess hard-coded to one broker: an account or a single position can be
tagged (a position tag beats its account's tag). The carved cash account Plaid sync makes for a brokerage's cash sweep (SPAXX) is tagged
HYSA & cash by default; another person's T-bill fund or CD can go wherever they say. What the app does know it only *suggests*
(a money-market-like holding offers HYSA & cash), and a ledger rule decides whether such a holding is placed by itself or waits to be asked.
The `kind` (Money market fund, HYSA account, T-bills, CDs, Bonds) is a label, not a rule.
"""
import re
from typing import Dict, List, Optional, Tuple

from fastapi import HTTPException
from sqlalchemy.orm import Session

from core import clock
from core.scope import Scope
from models.account import AccountModel
from models.holding import HoldingModel
from models.invest import InvestSettingModel, InvestTagModel
from services import investment_service, ledger_service
from services.plaid_investment_sync_service import is_carved_cash_account

GROUPS = ("cash", "invest", "retirement", "hidden")
RULES = ("ask", "cash")
KINDS = ("Money market fund", "HYSA account", "T-bills", "CDs", "Bonds", "Stocks & funds", "Other")

_RETIREMENT = re.compile(r"\b(ira|roth|401k|401a|403b|457b|pension|tsp|thrift|retirement|keogh|sep|simple|profit sharing)\b")
_CASH_ACCOUNT_TYPES = {"hysa", "savings", "high yield savings", "high-yield savings", "money market", "cd", "cash"}
_MONEY_MARKET_TICKERS = {"SPAXX", "FDRXX", "FZFXX", "FCASH", "CORE", "VMFXX", "SWVXX", "SNVXX", "SPRXX", "FZDXX", "VMMXX"}
_MM_NAME = re.compile(r"money market|cash reserves|settlement fund|government cash|treasury cash|sweep", re.I)
_TBILL_NAME = re.compile(r"t-?bills?|treasury bill|treasury", re.I)
_CD_NAME = re.compile(r"\bcd\b|certificate of deposit", re.I)


def is_retirement_type(type_label: Optional[str]) -> bool:
    return bool(_RETIREMENT.search(re.sub(r"[()]", "", (type_label or "").lower())))


def is_cash_like_account(account: AccountModel) -> bool:
    """A plain bank-style savings account the member added (an HYSA): not an investment account, but part of Savings."""
    return not account.is_investment and not account.is_liability and (account.type or "").strip().lower() in _CASH_ACCOUNT_TYPES


def holding_kind_hint(ticker: Optional[str], name: Optional[str], security_type: Optional[str]) -> Optional[str]:
    """What the app can tell about a holding from Plaid's own fields, or None. A hint for a suggestion, never a decision."""
    t = (ticker or "").upper()
    n = name or ""
    st = (security_type or "").lower()
    if t in _MONEY_MARKET_TICKERS or _MM_NAME.search(n) or st == "cash":
        return "Money market fund"
    if _CD_NAME.search(n):
        return "CDs"
    if _TBILL_NAME.search(n):
        return "T-bills"
    if st in ("fixed income", "bond"):
        return "Bonds"
    return None


def _kind_default(group: str, hint: Optional[str]) -> Optional[str]:
    if hint:
        return hint
    return "Stocks & funds" if group == "invest" else None


# ── tags and rules ───────────────────────────────────────────────────────────

def _account(db: Session, scope: Scope, account_id: int) -> AccountModel:
    a = db.query(AccountModel).filter(AccountModel.id == account_id, AccountModel.id.in_(ledger_service.account_ids(db, scope))).first()
    if a is None:
        raise HTTPException(status_code=404, detail="Account not found.")
    return a


def load_tags(db: Session, ledger_id: int) -> Dict[Tuple[int, Optional[str]], InvestTagModel]:
    return {(t.account_id, t.ticker): t for t in db.query(InvestTagModel).filter(InvestTagModel.ledger_id == ledger_id).all()}


def get_rule(db: Session, ledger_id: int) -> str:
    row = db.query(InvestSettingModel).filter(InvestSettingModel.ledger_id == ledger_id).first()
    return row.new_holdings if row else "ask"


def set_rule(db: Session, scope: Scope, new_holdings: str) -> dict:
    if new_holdings not in RULES:
        raise HTTPException(status_code=400, detail=f"new_holdings must be one of {', '.join(RULES)}.")
    row = db.query(InvestSettingModel).filter(InvestSettingModel.ledger_id == scope.ledger_id).first()
    if row:
        row.new_holdings = new_holdings
    else:
        db.add(InvestSettingModel(ledger_id=scope.ledger_id, new_holdings=new_holdings))
    db.commit()
    return {"new_holdings": new_holdings}


def set_tag(db: Session, scope: Scope, account_id: int, ticker: Optional[str], group: Optional[str], kind: Optional[str] = None) -> dict:
    """Tag an account (`ticker` None) or one position in it. `group` None removes the tag (back to the default)."""
    account = _account(db, scope, account_id)
    ticker = ticker.strip().upper() if ticker and ticker.strip() else None
    if group is not None and group not in GROUPS:
        raise HTTPException(status_code=400, detail=f"group must be one of {', '.join(GROUPS)}.")
    if group == "retirement" and ticker is not None:
        raise HTTPException(status_code=400, detail="Retirement is for a whole account, not one position.")
    if ticker is not None:
        known = db.query(HoldingModel.id).filter(HoldingModel.account_id == account.id, HoldingModel.ticker == ticker).first()
        if known is None:
            raise HTTPException(status_code=404, detail="That position is not in this account.")
    if kind is not None and kind not in KINDS:
        raise HTTPException(status_code=400, detail=f"kind must be one of {', '.join(KINDS)}.")
    q = db.query(InvestTagModel).filter(InvestTagModel.account_id == account.id)
    q = q.filter(InvestTagModel.ticker.is_(None)) if ticker is None else q.filter(InvestTagModel.ticker == ticker)
    row = q.first()
    if group is None:
        if row:
            db.delete(row)
            db.commit()
        return {"account_id": account.id, "ticker": ticker, "group": None, "kind": None}
    if row:
        row.group, row.kind = group, kind
    else:
        db.add(InvestTagModel(ledger_id=scope.ledger_id, account_id=account.id, ticker=ticker, group=group, kind=kind))
    db.commit()
    return {"account_id": account.id, "ticker": ticker, "group": group, "kind": kind}


# ── Which sections exist ─────────────────────────────────────────────────────

def sections(db: Session, scope: Scope) -> dict:
    """Which parts of the Invest tab have something to show, from the ledger's accounts (linked or hand-entered). A hidden account
    still counts for Savings, so it can be shown again from there."""
    tags = load_tags(db, scope.ledger_id)
    savings_present = retirement_present = False
    accounts = db.query(AccountModel).filter(AccountModel.id.in_(ledger_service.account_ids(db, scope))).all()
    tagged = {account_id for account_id, _ in tags}
    for a in accounts:
        if account_group(a, tags) == "retirement":
            retirement_present = retirement_present or a.is_investment
        elif a.is_investment or is_cash_like_account(a) or a.id in tagged:
            savings_present = True
    return {"savings": savings_present, "retirement": retirement_present}


# ── Savings ──────────────────────────────────────────────────────────────────

def _item(key: str, account: AccountModel, ticker: Optional[str], holding_id: Optional[int], name: str, value: float, group: str, kind: Optional[str],
          source: str, suggestion: Optional[dict] = None) -> dict:
    return {"key": key, "account_id": account.id, "account_name": account.name, "ticker": ticker, "holding_id": holding_id, "name": name,
            "value": round(value, 2), "group": group, "kind": kind, "source": source, "suggestion": suggestion}


def account_group(account: AccountModel, tags: dict) -> str:
    """cash | invest | retirement | hidden for a whole account (the default when none of its positions is tagged on its own)."""
    tag = tags.get((account.id, None))
    if tag:
        return tag.group
    if is_retirement_type(account.type) and account.is_investment:
        return "retirement"
    if is_cash_like_account(account) or is_carved_cash_account(account):
        return "cash"
    return "invest"


def retirement_accounts(db: Session, scope: Scope) -> List[AccountModel]:
    tags = load_tags(db, scope.ledger_id)
    return [a for a in investment_service.scoped_investment_accounts(db, scope) if account_group(a, tags) == "retirement"]


def savings(db: Session, scope: Scope) -> dict:
    """Both groups with every item, the total, how many new holdings are waiting for a decision, what moved in from checking this year
    and the dividends and interest earned this year."""
    from services import transfer_service  # local: transfer_service imports this module's helpers

    ledger_id = scope.ledger_id
    tags = load_tags(db, ledger_id)
    rule = get_rule(db, ledger_id)
    account_ids = ledger_service.account_ids(db, scope)
    accounts = db.query(AccountModel).filter(AccountModel.id.in_(account_ids)).order_by(AccountModel.name.asc()).all()
    summaries = {s["id"]: s for s in investment_service.list_investment_accounts(db, scope)}

    items: List[dict] = []
    hidden_items: List[dict] = []
    for a in accounts:
        gate = account_group(a, tags)
        if gate == "retirement":
            continue
        tag = tags.get((a.id, None))
        if a.is_investment:
            s = summaries.get(a.id)
            if s is None:
                continue
            holdings = s["holdings"]
            itemized = bool(holdings) and (bool(a.plaid_account_id) or s["lot_driven"]) and not is_carved_cash_account(a)
            if not itemized:
                default_kind = "Money market fund" if is_carved_cash_account(a) else None
                kind = (tag.kind if tag and tag.kind else None) or _kind_default(gate, default_kind)
                row = _item(f"a:{a.id}", a, None, None, a.name, s["current_value"], gate, kind, "tag" if tag else "default")
                (hidden_items if gate == "hidden" else items).append(row)
                continue
            for h in holdings:
                htag = tags.get((a.id, h["ticker"]))
                hint = holding_kind_hint(h["ticker"], h["name"], _security_type(db, h["id"]))
                suggestion = None
                if htag:
                    group, source, kind = htag.group, "tag", htag.kind or _kind_default(htag.group, hint)
                elif tag:
                    group, source, kind = tag.group, "tag", tag.kind or _kind_default(tag.group, hint)
                elif hint == "Money market fund" and rule == "cash":
                    group, source, kind = "cash", "rule", hint
                else:
                    group, source, kind = "invest", "default", _kind_default("invest", hint)
                    if hint:
                        suggestion = {"group": "cash", "kind": hint, "reason": "This looks like a cash or money market holding."}
                if group == "retirement":
                    continue
                row = _item(f"h:{h['id']}", a, h["ticker"], h["id"], h["name"] or h["ticker"], h["market_value"], group, kind, source, suggestion)
                (hidden_items if group == "hidden" else items).append(row)
        else:
            if not is_cash_like_account(a) and not tag:
                continue  # checking, cards and the like are not savings
            default_kind = ("Money market fund" if is_carved_cash_account(a) else "HYSA account") if gate == "cash" else None
            kind = (tag.kind if tag and tag.kind else None) or default_kind
            row = _item(f"a:{a.id}", a, None, None, a.name, a.balance or 0.0, gate, kind, "tag" if tag else "default")
            (hidden_items if gate == "hidden" else items).append(row)

    def group_block(g: str) -> dict:
        rows = sorted((i for i in items if i["group"] == g), key=lambda i: -i["value"])
        return {"total": round(sum(i["value"] for i in rows), 2), "items": rows}

    cash, invest = group_block("cash"), group_block("invest")
    today = clock.today()
    return {
        "total": round(cash["total"] + invest["total"], 2), "cash": cash, "invest": invest, "hidden_count": len(hidden_items), "hidden": sorted(hidden_items, key=lambda i: i["name"].lower()),
        "to_decide": sum(1 for i in invest["items"] if i["suggestion"]), "rule": rule,
        "moved": transfer_service.moved_summary(db, scope, today.year),
        "earned": {"year": today.year, "amount": transfer_service.earned_this_year(db, scope, [i["account_id"] for i in items], today.year)},
    }


def _security_type(db: Session, holding_id: int) -> Optional[str]:
    row = db.query(HoldingModel.security_type).filter(HoldingModel.id == holding_id).first()
    return row[0] if row else None
