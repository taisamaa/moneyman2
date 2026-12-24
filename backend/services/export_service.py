"""Export the user's own transactions as CSV — self-hosted, so "it's your
data" includes being able to get it back out, not just view it in the app.

Mirrors expense_service.list_transactions' filters exactly (account/category/
kind/date/search), but with no limit — an export is meant to be complete for
whatever range was asked for, not paginated. Kept as its own module rather
than widening list_transactions, since "give me everything matching" and
"give me a page for the UI" are different enough call shapes to keep apart.
"""
import csv
import io
from datetime import date as date_type
from typing import List, Optional

from sqlalchemy.orm import Session, selectinload

from core.scope import Scope

from models.category import CategoryModel
from models.transaction import TransactionModel
from services import ledger_service

_COLUMNS = ["Date", "Description", "Amount", "Kind", "Category", "Account", "Source", "Trip"]

# Excel/Sheets treats a cell starting with one of these as a formula, not
# text — a description, category, account, or trip name is free text a user
# (or a synced Plaid merchant name) could set to anything, so a value like
# `=cmd|'/c calc'!A0` would execute when the exported file is later opened
# in a spreadsheet ("CSV injection", OWASP-documented). Prefixing with a
# single quote forces spreadsheet apps to treat it as literal text; the
# quote is invisible in the cell once opened. Amount/Date/Kind are never
# free text (numeric/ISO-date/fixed-enum), so they're left alone.
_FORMULA_PREFIXES = ("=", "+", "-", "@", "\t", "\r")


def _csv_safe(value: str) -> str:
    if value and value[0] in _FORMULA_PREFIXES:
        return "'" + value
    return value


def _rows(
    db: Session,
    scope: Scope,
    account_ids: Optional[List[int]] = None,
    category_ids: Optional[List[int]] = None,
    kind: Optional[str] = None,
    start: Optional[date_type] = None,
    end: Optional[date_type] = None,
    search: Optional[str] = None,
) -> List[TransactionModel]:
    accessible_ids = ledger_service.account_ids(db, scope)
    q = db.query(TransactionModel).filter(TransactionModel.account_id.in_(accessible_ids))
    if account_ids:
        q = q.filter(TransactionModel.account_id.in_(account_ids))
    if category_ids:
        q = q.filter(TransactionModel.category_id.in_(category_ids))
    if kind:
        q = q.filter(TransactionModel.kind == kind)
    if start:
        q = q.filter(TransactionModel.date >= start)
    if end:
        q = q.filter(TransactionModel.date <= end)
    if search:
        escaped = search.replace("\\", "\\\\").replace("%", "\\%").replace("_", "\\_")
        like = f"%{escaped}%"
        from sqlalchemy import or_
        q = q.outerjoin(CategoryModel, TransactionModel.category_id == CategoryModel.id).filter(
            or_(
                TransactionModel.description.ilike(like, escape="\\"),
                CategoryModel.name.ilike(like, escape="\\"),
            )
        )
    return (
        q.options(
            selectinload(TransactionModel.account),
            selectinload(TransactionModel.category),
            selectinload(TransactionModel.trip),
        )
        .order_by(TransactionModel.date.asc(), TransactionModel.id.asc())
        .all()
    )


def count_export(db: Session, scope: Scope, **filters) -> int:
    """Preview count before actually generating the file (the Export
    screen's "N transactions" line)."""
    return len(_rows(db, scope, **filters))


def export_transactions_csv(db: Session, scope: Scope, **filters) -> str:
    rows = _rows(db, scope, **filters)
    buf = io.StringIO()
    writer = csv.writer(buf)
    writer.writerow(_COLUMNS)
    for t in rows:
        writer.writerow([
            t.date.isoformat() if t.date else "",
            _csv_safe(t.description) if t.description else t.description,
            f"{t.amount:.2f}",
            t.kind,
            _csv_safe(t.category.name) if t.category else "",
            _csv_safe(t.account.name) if t.account else "",
            t.source,
            _csv_safe(t.trip.name) if t.trip else "",
        ])
    return buf.getvalue()
