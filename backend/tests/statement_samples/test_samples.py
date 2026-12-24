"""Real example statements from banks, read by the reader and compared with how they went last time.

The PDFs are not in the repository (other people's documents): `python scripts/fetch_statement_samples.py` downloads them.
Without them these tests skip. A change may improve a sample but never make one worse.
"""

import json
import sys
from pathlib import Path

import pytest

ROOT = Path(__file__).resolve().parent.parent.parent
sys.path.insert(0, str(ROOT / "scripts"))

PDFS = Path(__file__).resolve().parent / "pdfs"
EXPECTED = json.loads((Path(__file__).resolve().parent / "expected.json").read_text()) if (Path(__file__).resolve().parent / "expected.json").exists() else {}

_RANK = {"ok": 2, "unavailable": 1, "mismatch": 0, "unreadable": 0}


@pytest.mark.skipif(not PDFS.exists() or not any(PDFS.glob("*.pdf")), reason="sample statements not downloaded")
@pytest.mark.parametrize("name", sorted(EXPECTED))
def test_sample_is_not_read_worse_than_before(name):
    from survey_statement_samples import survey_one

    path = PDFS / f"{name}.pdf"
    if not path.exists():
        pytest.skip("sample missing")
    before, now = EXPECTED[name], survey_one(path)
    assert _RANK[now["status"]] >= _RANK[before["status"]], (before, now)
    if before["status"] == "ok":
        assert now["rows"] == before["rows"], (before, now)
