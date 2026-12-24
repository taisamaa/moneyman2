"""python -m statement_reader statement.pdf [--card] [--all]   — read a statement and print what it found."""

import sys
from datetime import date

from . import StatementError, read_statement


def main(argv: list) -> int:
    args = [a for a in argv if not a.startswith("--")]
    if not args:
        print(__doc__)
        return 2
    show_all = "--all" in argv
    with open(args[0], "rb") as f:
        content = f.read()
    try:
        st = read_statement(content, is_credit_card="--card" in argv, today=date.today())
    except StatementError as e:
        print(f"cannot read: {e.message}")
        return 1
    rec = st.reconciliation or {}
    print(f"{len(st.transactions)} rows  confidence={st.confidence}  balance check={rec.get('status')}")
    for t in st.transactions if show_all else st.transactions[:20]:
        print(f"  {t.date}  {t.amount:>12.2f}  {t.description}")
    for w in st.warnings:
        print(f"  ! {w}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
