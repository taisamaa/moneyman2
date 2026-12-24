"""Compares what the parser read with what the generator drew."""

from collections import Counter
from datetime import date

from statement_reader import read_statement as parse_universal_pdf

from .generator import Stmt, render, make_stmt
from .specs import SPECS


def expected_rows(spec, st: Stmt):
    rows = [(t.date, round(t.amount, 2), " ".join(t.desc.split())) for t in st.txns]
    if st.hidden_interest:
        rows.append((st.end, round(-st.hidden_interest, 2), "Interest charged"))
    return rows


def run_case(spec_name: str, seed: int, start: date):
    spec = SPECS[spec_name]
    st = make_stmt(spec.kind, seed, start)
    pdf = render(spec, st)
    parsed = parse_universal_pdf(pdf, is_credit_card=spec.kind == "card", today=date(2026, 12, 11))
    return spec, st, parsed


def diff(spec, st: Stmt, parsed) -> str:
    want = Counter((d, a) for d, a, _ in expected_rows(spec, st))
    got = Counter((t.date, t.amount) for t in parsed.transactions)
    problems = []
    for k in (want - got):
        problems.append(f"missing  {k[0]} {k[1]:>10.2f}")
    for k in (got - want):
        problems.append(f"unwanted {k[0]} {k[1]:>10.2f}")
    # descriptions: every expected one must appear exactly once for its (date, amount)
    wd = {}
    for d, a, desc in expected_rows(spec, st):
        wd.setdefault((d, a), []).append(desc)
    for t in parsed.transactions:
        descs = wd.get((t.date, t.amount))
        if descs and " ".join(t.description.split()) not in descs and not t.synthesized:
            problems.append(f"desc     {t.date} {t.amount:>10.2f} got {t.description!r} want {descs[0]!r}")
    rec = parsed.reconciliation or {}
    if rec.get("status") != "ok":
        problems.append(f"reconciliation {rec.get('status')} ({rec.get('note')})")
    return "\n".join(problems)
