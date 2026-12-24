"""Every layout family, three different statements each (one crossing New Year), must be read exactly."""

from datetime import date

import pytest

from .check import diff, run_case
from .specs import SPECS

STARTS = [date(2025, 3, 3), date(2025, 12, 12), date(2026, 2, 1)]


@pytest.mark.parametrize("name", sorted(SPECS))
@pytest.mark.parametrize("seed,start", list(enumerate(STARTS, start=1)))
def test_layout_is_read_exactly(name, seed, start):
    spec, st, parsed = run_case(name, seed, start)
    problems = diff(spec, st, parsed)
    assert not problems, f"{name} seed={seed}:\n{problems}"
    assert parsed.confidence == "high"
