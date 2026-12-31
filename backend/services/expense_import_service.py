"""Import expense/income transactions from a bank or credit-card statement.

Design goals (kept deliberately modular so any one piece can be swapped
without touching the others):

  * **Format parsing** lives in ``services.statement_parsers`` — one module
    per bank (chase.py, capital_one.py, ...) plus a generic fallback for any
    issuer without its own module — and turns a file into a flat list of
    ``{date, amount, description}`` rows, in the app's own sign convention
    (negative = money out, positive = money in) — independent of what the
    source file's own sign convention happens to be. See that package's
    docstring for how a bank parser is added.
  * **Kind inference** (``_infer_kind``, this file) turns a signed amount +
    description into ``expense`` / ``income`` / ``credit`` / ``billpay``.
    This is the one place that knows about self-payment patterns (e.g.
    paying a credit card from checking) — see ``BILLPAY_PATTERNS`` below,
    kept as its own short list so it's fast to extend as new statement
    wording shows up.
  * **Categorization** (``core.categorize``) is unrelated to parsing entirely
    and is applied after both of the above, per row.

CSV/OFX reuse the *existing*, already-tolerant ``_parse_csv``/``_parse_ofx``
in ``import_service.py`` verbatim — this is what makes "most major banks"
true on day one, since nearly every bank exports one of those two formats
regardless of issuer. Only the PDF path needs per-bank parsing.

Statement periods are intentionally NOT tracked. A calendar month's spend is
just "every transaction whose own `date` falls in that month" — regardless
of which statement file it was extracted from. `month_start`/`month_end` on
`import_expenses` are a separate, explicit user choice (needed because a
billing cycle rarely lines up with the calendar) — they scope which rows
from THIS file get imported, not how spend is aggregated elsewhere. Either
way, a bank that cuts statements on an odd cycle is handled by uploading two
consecutive statements; whichever rows overlap between them are simply
deduplicated by `external_id`, never double-counted.
"""

import hashlib
import re
from collections import Counter
from datetime import date
from typing import Optional

from fastapi import HTTPException
from sqlalchemy.orm import Session

from core.scope import Scope

from core.categorize import categorize, normalize_merchant
from core import ignore_rules
from models.category import CategoryModel
from models.transaction import TransactionModel
from services import description_rule_service, statement_parsers, ledger_service
from services.account_service import recompute_liability_balance
from services.import_service import _parse_csv as _generic_parse_csv
from services.import_service import _parse_ofx as _generic_parse_ofx
from services.statement_parsers import ParsedExpenseStatement, ParsedExpenseTxn
from services.trip_service import find_active_trip_for

_MAX_TRANSACTIONS = 500

# A payment from a bank account to a credit card: hidden, because the purchases it pays for are already counted on the
# card. Checked *before* sign-based kind inference. These name a card outright, so they are safe on any account.
BILLPAY_PATTERNS = [
    r"crcardpmt",
    r"card\s*(payment|pymt)",
    r"credit\s*card\s*pmt",
    r"credit\s*crd",
    r"payment\s+to\s+.*\bcard\b",
]
_BILLPAY_RE = re.compile("|".join(BILLPAY_PATTERNS), re.IGNORECASE)

# "Autopay" and ACH "DES:PAYMENT" wording is used by utilities, mortgages and phone companies as much as by card
# issuers. On a bank account it only means a card payment when a card issuer is named too; on a card's own statement
# it always does.
_AUTOMATIC_PAYMENT_RE = re.compile(r"auto\s*pay|des:\s*(payment|epay|pymt)", re.IGNORECASE)
_CARD_ISSUER_RE = re.compile(
    r"capital\s*one|chase\s*(card|credit)|amex|american\s*express|discover|citi\s*card|apple\s*card|applecard|barclay|synchrony",
    re.IGNORECASE,
)


def is_card_payment(description: str, is_credit_card: bool) -> bool:
    if _BILLPAY_RE.search(description):
        return True
    if not _AUTOMATIC_PAYMENT_RE.search(description):
        return False
    return is_credit_card or bool(_CARD_ISSUER_RE.search(description))


# On a credit card's OWN statement specifically (not checking), a line whose
# description literally says "payment"/"pymt" is *always* about paying the
# bill down — a card statement never uses that wording for an ordinary
# purchase. Confirmed against two real issuers: Chase's "Payment Thank
# You-Mobile" and Capital One's "CAPITAL ONE MOBILE PYMT" both match this
# without needing to be listed by name. Deliberately singular ("pymt", not
# "pymts") so it does NOT match "AMAZON MKTPLACE PMTS ..." (a real
# marketplace credit, not a self-payment) — see _infer_kind for why that
# distinction matters: an earlier version defaulted ANY unmatched
# credit-card credit to "transfer", which silently hid real credits/refunds
# the user never asked to have excluded. Never applied to checking, where a
# "payment" line is very likely a real outgoing bill (e.g. "COMCAST ONLINE
# PAYMENT") that must stay a normal expense.
_CREDIT_CARD_PAYMENT_RE = re.compile(r"\bpayment\b|\bpymt\b|\bpmt\b", re.IGNORECASE)


# ---------------------------------------------------------------------------
# Kind inference (expense / income / credit / billpay)
# ---------------------------------------------------------------------------
#
# "income" means real earnings (paycheck, side income, interest) — a
# checking-account deposit, or something entered manually as income. A
# positive line on a credit card's OWN statement that isn't a self-payment
# (autopay, "CAPITAL ONE MOBILE PYMT", ...) is never that — it's a
# marketplace credit, refund, or adjustment, which is real money but not
# "your income" in the personal-finance sense, so it gets its own kind
# ("credit") rather than being folded into the Income view/totals.
#
# "billpay" (was "transfer") is the OPPOSITE of a no-op: it's a real dollar
# movement that still has to be recorded — an outgoing card payment reduces
# what's owed on the card just as much as a purchase increases it, so it's
# still saved and still counted in the liability balance recompute. What it
# does NOT do is show up anywhere in the app (no spend, no income, not in
# the visible transaction list/preview) — see import_expenses() below for
# where "saved but invisible" is implemented.

# Money moving between checking and the user's high-yield savings (a Fidelity SPAXX position, which lives in the
# Invest tab). Fidelity's descriptor on the BANK side is "FID BKG SVC LLC ...". These lines are neither spend nor income:
# inbound = "From HYSA" (kind hysa_from), outbound = "To HYSA" (kind hysa_to). They feed the month's carry-over, not
# Net saved. One list so more wording is a one-line change.
HYSA_PATTERNS = [
    r"fid\s*bkg\s*svc",
]
_HYSA_RE = re.compile("|".join(HYSA_PATTERNS), re.IGNORECASE)

# Peer-to-peer money coming IN (family paying back a phone plan, dinner...). Real money, but not earnings: kind
# "credit", which offsets spend in Net saved without being income. Outbound Zelle/Venmo stays a normal expense.
P2P_CREDIT_PATTERNS = [
    r"zelle",
    r"venmo",
]
_P2P_CREDIT_RE = re.compile("|".join(P2P_CREDIT_PATTERNS), re.IGNORECASE)


# Cash coming out of an ATM isn't obviously spending (it may just be cash on hand), so it is not guessed at: it lands in the
# Uncategorized tab (kind "uncategorized") and the user decides. ("ATM CASH DEPOSIT" is money in and stays income.)
ATM_WITHDRAWAL_PATTERNS = [
    r"\batm\s*(debit|withdrawal|withdraw|w/d|cash\s*withdrawal)",
]
_ATM_WITHDRAWAL_RE = re.compile("|".join(ATM_WITHDRAWAL_PATTERNS), re.IGNORECASE)


def is_p2p(description: str) -> bool:
    """Zelle / Venmo wording (either direction)."""
    return bool(_P2P_CREDIT_RE.search(description or ""))


def _infer_kind(description: str, amount: float, is_credit_card: bool = False) -> str:
    if not is_credit_card:
        # Bank accounts only: these descriptors on a card statement mean something else.
        if _HYSA_RE.search(description):
            return "hysa_from" if amount > 0 else "hysa_to"
        if amount > 0 and _P2P_CREDIT_RE.search(description):
            return "credit"
        if amount < 0 and _ATM_WITHDRAWAL_RE.search(description):
            return "uncategorized"
    if is_card_payment(description, is_credit_card):
        return "billpay"
    if is_credit_card and amount > 0:
        if _CREDIT_CARD_PAYMENT_RE.search(description):
            return "billpay"
        return "credit"
    return "expense" if amount < 0 else "income"


# ---------------------------------------------------------------------------
# Orchestration
# ---------------------------------------------------------------------------

def is_duplicate_external_id(db: Session, account_id: int, external_id: str, staged_ext_ids: set) -> bool:
    """True if this (account_id, external_id) already exists in the DB, or
    was already staged earlier in the same batch (staged_ext_ids — needed
    because the session's autoflush=False means a sibling db.add()'d row
    from earlier in this same loop isn't visible to a query yet). Records
    the id into staged_ext_ids as a side effect when it's NOT a duplicate,
    so callers can just check-and-go. Shared by the statement-import path
    below and services.plaid_sync_service, which both need the exact same
    dedup semantics against the same (account_id, external_id) unique
    constraint on TransactionModel.
    """
    if external_id in staged_ext_ids:
        return True
    existing = db.query(TransactionModel.id).filter(
        TransactionModel.account_id == account_id,
        TransactionModel.external_id == external_id,
    ).first()
    if existing:
        return True
    staged_ext_ids.add(external_id)
    return False


def _external_id(account_id: int, txn: ParsedExpenseTxn, occurrence: int = 1) -> str:
    """`occurrence` disambiguates two genuinely separate transactions that
    happen to share the same account+date+amount+description (confirmed
    real case: two identical "AMAZON MKTPLACE PMTS ..." $28.48 credits on
    the same day) — without it they'd hash to the same external_id and
    collide on the (account_id, external_id) unique constraint at insert
    time. The first occurrence's hash is deliberately UNCHANGED from the
    original (no suffix) so every already-imported transaction (the
    overwhelming majority — same-key duplicates within one statement are
    rare) keeps matching for dedup on re-import; only the 2nd+ occurrence,
    which could never have been successfully inserted before this fix
    existed (the whole batch previously failed), gets a distinguishing
    suffix."""
    key = f"{account_id}|{txn.date}|{txn.amount}|{normalize_merchant(txn.description)}"
    if occurrence > 1:
        key += f"|{occurrence}"
    return hashlib.sha256(key.encode()).hexdigest()[:32]


def import_expenses(
    db: Session,
    account_id: int,
    filename: Optional[str],
    content_bytes: bytes,
    scope: Scope,
    apply: bool = True,
    month_start: Optional[date] = None,
    month_end: Optional[date] = None,
    accept_unverified: bool = False,
    section: Optional[int] = None,
):
    """`month_start`/`month_end` (inclusive) scope the import to one calendar
    month — needed because a statement's billing cycle rarely lines up with
    the calendar (e.g. a 16th-to-15th cycle spans two months), so the user
    picks which month they're filing this particular import under and
    anything outside that range is left out, not silently imported anyway.

    `accept_unverified`: a PDF whose rows do not add up to the statement's own opening and closing balance is previewed
    with a warning, but only written when the caller says so explicitly."""
    account = ledger_service.require_account(db, account_id, scope)
    if account.is_actively_synced:
        raise HTTPException(
            status_code=400,
            detail="This account syncs automatically from your bank. Switch it to By hand in Settings → Accounts & syncing to import a statement.",
        )
    if not content_bytes:
        raise HTTPException(status_code=400, detail="Uploaded file is empty.")

    name = (filename or "").lower()
    is_pdf = content_bytes[:5] == b"%PDF-" or name.endswith(".pdf")

    if is_pdf:
        parsed, is_credit_card = statement_parsers.parse_pdf(content_bytes, account, section=section)
    else:
        is_credit_card = statement_parsers.detect_is_credit_card(account, "")
        raw = content_bytes.decode("utf-8", errors="replace")
        if name.endswith((".ofx", ".qfx")) or "<ofx>" in raw[:2000].lower():
            generic = _generic_parse_ofx(raw)
        else:
            generic = _generic_parse_csv(raw)
        parsed = ParsedExpenseStatement(
            source_format=generic.source_format,
            transactions=[
                ParsedExpenseTxn(date=t["date"], amount=t["amount"], description=t["description"])
                for t in generic.transactions
            ],
            warnings=list(generic.warnings),
        )

    rows = [t for t in parsed.transactions if t.date is not None]

    ignore_patterns = ignore_rules.get_patterns(db, scope)
    ignored_count = 0
    not_ignored = []
    for t in rows:
        if ignore_rules.matches_any(t.description, ignore_patterns):
            ignored_count += 1
        else:
            not_ignored.append(t)
    rows = not_ignored
    if ignored_count:
        parsed.warnings.append(
            f"{ignored_count} line{'s' if ignored_count != 1 else ''} matched a "
            "\"not a transaction\" rule you've set and were left out."
        )

    out_of_range = 0
    if month_start is not None or month_end is not None:
        in_range = []
        for t in rows:
            if month_start is not None and t.date < month_start:
                out_of_range += 1
                continue
            if month_end is not None and t.date > month_end:
                out_of_range += 1
                continue
            in_range.append(t)
        rows = in_range
        if out_of_range:
            parsed.warnings.append(
                f"{out_of_range} transaction{'s' if out_of_range != 1 else ''} outside the "
                "selected month were left out of this import."
            )

    truncated = len(rows) > _MAX_TRANSACTIONS
    if truncated:
        rows = rows[:_MAX_TRANSACTIONS]
        parsed.warnings.append(
            f"Statement had {len(rows) + out_of_range} transactions; showing the first {_MAX_TRANSACTIONS}."
        )

    preview_rows = []
    to_insert = []
    skipped_duplicates = 0
    billpay_count = 0
    # Two genuinely separate transactions can share the same date+amount+
    # description (confirmed real case: two identical $28.48 "AMAZON
    # MKTPLACE PMTS..." credits same day) — track how many times each key
    # has been seen in THIS batch so _external_id can disambiguate them, and
    # track ext_ids staged for insert here too, since the session's
    # autoflush=False means the DB dedup query below won't see a sibling
    # row from earlier in this same loop that's only been db.add()'d, not
    # yet flushed.
    occurrence_counts: Counter = Counter()
    staged_ext_ids: set[str] = set()
    for txn in rows:
        kind = _infer_kind(txn.description, txn.amount, is_credit_card=is_credit_card)
        key = (txn.date, txn.amount, normalize_merchant(txn.description))
        occurrence_counts[key] += 1
        ext_id = _external_id(account_id, txn, occurrence_counts[key])

        if is_duplicate_external_id(db, account_id, ext_id, staged_ext_ids):
            skipped_duplicates += 1
            continue

        category_id = None
        if kind in ("expense", "income"):
            category_id = categorize(db, txn.description, kind=kind, scope=scope, mcc=txn.raw_mcc)

        # billpay is still saved (a card payment must still reduce what's
        # owed via recompute_liability_balance below) but never shown — no
        # preview row, doesn't count toward transaction_count.
        to_insert.append((txn, kind, ext_id, category_id))
        if kind == "billpay":
            billpay_count += 1
            continue

        preview_rows.append({
            "date": txn.date.isoformat(),
            "amount": txn.amount,
            # The preview shows the name that will be saved (a rename rule's, else the tidied wording).
            "description": description_rule_service.name_for_new(db, scope, txn.description, kind).shown,
            "kind": kind,
            "category_id": category_id,
        })

    if billpay_count:
        parsed.warnings.append(
            f"{billpay_count} bill payment{'s' if billpay_count != 1 else ''} "
            f"{'were' if billpay_count != 1 else 'was'} recorded (reducing the balance owed) "
            "but not shown as transactions."
        )

    recon = getattr(parsed, "reconciliation", None)
    needs_review = bool(recon and recon.get("status") == "mismatch")
    if apply and needs_review and not accept_unverified:
        raise HTTPException(
            status_code=409,
            detail=(recon.get("note") or "These transactions do not add up to the statement's balances.")
            + " Nothing was imported. Check the rows against your statement, then confirm to import anyway.",
        )

    sections = [
        {
            "index": p.section_index,
            "label": p.account_label,
            "transaction_count": len(p.transactions),
            "balance_check": (p.reconciliation or {}).get("status"),
        }
        for p in (getattr(parsed, "sections", None) or [])
    ]
    needs_section = bool(sections) and section is None
    if apply and needs_section:
        raise HTTPException(
            status_code=409,
            detail="This PDF holds several accounts. Choose which one to import, then try again.",
        )

    applied = False
    if apply:
        for txn, kind, ext_id, category_id in to_insert:
            naming = description_rule_service.name_for_new(db, scope, txn.description, kind)
            db.add(TransactionModel(
                user_id=scope.user_id,
                account_id=account_id,
                date=txn.date,
                posted_date=getattr(txn, "posted_date", None),
                description=naming.shown,
                original_description=naming.original,
                amount=txn.amount,
                kind=kind,
                category_id=naming.category_id or category_id,
                merchant_normalized=normalize_merchant(naming.key),
                source=parsed.source_format,
                external_id=ext_id,
                raw_mcc=txn.raw_mcc,
                trip_id=find_active_trip_for(
                    db, scope, account_id, txn.date, description=txn.description
                ),
            ))
        db.commit()
        recompute_liability_balance(db, account_id, scope)
        applied = True

    category_names = {}
    if preview_rows:
        cat_ids = {r["category_id"] for r in preview_rows if r["category_id"]}
        if cat_ids:
            for c in db.query(CategoryModel).filter(
                CategoryModel.id.in_(cat_ids), CategoryModel.ledger_id == scope.ledger_id
            ).all():
                category_names[c.id] = c.name
    for r in preview_rows:
        r["category_name"] = category_names.get(r["category_id"])

    return {
        "account_id": account.id,
        "account_name": account.name,
        "source_format": parsed.source_format,
        "detected_bank": parsed.detected_bank,
        "applied": applied,
        "transaction_count": len(preview_rows),
        "skipped_duplicates": skipped_duplicates,
        "out_of_range": out_of_range,
        "ignored_count": ignored_count,
        "billpay_count": billpay_count,
        "uncategorized_count": sum(
            1 for r in preview_rows if r["kind"] in ("expense", "income") and r["category_id"] is None
        ),
        "transactions": preview_rows,
        "truncated": truncated,
        "warnings": parsed.warnings,
        # how far this read can be trusted: "high" when the rows add up to the statement's own balances
        "confidence": getattr(parsed, "confidence", "unknown"),
        "reconciliation": recon,
        "needs_review": needs_review,
        "sections": sections,
        "needs_section": needs_section,
        "section": section,
        "skipped_lines": list(getattr(parsed, "skipped_lines", []) or []),
        "period_start": parsed.period_start.isoformat() if getattr(parsed, "period_start", None) else None,
        "period_end": parsed.period_end.isoformat() if getattr(parsed, "period_end", None) else None,
    }
