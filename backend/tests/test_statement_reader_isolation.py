"""statement_reader is a standalone module: it must not import the app (web framework, database, models, services)."""

import ast
from pathlib import Path

PKG = Path(__file__).resolve().parent.parent / "statement_reader"
FORBIDDEN = {"fastapi", "sqlalchemy", "models", "services", "core", "api", "schemas", "routers", "starlette"}


def test_the_reader_imports_nothing_from_the_app():
    offenders = []
    for path in PKG.glob("*.py"):
        for node in ast.walk(ast.parse(path.read_text())):
            names = []
            if isinstance(node, ast.Import):
                names = [a.name for a in node.names]
            elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
                names = [node.module]
            for n in names:
                if n.split(".")[0] in FORBIDDEN:
                    offenders.append(f"{path.name}: {n}")
    assert not offenders, offenders


def test_a_pdf_with_no_transactions_returns_a_warning_not_an_error():
    from datetime import date

    from pdf_helpers import pdf_from_lines
    from statement_reader import read_statement

    st = read_statement(pdf_from_lines(["Welcome to your bank", "Thank you for banking with us"]), is_credit_card=False, today=date(2026, 12, 11))
    assert st.transactions == []
    assert st.confidence == "low"
    assert st.warnings
