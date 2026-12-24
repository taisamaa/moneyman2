"""core.ignore_rules + the built-in statement-boilerplate filter — keeping
mis-parsed summary/header lines (which can coincidentally contain both a
date-shaped and a dollar-shaped token, the only two things the tabular-line
parser checks for) from ever showing up as fake transactions.
"""

from pdf_helpers import pdf_from_lines

from core import ignore_rules
from models.account import AccountModel
from models.ignore_rule import IgnoreRuleModel
from services.statement_parsers.capital_one import parse_capital_one_pdf
from ledger_helpers import ledger_of


def test_previous_balance_summary_line_is_not_parsed_as_a_transaction():
    """Regression, from a real Capital One import: 'Previous Balance
    Payments Other Credits Transac...' showed up as a fake -$1,036.55
    transaction — it's a summary section label, not a purchase."""
    lines = [
        "Capital One Quicksilver",
        "Jul 24, 2026   Previous Balance Payments Other Credits Transactions   $1,036.55",
        "Jul 22   SHELL OIL 57443210   $38.00",
    ]
    pdf = pdf_from_lines(lines)
    stmt = parse_capital_one_pdf(pdf, is_credit_card=True, year_hint=2026)
    descriptions = [t.description for t in stmt.transactions]

    assert not any("Previous Balance" in d for d in descriptions)
    assert any("SHELL" in d for d in descriptions)
    assert len(stmt.transactions) == 1


def test_available_credit_summary_line_is_not_parsed_as_a_transaction():
    """Regression, from the same real import: 'Available Credit (as of ,
    2026)' showed up as a fake -$29,096.70 transaction."""
    lines = [
        "Capital One Quicksilver",
        "Available Credit (as of Jul 24, 2026)   $29,096.70",
        "Jul 22   SHELL OIL 57443210   $38.00",
    ]
    pdf = pdf_from_lines(lines)
    stmt = parse_capital_one_pdf(pdf, is_credit_card=True, year_hint=2026)
    descriptions = [t.description for t in stmt.transactions]

    assert not any("Available Credit" in d for d in descriptions)
    assert len(stmt.transactions) == 1


def test_other_common_boilerplate_labels_are_filtered():
    lines = [
        "Jul 1   New Balance   $842.10",
        "Jul 1   Minimum Payment Due   $35.00",
        "Jul 1   Total Credit Line   $10,000.00",
        "Jul 22   SHELL OIL 57443210   $38.00",
    ]
    pdf = pdf_from_lines(lines)
    stmt = parse_capital_one_pdf(pdf, is_credit_card=True, year_hint=2026)
    assert len(stmt.transactions) == 1
    assert "SHELL" in stmt.transactions[0].description


def test_add_ignore_rule_then_matches_any(db, test_user_id, test_scope):
    ignore_rules.add_ignore_rule(db, "Some Weird Summary Field", test_scope)
    patterns = ignore_rules.get_patterns(db, test_scope)
    assert ignore_rules.matches_any("Some Weird Summary Field", patterns)
    assert ignore_rules.matches_any("some weird summary field", patterns)  # case-insensitive
    assert not ignore_rules.matches_any("TRADER JOE S", patterns)


def test_add_ignore_rule_is_idempotent(db, test_user_id, test_scope):
    ignore_rules.add_ignore_rule(db, "Duplicate Field", test_scope)
    ignore_rules.add_ignore_rule(db, "Duplicate Field", test_scope)
    assert db.query(IgnoreRuleModel).count() == 1


def test_import_excludes_rows_matching_a_learned_ignore_rule(db, test_user_id, test_scope):
    from services import expense_import_service as svc

    account = AccountModel(
        user_id=test_user_id, ledger_id=ledger_of(test_user_id), name="Ignore Rule Test Card", type="Credit Card",
        balance=0.0, is_liability=True,
    )
    db.add(account)
    db.flush()
    db.commit()
    db.refresh(account)

    ignore_rules.add_ignore_rule(db, "Rewards Points Summary", test_scope)

    lines = [
        "Jul 1   Rewards Points Summary   $412.00",
        "Jul 22   SHELL OIL 57443210   $38.00",
    ]
    pdf = pdf_from_lines(lines)
    result = svc.import_expenses(db, account.id, "cc.pdf", pdf, apply=True, scope=test_scope)

    assert result["transaction_count"] == 1
    assert result["ignored_count"] == 1
    assert any("not a transaction" in w for w in result["warnings"])
