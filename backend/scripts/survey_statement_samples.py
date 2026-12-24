"""Read every sample statement and record how it went in tests/statement_samples/expected.json.

    python scripts/survey_statement_samples.py            # print a table
    python scripts/survey_statement_samples.py --update   # also rewrite expected.json (do this after a real improvement)

A sample has no hand-checked answer, so the measure is the statement's own balance check: `ok` means the rows add up.
"""

import json
import sys
from datetime import date
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT))

from statement_reader import StatementError, read_statement  # noqa: E402

PDFS = ROOT / "tests" / "statement_samples" / "pdfs"
EXPECTED = ROOT / "tests" / "statement_samples" / "expected.json"


def survey_one(path: Path) -> dict:
    best = None
    for card in (False, True):
        try:
            st = read_statement(path.read_bytes(), is_credit_card=card, today=date(2026, 12, 11))
        except StatementError:
            return {"status": "unreadable", "rows": 0}
        rec = st.reconciliation or {}
        parts = len(st.sections)
        cand = {"status": rec.get("status") or "unavailable", "rows": len(st.transactions), "accounts": parts or 1, "card": card}
        if parts:  # combined statement: judged by its accounts
            cand["status"] = "ok" if all((s.reconciliation or {}).get("status") == "ok" for s in st.sections) else "mismatch"
            cand["rows"] = sum(len(s.transactions) for s in st.sections)
        key = (cand["status"] == "ok", cand["rows"])
        if best is None or key > best[0]:
            best = (key, cand)
    return best[1]


def main(argv) -> int:
    results = {p.stem: survey_one(p) for p in sorted(PDFS.glob("*.pdf"))}
    counts = {}
    for name, r in results.items():
        counts[r["status"]] = counts.get(r["status"], 0) + 1
        print(f"{name:30} {r['status']:12} rows={r['rows']}")
    print(counts)
    if "--update" in argv:
        EXPECTED.write_text(json.dumps(results, indent=1, sort_keys=True) + "\n")
        print(f"wrote {EXPECTED}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
