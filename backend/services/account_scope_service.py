"""Which accounts count toward the Ledger and net worth.

Investment accounts — manual (hand-entered) and synced (Plaid) — always
show TOGETHER as a union, never either/or. This used to be gated by a
household-wide `investment_mode` ("manual" vs "plaid") switch mirroring
expense_mode's — but that meant a hand-tracked account with no Plaid
counterpart (the textbook case: a spouse's 401k the household's brokerage
can't reach) vanished from the Ledger/net worth entirely the moment ANY
other investment was Plaid-synced and the switch flipped to Auto. There's
no real ambiguity to resolve the way expense_mode's switch resolves one for
cash accounts (Plaid vs. hand-entry for the SAME account never coexist for
an expense account by construction — see account_service.create_account);
each investment account already carries its own real distinction via
`plaid_account_id is not None`, so that alone decides read-only-ness
(investment_service.reject_if_plaid_synced), not a global mode. See
decisions.md for the full writeup.

  investment accounts   manual or synced -> always shown (never double-
                                             counted — a manual account and
                                             its own Plaid counterpart are
                                             two distinct account rows)
  the HYSA carved out of a synced brokerage's cash sweep
                        (a cash account fed by an *investments* Item)
                                -> always shown, same reasoning
  cash accounts         manual  -> always shown (a manual balance with no
                                   Plaid counterpart is never hidden)
                        synced checking/savings (an *expenses* Item)
                                -> shown iff expense_mode == "plaid"
                                   (this switch IS a real either/or: an
                                   expense account is created as either
                                   Plaid-synced or hand-entered, never
                                   both — see create_account)
  synced credit cards / loans   -> never (they stay expense-tracking sources
                                   on the Expenses tab; not part of net worth)

`is_plaid_linked` keeps its original meaning — "expense-tracking source" —
so Expenses scoping is untouched; this module only answers the net-worth /
Ledger question.
"""
from typing import Dict, Iterable, List

from sqlalchemy.orm import Session

from core.scope import Scope

from models.account import AccountModel
from models.plaid_item import PlaidItemModel
from services import ledger_service

# Words in an account's type that make it a liability/credit product rather
# than a cash account. Matches how the codebase already recognises cards
# ("credit" in type) plus the loan subtypes Plaid reports.
_LIABILITY_WORDS = ("credit", "loan", "mortgage", "student", "line of credit")
# Plaid's loan subtypes that carry none of those words. A synced account stores its subtype only. Matched whole, so a name that
# merely contains one ("automatic savings") is unaffected.
_LOAN_SUBTYPES = frozenset({"auto", "business", "commercial", "construction", "consumer", "home equity", "overdraft", "other"})


def is_cash_like_type(account_type: str | None) -> bool:
    t = (account_type or "").lower()
    return t not in _LOAN_SUBTYPES and not any(word in t for word in _LIABILITY_WORDS)


def get_expense_mode(db: Session, scope: Scope) -> str:
    from services import plaid_service

    return plaid_service.get_expense_mode(db, scope)


def _item_purposes(db: Session, item_ids: Iterable[int]) -> Dict[int, str]:
    ids = {i for i in item_ids if i is not None}
    if not ids:
        return {}
    return {
        row.id: row.purpose
        for row in db.query(PlaidItemModel.id, PlaidItemModel.purpose).filter(PlaidItemModel.id.in_(ids))
    }


def _item_info(db: Session, item_ids: Iterable[int]) -> dict:
    """item id -> (institution name, when it last synced), for showing each linked account's bank and freshness."""
    ids = {i for i in item_ids if i is not None}
    if not ids:
        return {}
    return {
        row.id: (row.institution_name, row.last_sync_at)
        for row in db.query(PlaidItemModel.id, PlaidItemModel.institution_name, PlaidItemModel.last_sync_at).filter(PlaidItemModel.id.in_(ids))
    }


def is_ledger_visible(account: AccountModel, purposes: Dict[int, str], expense_mode: str | None = None) -> bool:
    """`expense_mode` is accepted and ignored: the global Manual/Auto mode was retired in v0.13.0 (syncing is per account)."""
    if account.is_liability:
        # Manually tracked cards/loans keep their existing behaviour (shown
        # on the Expenses tab, handled by the Ledger's own liability logic).
        return account.plaid_account_id is None

    synced = account.plaid_account_id is not None
    if not synced:
        return True  # manual accounts — cash or investment — always show

    purpose = purposes.get(account.plaid_item_id, "expenses")
    if account.is_investment or purpose == "investments":
        return True  # synced investment accounts (and their cash sweep) always show too — union, not either/or
    if not is_cash_like_type(account.type):
        return False
    return True  # since v0.13.0 a linked cash account always shows, synced or switched to by hand; there is no global mode


def annotate_ledger_visibility(db: Session, scope: Scope, accounts: List[AccountModel]) -> List[AccountModel]:
    """Sets a transient `ledger_visible` attribute on each account (read by
    AccountResponse) — computed once per request, not per account."""
    purposes = _item_purposes(db, (a.plaid_item_id for a in accounts))
    info = _item_info(db, (a.plaid_item_id for a in accounts))
    for a in accounts:
        a.ledger_visible = is_ledger_visible(a, purposes)
        a.institution_name, a.last_synced_at = info.get(a.plaid_item_id, (None, None))
    return accounts


def ledger_visible_account_ids(db: Session, scope: Scope) -> List[int]:
    accessible = ledger_service.account_ids(db, scope)
    accounts = db.query(AccountModel).filter(AccountModel.id.in_(accessible)).all()
    annotate_ledger_visibility(db, scope, accounts)
    return [a.id for a in accounts if a.ledger_visible]
