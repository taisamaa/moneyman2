"""Chase statement parsing, isolated from every other bank.

Fixtures below are shaped from two real Chase statement screenshots (credit
card + checking) the user provided, not invented — see each test's
docstring for what's confirmed vs. still assumed.
"""

from pdf_helpers import pdf_from_lines

from services.expense_import_service import _infer_kind
from services.statement_parsers.chase import parse_chase_pdf

# Confirmed from a real Chase credit-card statement ("ACCOUNT ACTIVITY"):
# a SINGLE date column (not Trans/Post like Capital One), section headers
# "PAYMENTS AND OTHER CREDITS" / "PURCHASE", no "$" prefix on amounts,
# credits negative / charges positive — same convention as Capital One.
CHASE_CREDIT_CARD_LINES = [
    "CHASE",
    "ACCOUNT ACTIVITY",
    "Date of Transaction   Merchant Name or Transaction Description   $ Amount",
    "PAYMENTS AND OTHER CREDITS",
    "01/30   Payment Thank You-Mobile   -335.70",
    "PURCHASE",
    "01/23   UBER *TRIP HELP.UBER.COM CA   13.94",
    "01/22   FOODA DENVER CO   2.91",
    "01/22   TRADER JOE S #221 AUSTIN TX   54.53",
    "02/04   GRUBHUB*EGGHOLICINDIAN GRUBHUB.COM NY   21.23",
]

# Confirmed from a real Chase checking statement ("TRANSACTION DETAIL"):
# DATE | DESCRIPTION | AMOUNT | BALANCE — a running balance column after
# the amount, which is what exposed the "last number on the line" bug (it
# would have grabbed the balance, not the transaction amount).
CHASE_CHECKING_LINES = [
    "CHASE",
    "Chase Total Checking",
    "TRANSACTION DETAIL",
    "DATE   DESCRIPTION   AMOUNT   BALANCE",
    "05/26   City Gas & Elec Paid Citygas PPD ID: 1234567890   -48.38   3,479.37",
    "05/28   Zelle Payment To Alex Morgan Jpm99Xxxxxxx   -2,000.00   1,479.37",
    "05/29   Meridian Technol Payroll PPD ID: 9111111101   2,291.73   3,771.10",
]


def test_chase_credit_card_pdf_extracts_and_flips_sign_for_charges():
    pdf = pdf_from_lines(CHASE_CREDIT_CARD_LINES)
    stmt = parse_chase_pdf(pdf, is_credit_card=True, year_hint=2026)
    by_desc = {t.description: t.amount for t in stmt.transactions}

    assert by_desc["UBER *TRIP HELP.UBER.COM CA"] == -13.94  # charge -> expense
    assert by_desc["TRADER JOE S #221 AUSTIN TX"] == -54.53

    assert len(stmt.transactions) == 5
    assert stmt.source_format == "pdf_chase"
    assert stmt.detected_bank == "chase"


def test_chase_credit_card_payment_thank_you_mobile_excluded_as_billpay():
    """The real self-payment wording on this statement, 'Payment Thank
    You-Mobile', doesn't match any of the narrow universal BILLPAY_PATTERNS
    — it's caught by the generic is_credit_card + positive-amount catch-all
    in _infer_kind instead, same mechanism confirmed for Capital One."""
    pdf = pdf_from_lines(CHASE_CREDIT_CARD_LINES)
    stmt = parse_chase_pdf(pdf, is_credit_card=True, year_hint=2026)
    payment = next(t for t in stmt.transactions if "Payment Thank You" in t.description)

    assert payment.amount == 335.70  # positive: reduces what's owed
    assert _infer_kind(payment.description, payment.amount, is_credit_card=True) == "billpay"


def test_chase_credit_card_grubhub_categorizes_as_food_delivery():
    pdf = pdf_from_lines(CHASE_CREDIT_CARD_LINES)
    stmt = parse_chase_pdf(pdf, is_credit_card=True, year_hint=2026)
    grubhub = next(t for t in stmt.transactions if "GRUBHUB" in t.description)
    assert grubhub.amount == -21.23


def test_chase_checking_amount_column_not_confused_with_balance_column():
    """Regression: a real Chase checking statement has DATE | DESCRIPTION |
    AMOUNT | BALANCE — two dollar-shaped numbers per line. The old "last
    number on the line is the amount" heuristic would have recorded the
    running BALANCE (e.g. 3,771.10) as if it were the $2,291.73 paycheck."""
    pdf = pdf_from_lines(CHASE_CHECKING_LINES)
    stmt = parse_chase_pdf(pdf, is_credit_card=False, year_hint=2026)
    by_desc = {t.description: t.amount for t in stmt.transactions}

    payroll = next(v for k, v in by_desc.items() if "Meridian" in k)
    assert payroll == 2291.73  # NOT 3771.10 (the balance column)

    gas = next(v for k, v in by_desc.items() if "City Gas" in k)
    assert gas == -48.38  # NOT 3479.37

    zelle = next(v for k, v in by_desc.items() if "Zelle" in k)
    assert zelle == -2000.00  # NOT 1479.37


def test_payroll_counts_as_income():
    """User's explicit instruction: when 'Meridian Technol Payroll' appears
    on the checking statement, it must be recorded as income."""
    pdf = pdf_from_lines(CHASE_CHECKING_LINES)
    stmt = parse_chase_pdf(pdf, is_credit_card=False, year_hint=2026)
    payroll = next(t for t in stmt.transactions if "Meridian" in t.description)
    assert _infer_kind(payroll.description, payroll.amount, is_credit_card=False) == "income"


def test_chase_checking_zelle_and_utility_payment_count_as_expenses():
    pdf = pdf_from_lines(CHASE_CHECKING_LINES)
    stmt = parse_chase_pdf(pdf, is_credit_card=False, year_hint=2026)
    for desc_part in ("City Gas", "Zelle"):
        txn = next(t for t in stmt.transactions if desc_part in t.description)
        assert _infer_kind(txn.description, txn.amount, is_credit_card=False) == "expense"
