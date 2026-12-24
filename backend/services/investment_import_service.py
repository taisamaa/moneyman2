"""Import investment positions from Fidelity exports.

Two file types are supported, both tolerant of the messy real-world formats:

1. **Fidelity Positions CSV** (brokerage / Roth) — the Positions page → "Full
   View" → Download export. Rich: Symbol, Quantity, Last Price, Current Value,
   Cost Basis, Cost Basis Per Share. Carries no per-lot acquisition dates, so
   seeded lots are dateless (excluded from short/long-term until dated).

2. **Fidelity NetBenefits 401k statement PDF** — the complete account summary.
   Its Holdings section lists each fund's shares, price, and value. No per-lot
   dates either, so the statement date is used as the lot acquisition anchor.

Both paths normalise to ``ParsedPortfolio`` → ``ParsedPosition`` and share the
same seeding + preview logic in ``import_positions``. The PDF text/table
extraction is intentionally thin; the row parsing lives in the pure,
unit-testable ``parse_positions_from_text``.
"""

import csv
import io
import re
from dataclasses import dataclass, field
from datetime import date, datetime
from typing import List, Optional

from fastapi import HTTPException
from sqlalchemy.orm import Session

from core.scope import Scope

from models.balance_history import BalanceHistoryModel
from services import ledger_service
from models.holding import HoldingModel
from models.investment_lot import InvestmentLotModel
from models.security_price import SecurityPriceModel
from services.import_service import _to_float, _parse_loose_date  # reuse tolerant helpers
from core import clock


@dataclass
class ParsedPosition:
    ticker: str
    name: Optional[str] = None
    shares: Optional[float] = None
    cost_basis_per_share: Optional[float] = None
    cost_basis_total: Optional[float] = None
    current_price: Optional[float] = None
    market_value: Optional[float] = None
    acquired_on: Optional[date] = None


@dataclass
class ParsedPortfolio:
    source_format: str = ""
    statement_date: Optional[date] = None
    positions: List[ParsedPosition] = field(default_factory=list)
    warnings: List[str] = field(default_factory=list)


# ---------------------------------------------------------------------------
# Fidelity Positions CSV
# ---------------------------------------------------------------------------

def _find_col(header: List[str], *candidates: str) -> Optional[int]:
    for i, h in enumerate(header):
        for c in candidates:
            if c in h:
                return i
    return None


def parse_fidelity_csv(raw: str) -> ParsedPortfolio:
    out = ParsedPortfolio(source_format="fidelity_csv")
    rows = [r for r in csv.reader(io.StringIO(raw)) if any(c.strip() for c in r)]
    if not rows:
        out.warnings.append("CSV had no data rows.")
        return out

    # Fidelity CSVs carry a preamble and footer disclaimer; locate the real
    # header row: the one mentioning a symbol column and quantity/cost basis.
    header_idx = None
    for i, r in enumerate(rows):
        low = [c.strip().lower() for c in r]
        if _find_col(low, "symbol") is not None and (
            _find_col(low, "quantity") is not None or _find_col(low, "cost basis") is not None
        ):
            header_idx = i
            break
    if header_idx is None:
        out.warnings.append("Could not find a Fidelity positions header row.")
        return out

    header = [c.strip().lower() for c in rows[header_idx]]
    sym_i = _find_col(header, "symbol")
    desc_i = _find_col(header, "description", "name")
    qty_i = _find_col(header, "quantity")
    last_i = _find_col(header, "last price")
    val_i = _find_col(header, "current value")
    cb_i = _find_col(header, "cost basis total", "cost basis")
    cbps_i = _find_col(header, "cost basis per share", "average cost basis")

    def cell(r: List[str], i: Optional[int]) -> str:
        return r[i].strip() if i is not None and i < len(r) else ""

    for r in rows[header_idx + 1:]:
        symbol = cell(r, sym_i)
        if not symbol:
            continue
        # Skip footer/disclaimer and non-position rows (e.g. pending activity,
        # "Account Total"). A real position has a numeric quantity.
        shares = _to_float(cell(r, qty_i))
        low_sym = symbol.lower()
        if shares is None or any(
            k in low_sym for k in ("total", "pending", "disclaim", "date downloaded")
        ):
            continue
        cbps = _to_float(cell(r, cbps_i))
        cb_total = _to_float(cell(r, cb_i))
        if cbps is None and cb_total is not None and shares:
            cbps = cb_total / shares
        out.positions.append(
            ParsedPosition(
                ticker=symbol.upper(),
                name=cell(r, desc_i) or None,
                shares=shares,
                cost_basis_per_share=cbps,
                cost_basis_total=cb_total,
                current_price=_to_float(cell(r, last_i)),
                market_value=_to_float(cell(r, val_i)),
            )
        )

    if not out.positions:
        out.warnings.append("No positions parsed from the CSV.")
    return out


# ---------------------------------------------------------------------------
# NetBenefits 401k PDF — pure text row parser (unit-testable)
# ---------------------------------------------------------------------------

# A holdings line looks roughly like:
#   FUND NAME [SYMBOL]   123.456   $12.34   $1,523.90
# We anchor on the trailing "<units> <price> <value>" numeric triple and treat
# everything before it as the fund name (optionally ending in a (TICKER)).
_MONEY = r"\$?\(?-?[\d,]+\.\d{2}\)?"
_NUM = r"-?[\d,]+\.?\d*"
_HOLDING_LINE = re.compile(
    rf"^(?P<name>.+?)\s+(?P<units>{_NUM})\s+(?P<price>{_MONEY})\s+(?P<value>{_MONEY})\s*$"
)
_TICKER_IN_NAME = re.compile(r"\(([A-Z]{1,6})\)\s*$")
_DATE_HINT = re.compile(
    r"(?:as of|statement period ending|period ending|ending)\s*:?\s*([A-Za-z0-9,/\-\. ]{6,20})",
    re.IGNORECASE,
)


def _slug_ticker(name: str) -> str:
    """Derive a stable pseudo-ticker for funds with no real symbol."""
    words = re.findall(r"[A-Za-z0-9]+", name.upper())
    return ("".join(w[0] for w in words)[:8]) or "FUND"


def parse_positions_from_text(text: str) -> ParsedPortfolio:
    out = ParsedPortfolio(source_format="fidelity_401k_pdf")

    m = _DATE_HINT.search(text)
    if m:
        out.statement_date = _parse_loose_date(m.group(1).strip())

    for raw_line in text.splitlines():
        line = raw_line.strip()
        if not line:
            continue
        low = line.lower()
        # Skip obvious header/summary/total lines.
        if any(
            k in low
            for k in (
                "shares", "units", "price", "ending", "beginning", "total",
                "account", "vested", "contribution", "summary", "balance as",
            )
        ) and not _HOLDING_LINE.match(line):
            continue
        hm = _HOLDING_LINE.match(line)
        if not hm:
            continue
        units = _to_float(hm.group("units"))
        price = _to_float(hm.group("price"))
        value = _to_float(hm.group("value"))
        if units is None or units <= 0 or value is None:
            continue
        name = hm.group("name").strip()
        tm = _TICKER_IN_NAME.search(name)
        if tm:
            ticker = tm.group(1)
            name = _TICKER_IN_NAME.sub("", name).strip()
        else:
            ticker = _slug_ticker(name)
        out.positions.append(
            ParsedPosition(
                ticker=ticker,
                name=name,
                shares=units,
                current_price=price,
                market_value=value,
                # cost basis unknown in a statement; approximate with value
                # (user can refine). Flagged via warning below.
                cost_basis_per_share=price,
                cost_basis_total=value,
                acquired_on=out.statement_date,
            )
        )

    if out.positions:
        out.warnings.append(
            "401k statements don't include cost basis; seeded each fund's cost "
            "basis at its current value. Adjust lots later for accurate gains."
        )
    else:
        out.warnings.append("No fund holdings could be parsed from the PDF.")
    return out


def _parse_netbenefits_pdf(content_bytes: bytes) -> ParsedPortfolio:
    import pdfplumber

    text_parts: List[str] = []
    try:
        with pdfplumber.open(io.BytesIO(content_bytes)) as pdf:
            for page in pdf.pages:
                # Prefer extracted tables (cleaner columns); fall back to text.
                for table in page.extract_tables() or []:
                    for row in table:
                        cells = [c for c in (row or []) if c]
                        if cells:
                            text_parts.append(" ".join(str(c).replace("\n", " ") for c in cells))
                page_text = page.extract_text() or ""
                if page_text:
                    text_parts.append(page_text)
    except Exception as e:
        raise HTTPException(status_code=400, detail=f"Could not read PDF: {e}")

    return parse_positions_from_text("\n".join(text_parts))


# ---------------------------------------------------------------------------
# Detection + orchestration
# ---------------------------------------------------------------------------

def _detect(filename: Optional[str], content_bytes: bytes) -> str:
    name = (filename or "").lower()
    if content_bytes[:5] == b"%PDF-" or name.endswith(".pdf"):
        return "pdf"
    if name.endswith(".csv"):
        return "csv"
    # Sniff: CSVs are text with commas in the first non-empty line.
    head = content_bytes[:2000].decode("utf-8", errors="replace")
    if "," in head:
        return "csv"
    return "unknown"


def import_positions(
    db: Session,
    account_id: int,
    filename: Optional[str],
    content_bytes: bytes,
    scope: Scope,
    apply: bool = False,
) -> dict:
    account = ledger_service.require_account(db, account_id, scope)
    if account.is_actively_synced:
        raise HTTPException(
            status_code=400,
            detail="This account is synced from your brokerage, so positions can't be imported over it. Switch it to By hand in Settings → Accounts & syncing first.",
        )
    if not content_bytes:
        raise HTTPException(status_code=400, detail="Uploaded file is empty.")

    kind = _detect(filename, content_bytes)
    if kind == "pdf":
        portfolio = _parse_netbenefits_pdf(content_bytes)
    elif kind == "csv":
        portfolio = parse_fidelity_csv(content_bytes.decode("utf-8", errors="replace"))
    else:
        raise HTTPException(
            status_code=400,
            detail="Unsupported file. Upload a Fidelity Positions CSV or a NetBenefits PDF.",
        )

    positions = portfolio.positions
    total_value = sum(p.market_value or 0 for p in positions)
    total_cost = sum(
        (p.cost_basis_total if p.cost_basis_total is not None else (p.market_value or 0))
        for p in positions
    )

    created_holdings = 0
    created_lots = 0
    if apply and positions:
        # Opt the account into investment tracking on first import.
        account.is_investment = True
        for p in positions:
            holding = (
                db.query(HoldingModel)
                .filter(HoldingModel.account_id == account_id, HoldingModel.ticker == p.ticker)
                .first()
            )
            if not holding:
                holding = HoldingModel(user_id=scope.user_id, account_id=account_id, ticker=p.ticker, name=p.name)
                db.add(holding)
                db.flush()
                created_holdings += 1
            elif p.name and not holding.name:
                holding.name = p.name
            # Seed a current price so value shows before the API is connected;
            # an API refresh later overrides it. Not marked unpriceable so a
            # real ticker can still be quoted live.
            if p.current_price is not None:
                holding.manual_price = p.current_price
                holding.manual_price_at = datetime.utcnow()
                _cache_current_price(db, p.ticker, p.current_price, portfolio.source_format)
            price_per_share = (
                p.cost_basis_per_share
                if p.cost_basis_per_share is not None
                else (p.current_price if p.current_price is not None else 0.0)
            )
            db.add(
                InvestmentLotModel(
                    user_id=scope.user_id,
                    holding_id=holding.id,
                    shares=p.shares or 0.0,
                    price_per_share=price_per_share,
                    acquired_on=p.acquired_on,  # None for CSV; statement date for PDF
                    source=portfolio.source_format,
                )
            )
            created_lots += 1
        # Recompute the account's derived value + record history.
        account.balance = round(total_value, 2)
        db.add(BalanceHistoryModel(
            user_id=scope.user_id, account_id=account.id, balance=account.balance, source="investment"
        ))
        db.commit()

    return {
        "account_id": account_id,
        "account_name": account.name,
        "source_format": portfolio.source_format,
        "statement_date": portfolio.statement_date,
        "position_count": len(positions),
        "total_value": round(total_value, 2),
        "total_cost_basis": round(total_cost, 2),
        "applied": apply and bool(positions),
        "created_holdings": created_holdings,
        "created_lots": created_lots,
        "positions": [
            {
                "ticker": p.ticker,
                "name": p.name,
                "shares": p.shares,
                "cost_basis_per_share": p.cost_basis_per_share,
                "current_price": p.current_price,
                "market_value": p.market_value,
                "acquired_on": p.acquired_on,
            }
            for p in positions
        ],
        "warnings": portfolio.warnings,
    }


def _cache_current_price(db: Session, ticker: str, price: float, source: str) -> None:
    today = clock.today()
    row = (
        db.query(SecurityPriceModel)
        .filter(
            SecurityPriceModel.ticker == ticker.upper(),
            SecurityPriceModel.kind == "current",
            SecurityPriceModel.as_of == today,
        )
        .first()
    )
    if row:
        row.price = price
        row.source = source
        row.fetched_at = datetime.utcnow()
    else:
        db.add(
            SecurityPriceModel(
                ticker=ticker.upper(),
                price=price,
                as_of=today,
                kind="current",
                source=source,
                fetched_at=datetime.utcnow(),
            )
        )
