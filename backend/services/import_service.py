"""Statement import: parse OFX/QFX and CSV files and update account balances.

The parsers here are intentionally dependency-free and *tolerant*. Real-world
bank exports are frequently malformed (unclosed SGML aggregates, odd headers,
inconsistent CSV columns), and strict libraries tend to choke on them. We
extract the handful of fields we actually need with forgiving heuristics and
surface anything questionable as a warning rather than failing the whole import.
"""

import csv
import io
import re
from dataclasses import dataclass, field
from datetime import datetime, date
from typing import List, Optional

from fastapi import HTTPException
from sqlalchemy.orm import Session

from core.scope import Scope

from models.balance_history import BalanceHistoryModel
from services import ledger_service

# Cap returned transactions so a multi-year export can't produce a huge payload.
_MAX_TRANSACTIONS = 500


@dataclass
class ParsedStatement:
    source_format: str = ""
    account_id: Optional[str] = None       # ACCTID from the file
    account_type: Optional[str] = None
    balance: Optional[float] = None         # statement ledger balance
    balance_date: Optional[date] = None
    transactions: List[dict] = field(default_factory=list)
    warnings: List[str] = field(default_factory=list)


# ---------------------------------------------------------------------------
# Low-level helpers
# ---------------------------------------------------------------------------

def _to_float(s: Optional[str]) -> Optional[float]:
    """Parse a money string, tolerating $, commas, and the several ways
    statements mark a negative: leading -, (parentheses), a trailing minus
    (accounting style, "150.00-"), or a trailing CR/DR suffix (credit-card
    statements commonly mark payments/credits this way instead of a sign)."""
    if not s:
        return None
    s = s.strip()
    negative = s.startswith("(") and s.endswith(")")
    if re.search(r"-\s*$", s) or re.search(r"CR\s*$", s, re.IGNORECASE):
        negative = True
    cleaned = re.sub(r"[^\d.\-]", "", s)
    cleaned = cleaned.rstrip("-")  # trailing minus already captured above; strip so float() parses
    if cleaned in ("", "-", ".", "-.", "--"):
        return None
    try:
        value = float(cleaned)
    except ValueError:
        return None
    return -abs(value) if negative else value


def _parse_ofx_date(val: Optional[str]) -> Optional[date]:
    """OFX dates look like 20240131 or 20240131120000.000[-5:EST]."""
    if not val:
        return None
    m = re.match(r"\s*(\d{8})", val)
    if not m:
        return None
    try:
        return datetime.strptime(m.group(1), "%Y%m%d").date()
    except ValueError:
        return None


def _parse_loose_date(s: Optional[str]) -> Optional[date]:
    if not s:
        return None
    s = s.strip()
    for fmt in (
        "%Y-%m-%d", "%m/%d/%Y", "%m/%d/%y", "%d/%m/%Y",
        "%Y/%m/%d", "%m-%d-%Y", "%d-%b-%Y", "%b %d, %Y",
        "%B %d, %Y", "%B %d %Y",  # full month name (e.g. NetBenefits "June 30, 2026")
    ):
        try:
            return datetime.strptime(s, fmt).date()
        except ValueError:
            continue
    return _parse_ofx_date(s)


# ---------------------------------------------------------------------------
# OFX / QFX
# ---------------------------------------------------------------------------

def _parse_ofx(raw: str) -> ParsedStatement:
    stmt = ParsedStatement(source_format="ofx")

    # Drop the header (everything before <OFX>). Handles both OFX 1.x SGML
    # headers and OFX 2.x XML declarations.
    idx = raw.upper().find("<OFX>")
    body = raw[idx:] if idx != -1 else raw

    def first(tag: str, scope: str = body) -> Optional[str]:
        # A value tag is `<TAG>value` (SGML, unclosed) or `<TAG>value</TAG>`
        # (XML). `[^<\r\n]+` captures the value in both cases.
        m = re.search(rf"<{tag}>\s*([^<\r\n]+)", scope, re.IGNORECASE)
        return m.group(1).strip() if m else None

    stmt.account_id = first("ACCTID")
    stmt.account_type = first("ACCTTYPE")

    # Ledger balance — constrain to the LEDGERBAL block so we don't grab the
    # available balance (AVAILBAL) by mistake.
    led = re.search(r"<LEDGERBAL>(.*?)</LEDGERBAL>", body, re.IGNORECASE | re.DOTALL)
    bal_scope = led.group(1) if led else body
    bal = first("BALAMT", bal_scope)
    if bal is not None:
        stmt.balance = _to_float(bal)
        if stmt.balance is None:
            stmt.warnings.append(f"Could not parse balance amount: {bal!r}")
    stmt.balance_date = _parse_ofx_date(first("DTASOF", bal_scope))

    # Investment-statement fallback: there's no LEDGERBAL, but there may be a
    # cash balance. Flag it because it usually isn't the full account value.
    if stmt.balance is None:
        cash = first("AVAILCASH")
        if cash is not None:
            stmt.balance = _to_float(cash)
            if stmt.balance is not None:
                stmt.warnings.append(
                    "This looks like an investment statement; used the cash balance. "
                    "It likely excludes holdings — verify against your statement."
                )

    # Transactions. Split tolerantly so files that omit the closing
    # </STMTTRN> aggregate tag still parse.
    blocks = re.split(r"<STMTTRN>", body, flags=re.IGNORECASE)[1:]
    for block in blocks:
        block = re.split(r"</STMTTRN>|</BANKTRANLIST>|<STMTTRN>", block, flags=re.IGNORECASE)[0]

        def f(tag: str) -> Optional[str]:
            m = re.search(rf"<{tag}>\s*([^<\r\n]+)", block, re.IGNORECASE)
            return m.group(1).strip() if m else None

        amount = _to_float(f("TRNAMT"))
        if amount is None:
            continue
        name = f("NAME") or ""
        memo = f("MEMO") or ""
        if memo and memo != name:
            desc = f"{name} - {memo}".strip(" -")
        else:
            desc = name or memo
        stmt.transactions.append({
            "date": _parse_ofx_date(f("DTPOSTED")),
            "amount": amount,
            "description": desc or "(no description)",
            "type": f("TRNTYPE"),
            "fitid": f("FITID"),
        })

    return stmt


# ---------------------------------------------------------------------------
# CSV
# ---------------------------------------------------------------------------

def _find_col(header: List[str], *candidates: str) -> Optional[int]:
    for i, h in enumerate(header):
        for c in candidates:
            if c in h:
                return i
    return None


def _parse_csv(raw: str) -> ParsedStatement:
    stmt = ParsedStatement(source_format="csv")

    sample = raw[:4096]
    try:
        dialect = csv.Sniffer().sniff(sample, delimiters=",;\t|")
    except csv.Error:
        dialect = csv.excel
    rows = [r for r in csv.reader(io.StringIO(raw), dialect) if any(c.strip() for c in r)]
    if not rows:
        stmt.warnings.append("CSV had no data rows.")
        return stmt

    header = [c.strip().lower() for c in rows[0]]
    date_i = _find_col(header, "date", "posted")
    amount_i = _find_col(header, "amount", "amt")
    debit_i = _find_col(header, "debit", "withdrawal")
    credit_i = _find_col(header, "credit", "deposit")
    desc_i = _find_col(header, "description", "name", "memo", "payee", "details")
    balance_i = _find_col(header, "balance")

    has_header = any(i is not None for i in (date_i, amount_i, balance_i))
    data_rows = rows[1:] if has_header else rows
    if not has_header:
        stmt.warnings.append("No recognizable header row; CSV parsing may be inaccurate.")

    last_balance = None
    for r in data_rows:
        def cell(i: Optional[int]) -> str:
            return r[i].strip() if i is not None and i < len(r) else ""

        amount = None
        if amount_i is not None and cell(amount_i):
            amount = _to_float(cell(amount_i))
        elif debit_i is not None or credit_i is not None:
            debit = _to_float(cell(debit_i)) or 0.0
            credit = _to_float(cell(credit_i)) or 0.0
            amount = credit - debit

        if balance_i is not None and cell(balance_i):
            b = _to_float(cell(balance_i))
            if b is not None:
                last_balance = b

        if amount is None:
            continue
        stmt.transactions.append({
            "date": _parse_loose_date(cell(date_i)),
            "amount": amount,
            "description": cell(desc_i) or "(no description)",
            "type": None,
            "fitid": None,
        })

    if last_balance is not None:
        stmt.balance = last_balance
        if stmt.transactions:
            stmt.balance_date = stmt.transactions[-1]["date"]
    else:
        stmt.warnings.append(
            "No balance column found — account balance left unchanged. "
            "Imported transactions are reported for reference only."
        )

    return stmt


# ---------------------------------------------------------------------------
# Format detection + orchestration
# ---------------------------------------------------------------------------

def _detect_format(filename: Optional[str], raw: str) -> Optional[str]:
    name = (filename or "").lower()
    head = raw[:2000].lstrip().lower()
    if name.endswith((".ofx", ".qfx")) or "<ofx>" in head or "ofxheader" in head:
        return "ofx"
    if name.endswith(".csv"):
        return "csv"
    if "<ofx>" in raw.lower():
        return "ofx"
    first_line = next((ln for ln in raw.splitlines() if ln.strip()), "")
    if "," in first_line or "\t" in first_line or ";" in first_line:
        return "csv"
    return None


def import_statement(
    db: Session,
    account_id: int,
    filename: Optional[str],
    content_bytes: bytes,
    scope: Scope,
    apply: bool = True,
):
    account = ledger_service.require_account(db, account_id, scope)

    if account.is_actively_synced:
        raise HTTPException(
            status_code=400,
            detail="This account syncs automatically from your bank. Switch it to By hand in Settings → Accounts & syncing to import a statement.",
        )
    if not content_bytes:
        raise HTTPException(status_code=400, detail="Uploaded file is empty.")

    raw = content_bytes.decode("utf-8", errors="replace")

    fmt = _detect_format(filename, raw)
    if fmt == "ofx":
        stmt = _parse_ofx(raw)
    elif fmt == "csv":
        stmt = _parse_csv(raw)
    else:
        raise HTTPException(
            status_code=400,
            detail="Unsupported file. Upload an OFX/QFX or CSV statement.",
        )

    previous_balance = account.balance
    new_balance = stmt.balance if stmt.balance is not None else previous_balance
    will_change = stmt.balance is not None and stmt.balance != previous_balance

    applied = False
    balance_updated = False
    if apply:
        if stmt.balance is not None:
            account.balance = stmt.balance
            db.add(BalanceHistoryModel(
                user_id=scope.user_id,
                account_id=account.id,
                balance=stmt.balance,
                source=fmt,
            ))
            balance_updated = will_change
        db.commit()
        db.refresh(account)
        applied = True

    transactions = stmt.transactions
    truncated = len(transactions) > _MAX_TRANSACTIONS
    if truncated:
        transactions = transactions[:_MAX_TRANSACTIONS]
        stmt.warnings.append(
            f"Statement had {len(stmt.transactions)} transactions; showing the first {_MAX_TRANSACTIONS}."
        )

    return {
        "account_id": account.id,
        "account_name": account.name,
        "source_format": stmt.source_format,
        "detected_account_id": stmt.account_id,
        "statement_balance": stmt.balance,
        "statement_date": stmt.balance_date,
        "previous_balance": previous_balance,
        "new_balance": new_balance,
        "balance_updated": balance_updated,
        "applied": applied,
        "transaction_count": len(stmt.transactions),
        "transactions": transactions,
        "truncated": truncated,
        "warnings": stmt.warnings,
    }
