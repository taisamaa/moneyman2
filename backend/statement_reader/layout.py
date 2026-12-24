"""Reads a PDF into positioned text lines.

Every bank lays its statements out differently, but they all share one thing: a transaction is a ROW, and which column
a number sits in says what it means (money out, money in, running balance). Flat text loses that, so this module keeps
each word's horizontal position and groups words that share a baseline into a `Line`.
"""

import io
import re
from dataclasses import dataclass
from typing import List

from .errors import StatementError


@dataclass
class Word:
    text: str
    x0: float
    x1: float


@dataclass
class Line:
    page: int
    top: float
    bottom: float
    words: List[Word]

    @property
    def text(self) -> str:
        return " ".join(w.text for w in self.words)

    @property
    def height(self) -> float:
        return max(self.bottom - self.top, 1.0)


_PAGE_X_OF_Y = re.compile(r"^\W*page\s+\d+\s*(of|/)\s*\d+\W*$", re.IGNORECASE)


def _group_words(page_no: int, words: list) -> List[Line]:
    rows: list = []
    for w in sorted(words, key=lambda w: (w["top"], w["x0"])):
        cy = (w["top"] + w["bottom"]) / 2
        h = max(w["bottom"] - w["top"], 1.0)
        for row in rows[-2:]:
            if abs(cy - row["cy"]) <= max(2.0, 0.45 * min(h, row["h"])):
                row["words"].append(w)
                break
        else:
            rows.append({"cy": cy, "h": h, "words": [w]})
    lines: List[Line] = []
    for row in sorted(rows, key=lambda r: r["cy"]):
        ws = sorted(row["words"], key=lambda w: w["x0"])
        lines.append(
            Line(
                page=page_no,
                top=min(w["top"] for w in ws),
                bottom=max(w["bottom"] for w in ws),
                words=[Word(str(w["text"]), float(w["x0"]), float(w["x1"])) for w in ws if str(w["text"]).strip()],
            )
        )
    return [ln for ln in lines if ln.words]


def read_lines(content: bytes) -> List[Line]:
    """Every line of every page, top to bottom, each word with its x position. Raises a 400 a person can act on."""
    import pdfplumber

    try:
        pdf = pdfplumber.open(io.BytesIO(content))
    except Exception as e:  # noqa: BLE001 — pdfminer raises many unrelated types
        name, msg = type(e).__name__.lower(), str(e).lower()
        if "password" in name or "password" in msg or "encrypt" in msg:
            raise StatementError("This PDF is password-protected. Open it, save an unprotected copy (or download the statement again as a CSV), and try again.",
            )
        raise StatementError(f"Could not read PDF: {e}")

    lines: List[Line] = []
    with pdf:
        for page_no, page in enumerate(pdf.pages):
            try:
                words = page.extract_words(x_tolerance=2, y_tolerance=2, keep_blank_chars=False, use_text_flow=False)
            except Exception:  # noqa: BLE001 — a damaged page must not lose the others
                continue
            lines.extend(_group_words(page_no, words))
    return [ln for ln in lines if not _PAGE_X_OF_Y.match(ln.text)]
