"""v0.10.3: stop hiding real money — reclassify already-synced transfers, Zelle/Venmo and HYSA moves

Before this release a Plaid line labelled TRANSFER_IN was stored as kind `billpay` ("saved but invisible"), so an
inbound ACH (an employer's RSU/ESPP proceeds) or an ATM/cash deposit appeared in no tab and no total. New rules, applied
to rows that already exist (new rows are classified at sync/import time by services.expense_import_service._infer_kind
and services.plaid_sync_service._classify_kind — keep the patterns below in step with those):

  bank accounts only (account type does not contain "credit"), manual rows untouched:
    1. description matches FID BKG SVC  -> hysa_from (amount > 0) / hysa_to (amount < 0)
    2. amount > 0 and Zelle / Venmo     -> credit
    3. Plaid primary TRANSFER_IN, amount > 0, still `billpay` -> income
  Rows that change kind lose their category (credit / hysa_* are never categorized, and a category's kind must match).

Downgrade maps hysa_from / hysa_to back to `billpay` (hidden, as before). It cannot restore which rows used to be
expense/income/billpay, nor re-attach categories.

Revision ID: d6e7f8a9b0c1
Revises: c5d6e7f8a9b0
"""
import re

import sqlalchemy as sa
from alembic import op

revision = "d6e7f8a9b0c1"
down_revision = "c5d6e7f8a9b0"
branch_labels = None
depends_on = None

_HYSA_RE = re.compile(r"fid\s*bkg\s*svc", re.IGNORECASE)
_P2P_RE = re.compile(r"zelle|venmo", re.IGNORECASE)


def upgrade() -> None:
    conn = op.get_bind()
    rows = conn.execute(sa.text(
        "SELECT t.id, t.description, t.amount, t.kind, t.plaid_category_primary "
        "FROM transactions t JOIN accounts a ON a.id = t.account_id "
        "WHERE t.source != 'manual' AND lower(coalesce(a.type, '')) NOT LIKE '%credit%'"
    )).fetchall()
    for txn_id, description, amount, kind, plaid_primary in rows:
        description = description or ""
        new_kind = None
        if _HYSA_RE.search(description):
            new_kind = "hysa_from" if amount > 0 else "hysa_to"
        elif amount > 0 and _P2P_RE.search(description):
            new_kind = "credit"
        elif amount > 0 and plaid_primary == "TRANSFER_IN" and kind == "billpay":
            new_kind = "income"
        if new_kind is None or new_kind == kind:
            continue
        conn.execute(
            sa.text("UPDATE transactions SET kind = :kind, category_id = NULL WHERE id = :id"),
            {"kind": new_kind, "id": txn_id},
        )


def downgrade() -> None:
    op.get_bind().execute(sa.text("UPDATE transactions SET kind = 'billpay' WHERE kind IN ('hysa_from', 'hysa_to')"))
