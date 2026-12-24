"""v0.10.3: nothing is hidden any more unless it is a card payment — surface what the old rules buried

Before this release a Plaid line labelled TRANSFER_OUT / LOAN_PAYMENTS on a BANK account was stored as `billpay`
("saved but invisible"), and an "ATM DEBIT" went in as an uncategorized expense. They could never be found, so now:
  - bank accounts only (account type has no "credit"), manual rows untouched, rows the user already categorized untouched:
  - kind `billpay` + Plaid primary TRANSFER_OUT/LOAN_PAYMENTS, whose wording isn't card-payment wording (autopay,
    crcardpmt...) -> `uncategorized` (the Uncategorized tab), or `expense` when it is an outbound Zelle/Venmo
  - an outbound "ATM DEBIT/WITHDRAWAL" currently an uncategorized `expense` -> `uncategorized`
Keep the patterns in step with services.expense_import_service. Downgrade maps `uncategorized` back to `billpay`.

Revision ID: f8a9b0c1d2e3
Revises: e7f8a9b0c1d2
"""
import re

import sqlalchemy as sa
from alembic import op

revision = "f8a9b0c1d2e3"
down_revision = "e7f8a9b0c1d2"
branch_labels = None
depends_on = None

_CARD_PAYMENT_RE = re.compile(
    r"autopay|des:\s*(payment|epay|pymt)|crcardpmt|card\s*(payment|pymt)|credit\s*card\s*pmt", re.IGNORECASE)
_P2P_RE = re.compile(r"zelle|venmo", re.IGNORECASE)
_ATM_RE = re.compile(r"\batm\s*(debit|withdrawal|withdraw|w/d|cash\s*withdrawal)", re.IGNORECASE)


def upgrade() -> None:
    conn = op.get_bind()
    rows = conn.execute(sa.text(
        "SELECT t.id, t.description, t.amount, t.kind, t.category_id, t.plaid_category_primary "
        "FROM transactions t JOIN accounts a ON a.id = t.account_id "
        "WHERE t.source != 'manual' AND lower(coalesce(a.type, '')) NOT LIKE '%credit%'"
    )).fetchall()
    for txn_id, description, amount, kind, category_id, primary in rows:
        description = description or ""
        new_kind = None
        if kind == "billpay" and primary in ("TRANSFER_OUT", "LOAN_PAYMENTS") and not _CARD_PAYMENT_RE.search(description):
            new_kind = "expense" if (amount < 0 and _P2P_RE.search(description)) else "uncategorized"
        elif kind == "expense" and category_id is None and amount < 0 and _ATM_RE.search(description):
            new_kind = "uncategorized"
        if new_kind is not None:
            conn.execute(sa.text("UPDATE transactions SET kind = :k WHERE id = :id"), {"k": new_kind, "id": txn_id})


def downgrade() -> None:
    op.get_bind().execute(sa.text("UPDATE transactions SET kind = 'billpay' WHERE kind = 'uncategorized'"))
