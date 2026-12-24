"""What the reader hands back. Plain dataclasses: no database, no web framework."""

from dataclasses import dataclass, field
from datetime import date
from typing import List, Optional


@dataclass
class ParsedTxn:
    date: Optional[date]
    amount: float  # negative = money out, positive = money in
    description: str
    raw_mcc: Optional[str] = None
    posted_date: Optional[date] = None
    synthesized: bool = False  # not a printed row: added so the statement's own totals add up (interest, fees)


@dataclass
class ParsedStatement:
    source_format: str = ""  # csv | ofx | pdf_generic | pdf_chase | pdf_capital_one
    detected_bank: Optional[str] = None
    transactions: List[ParsedTxn] = field(default_factory=list)
    warnings: List[str] = field(default_factory=list)
    # How far the result can be trusted: `reconciliation` is the statement's own opening/closing balance checked
    # against the rows read (status "ok" | "mismatch" | "unavailable").
    confidence: str = "unknown"  # high | medium | low
    reconciliation: Optional[dict] = None
    skipped_lines: List[str] = field(default_factory=list)
    period_start: Optional[date] = None
    period_end: Optional[date] = None
    # A combined statement holds several accounts; each is read and checked on its own.
    account_label: Optional[str] = None
    sections: List["ParsedStatement"] = field(default_factory=list)
    section_index: Optional[int] = None
