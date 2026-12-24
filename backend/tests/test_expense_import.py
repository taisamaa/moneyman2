"""expense_import_service.import_expenses(): the orchestration layer — CSV/
OFX reuse, month-range scoping, dedup, categorization-on-import, and DB
writes. Per-bank PDF parsing correctness lives in its own test module per
bank (test_parser_chase.py, test_parser_capital_one.py, test_parser_generic.py)
so a fix for one bank's fixtures can't accidentally hide a regression in
another's — this file only cares that the pieces are wired together
correctly, not what any specific bank's statement looks like. Reuses the
same real-statement-shaped Chase fixtures as test_parser_chase.py rather
than keeping a second, drifting copy.
"""

from datetime import date as date_

from pdf_helpers import pdf_from_lines
from test_parser_chase import CHASE_CHECKING_LINES, CHASE_CREDIT_CARD_LINES

from models.account import AccountModel
from models.transaction import TransactionModel
from services import expense_import_service as svc
from ledger_helpers import ledger_of


def _account(db, name, type_, user_id):
    acct = AccountModel(user_id=user_id, ledger_id=ledger_of(user_id), name=name, type=type_, balance=0.0)
    db.add(acct)
    db.flush()
    db.commit()
    db.refresh(acct)
    return acct


def test_import_expenses_from_credit_card_pdf_categorizes_and_hides_billpay(db, test_user_id, test_scope):
    account = _account(db, "Chase Sapphire", "Credit Card", test_user_id)
    pdf = pdf_from_lines(CHASE_CREDIT_CARD_LINES)

    result = svc.import_expenses(db, account.id, "chase.pdf", pdf, apply=True, scope=test_scope)
    assert result["detected_bank"] == "chase"
    # Billpay ("Payment Thank You-Mobile") is saved but never shown — 5 rows
    # parsed, only 4 counted/previewed.
    assert result["transaction_count"] == 4
    assert result["billpay_count"] == 1
    assert not any("Payment Thank You" in t["description"] for t in result["transactions"])
    assert any("bill payment" in w for w in result["warnings"])

    rows = db.query(TransactionModel).filter(TransactionModel.account_id == account.id).all()
    assert len(rows) == 5  # billpay IS saved, just not shown

    grubhub = next(r for r in rows if "GRUBHUB" in (r.original_description or r.description))  # the bank's wording is kept (v0.13.0)
    assert grubhub.kind == "expense"
    assert grubhub.category is not None
    assert grubhub.category.name == "Food Delivery"

    payment = next(r for r in rows if "Payment Thank You" in r.description)
    assert payment.kind == "billpay"
    assert payment.category_id is None  # billpay is never categorized


def test_import_expenses_checking_categorizes_income_and_expenses_correctly(db, test_user_id, test_scope):
    account = _account(db, "Chase Checking", "Checking Acc", test_user_id)
    pdf = pdf_from_lines(CHASE_CHECKING_LINES)

    result = svc.import_expenses(db, account.id, "chase_checking.pdf", pdf, apply=True, scope=test_scope)
    assert result["transaction_count"] == 3

    rows = db.query(TransactionModel).filter(TransactionModel.account_id == account.id).all()
    payroll = next(r for r in rows if "Meridian" in r.description)
    assert payroll.kind == "income"
    assert payroll.amount == 2291.73  # not the running-balance column

    total_expense = sum(r.amount for r in rows if r.kind == "expense")
    assert round(total_expense, 2) == -2048.38  # City Gas (-48.38) + Zelle (-2000.00)


def test_a_freshly_created_category_rule_applies_to_the_very_next_import(db, test_user_id, test_scope):
    """The exact scenario behind 'every new transaction follows the
    categorization rules as soon as it's synced', for the CSV import path:
    a rule the user just created by hand on the Category Rules screen (not
    a seeded rule) must apply the very first time a matching row is ever
    imported — categorize() re-queries CategoryRuleModel fresh on every
    call, no caching, so this should just work; verified end to end rather
    than assumed, since this file previously had no coverage proving a
    hand-created rule (as opposed to a seeded one) actually takes effect."""
    from models.category import CategoryModel
    from schemas.expense import CategoryRuleCreate
    from services import expense_service

    travel_id = db.query(CategoryModel).filter_by(user_id=test_user_id, name="Travel").one().id
    expense_service.create_category_rule(
        db, CategoryRuleCreate(pattern="acme rentals", category_id=travel_id), test_scope,
    )

    account = _account(db, "Everyday Checking", "Checking Acc", test_user_id)
    csv_content = (
        "Date,Description,Amount,Balance\n"
        "01/15/2026,ACME RENTALS #4471,-145.00,812.90\n"
    ).encode()

    result = svc.import_expenses(db, account.id, "statement.csv", csv_content, apply=True, scope=test_scope)
    assert result["transaction_count"] == 1

    row = db.query(TransactionModel).filter(TransactionModel.account_id == account.id).one()
    assert row.category_id == travel_id


def test_reimporting_same_pdf_does_not_duplicate(db, test_user_id, test_scope):
    account = _account(db, "Chase Sapphire", "Credit Card", test_user_id)
    pdf = pdf_from_lines(CHASE_CREDIT_CARD_LINES)

    svc.import_expenses(db, account.id, "chase.pdf", pdf, apply=True, scope=test_scope)
    second = svc.import_expenses(db, account.id, "chase.pdf", pdf, apply=True, scope=test_scope)

    assert second["skipped_duplicates"] == 5
    rows = db.query(TransactionModel).filter(TransactionModel.account_id == account.id).all()
    assert len(rows) == 5  # not 10


def test_import_with_month_range_excludes_out_of_cycle_transactions(db, test_user_id, test_scope):
    """A 16th-15th billing cycle spans two calendar months — the user picks
    which month an import counts toward, and anything outside that range is
    left out rather than silently imported."""
    account = AccountModel(user_id=test_user_id, ledger_id=ledger_of(test_user_id), name="Card Cycle Test", type="Credit Card", balance=0.0, is_liability=True)
    db.add(account)
    db.flush()
    db.commit()
    db.refresh(account)

    lines = [
        "Chase Freedom Unlimited",
        "Minimum Payment Due: $10.00",
        "07/20/26   STARBUCKS STORE #4521         14.35",  # before the window
        "08/02/26   CHEVRON 0123456                42.10",  # inside the window
        "08/10/26   AMAZON.COM*AB12CD3             89.99",  # inside the window
        "08/17/26   TARGET STORE #55               25.00",  # after the window
    ]
    pdf = pdf_from_lines(lines)

    result = svc.import_expenses(
        db, account.id, "chase.pdf", pdf, apply=True, scope=test_scope,
        month_start=date_(2026, 8, 1), month_end=date_(2026, 8, 15),
    )
    assert result["transaction_count"] == 2
    assert result["out_of_range"] == 2
    assert any("outside the selected month" in w for w in result["warnings"])

    rows = db.query(TransactionModel).filter(TransactionModel.account_id == account.id).all()
    # the bank's wording is kept, and what is shown is tidied (v0.13.0)
    assert {r.original_description for r in rows} == {"CHEVRON 0123456", "AMAZON.COM*AB12CD3"}
    assert {r.description for r in rows} == {"Chevron", "Amazon"}


def test_preview_does_not_write_to_db(db, test_user_id, test_scope):
    account = _account(db, "Chase Sapphire", "Credit Card", test_user_id)
    pdf = pdf_from_lines(CHASE_CREDIT_CARD_LINES)

    result = svc.import_expenses(db, account.id, "chase.pdf", pdf, apply=False, scope=test_scope)
    assert result["applied"] is False
    assert result["transaction_count"] == 4  # billpay excluded from the count even in preview
    assert db.query(TransactionModel).filter(TransactionModel.account_id == account.id).count() == 0


def test_duplicate_shaped_rows_in_same_statement_both_import(db, test_user_id, test_scope):
    """Regression, from a real import that crashed with a 500: two entirely
    separate transactions shared the same date+amount+description
    ("AMAZON MKTPLACE PMTS Amzn.com/bill WA" — $28.48, same day, twice) —
    since external_id is a hash of exactly those fields, both rows hashed
    to the same id and collided on the (account_id, external_id) unique
    constraint at insert time, failing the whole batch. Both real rows must
    now import successfully as two distinct transactions."""
    account = _account(db, "Cap One Duplicate Shape Test", "Credit Card", test_user_id)
    lines = [
        "Capital One",
        "Jun 26   AMAZON MKTPLACE PMTS Amzn.com/bill WA   - $28.48",
        "Jun 26   AMAZON MKTPLACE PMTS Amzn.com/bill WA   - $28.48",
        "Jun 22   SHELL OIL 57443210                      $38.00",
    ]
    pdf = pdf_from_lines(lines)
    result = svc.import_expenses(db, account.id, "cc.pdf", pdf, apply=True, scope=test_scope)
    assert result["transaction_count"] == 3
    assert result["skipped_duplicates"] == 0

    rows = db.query(TransactionModel).filter(TransactionModel.account_id == account.id).all()
    amazon_rows = [r for r in rows if "AMAZON" in (r.original_description or r.description)]
    assert len(amazon_rows) == 2  # both saved
    assert len({r.external_id for r in amazon_rows}) == 2  # with distinct external_ids


def test_reimporting_statement_with_duplicate_shaped_rows_still_dedups_correctly(db, test_user_id, test_scope):
    """Re-importing the exact same file (both Amazon rows again) must skip
    both as duplicates, not create a 3rd/4th copy — proves the occurrence
    counting is deterministic across re-parses of the same file, not random
    per run."""
    account = _account(db, "Cap One Duplicate Reimport Test", "Credit Card", test_user_id)
    lines = [
        "Capital One",
        "Jun 26   AMAZON MKTPLACE PMTS Amzn.com/bill WA   - $28.48",
        "Jun 26   AMAZON MKTPLACE PMTS Amzn.com/bill WA   - $28.48",
    ]
    pdf = pdf_from_lines(lines)
    svc.import_expenses(db, account.id, "cc.pdf", pdf, apply=True, scope=test_scope)
    second = svc.import_expenses(db, account.id, "cc.pdf", pdf, apply=True, scope=test_scope)

    assert second["skipped_duplicates"] == 2
    rows = db.query(TransactionModel).filter(TransactionModel.account_id == account.id).all()
    assert len(rows) == 2  # not 4


def test_unmatched_credit_card_credit_excluded_from_income_total(db, test_user_id, test_scope):
    """A real card credit (e.g. an Amazon Marketplace credit) must count as
    its own "credit" kind, not "income" — and the expense summary's
    total_income (which only sums kind='income') must not include it, so a
    card credit never inflates the user's real earnings total."""
    from services import expense_service

    account = _account(db, "Cap One Credit Kind Test", "Credit Card", test_user_id)
    lines = [
        "Capital One",
        "Jul 22   SHELL OIL 57443210               $38.00",
        "Jul 24   AMAZON MKTPLACE PMTS Amzn.com/bill WA   - $14.00",
    ]
    pdf = pdf_from_lines(lines)
    result = svc.import_expenses(db, account.id, "cc.pdf", pdf, apply=True, scope=test_scope)
    assert result["transaction_count"] == 2

    rows = db.query(TransactionModel).filter(TransactionModel.account_id == account.id).all()
    credit_row = next(r for r in rows if "AMAZON" in (r.original_description or r.description))
    assert credit_row.kind == "credit"
    assert credit_row.amount == 14.00
    assert credit_row.category_id is None  # credits aren't categorized, like billpay

    summary = expense_service.get_summary(db, scope=test_scope, account_ids=[account.id])
    assert summary["total_income"] == 0.0  # the credit must NOT count as income
    assert summary["total_expense"] == 38.00


def test_csv_import_reuses_generic_parser_for_checking(db, test_user_id, test_scope):
    account = _account(db, "Generic Bank Checking", "Checking Acc", test_user_id)
    csv_text = (
        "Date,Description,Amount\n"
        "2026-07-01,ACME CORP PAYROLL,2740.00\n"
        "2026-07-03,STARBUCKS STORE #4521,-14.35\n"
    ).encode()

    result = svc.import_expenses(db, account.id, "export.csv", csv_text, apply=True, scope=test_scope)
    assert result["transaction_count"] == 2
    rows = db.query(TransactionModel).filter(TransactionModel.account_id == account.id).all()
    kinds = {(r.original_description or r.description): r.kind for r in rows}
    assert kinds["ACME CORP PAYROLL"] == "income"
    assert kinds["STARBUCKS STORE #4521"] == "expense"
    assert {r.description for r in rows} == {"Acme Corp Payroll", "Starbucks"}   # shown tidied (v0.13.0)
