"""Retirement buckets (v0.13.4): a bucket whose balance is the live total of the accounts linked to it.

A 401k, a Roth IRA and a traditional IRA linked to one bucket make it show all three balances added up, with no deposits routed in and
nothing taken out. Each link counts the account's whole balance unless it names an amount (`counted_amount`), for an account only part of
which is for retirement. The total is never typed in: it is recomputed whenever buckets are read, so it follows every balance update,
import and bank sync without a separate step.
"""
from typing import Dict, List

from sqlalchemy.orm import Session

from models.account import AccountModel
from models.bucket import BucketLinkModel, BucketModel
from services import bucket_history_service


def counted(link: BucketLinkModel, account: AccountModel) -> float:
    whole = account.balance or 0.0
    return round(whole if link.counted_amount is None else min(link.counted_amount, whole), 2)


def total(db: Session, bucket: BucketModel) -> float:
    accounts = _accounts(db, bucket)
    return round(sum(counted(l, accounts[l.account_id]) for l in bucket.links if l.account_id in accounts), 2)


def _accounts(db: Session, bucket: BucketModel) -> Dict[int, AccountModel]:
    ids = {l.account_id for l in bucket.links}
    return {a.id: a for a in db.query(AccountModel).filter(AccountModel.id.in_(ids)).all()} if ids else {}


def link_rows(db: Session, bucket: BucketModel) -> List[dict]:
    accounts = _accounts(db, bucket)
    rows = []
    for l in bucket.links:
        a = accounts.get(l.account_id)
        if a is None:
            continue
        rows.append({"account_name": a.name, "counted_amount": l.counted_amount, "balance": round(a.balance or 0.0, 2), "counted": counted(l, a)})
    return sorted(rows, key=lambda r: r["account_name"].lower())


def sync_all(db: Session) -> None:
    """Bring every retirement bucket's stored balance in line with its accounts, and commit if any moved (so the dashboard, home and
    goal totals that read `balance` directly agree with the bucket). Cheap when there are none: one query."""
    changed = False
    for b in db.query(BucketModel).filter(BucketModel.kind == "retirement").all():
        want = total(db, b)
        old = b.balance or 0.0
        if abs(old - want) > 0.004:
            b.balance = want
            bucket_history_service.log_change(db, b, round(want - old, 2), "accounts", "Account balances changed")
            changed = True
    if changed:
        db.commit()
