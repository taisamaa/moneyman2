"""Capital One statement parsing, isolated from every other bank.

Several of these are regressions from real user statements, not invented
data — see each docstring for provenance.
"""

from pdf_helpers import pdf_from_lines

from services import statement_parsers
from services.expense_import_service import _infer_kind
from services.statement_parsers.capital_one import parse_capital_one_pdf

CAPITAL_ONE_CREDIT_CARD_LINES = [
    "Capital One Quicksilver",
    "Account Summary",
    "Minimum Payment Due: $25.00   New Balance: $410.55",
    "Trans Date   Description                    Amount",
    "07/02/26   TRADER JOE S #113                61.20",
    "07/06/26   SHELL OIL 57443210               38.00",
    "07/18/26   CAPITAL ONE AUTOPAY PYMT         -150.00",
]

CAPITAL_ONE_CHECKING_LINES = [
    "Capital One 360 Checking",
    "Transaction Summary",
    "07/01/26   PAYROLL DIRECT DEP               3150.00",
    "07/06/26   TRADER JOE S #113                -61.20",
    "07/20/26   CAPITAL ONE AUTOPAY PYMT         -150.00",
]

# Real Capital One credit-card statements commonly use month-abbreviation
# Trans/Post Date columns (no year on the line) and mark payments/credits
# with a trailing CR instead of a leading minus — this is what actually
# broke the original numeric-only date regex + leading-minus-only sign
# detection when a user tried a real statement.
CAPITAL_ONE_CREDIT_CARD_MONTHNAME_LINES = [
    "Capital One Quicksilver",
    "Account Summary",
    "Minimum Payment Due: $25.00   New Balance: $410.55",
    "Trans Date   Post Date   Description              Amount",
    "Jul 2   Jul 3   TRADER JOE S #113                $61.20",
    "Jul 6   Jul 7   SHELL OIL 57443210                $38.00",
    "Jul 18   Jul 19   CAPITAL ONE AUTOPAY PYMT        $150.00 CR",
]


def test_capital_one_credit_card_pdf_flips_sign_and_detects_bank():
    pdf = pdf_from_lines(CAPITAL_ONE_CREDIT_CARD_LINES)
    text = "\n".join(CAPITAL_ONE_CREDIT_CARD_LINES)
    assert statement_parsers.detect_bank(text) == "capital_one"

    stmt = parse_capital_one_pdf(pdf, is_credit_card=True, year_hint=2026)
    by_desc = {t.description: t.amount for t in stmt.transactions}
    shell = next(v for k, v in by_desc.items() if "SHELL" in k)
    assert shell == -38.00

    autopay = next((k, v) for k, v in by_desc.items() if "AUTOPAY" in k)
    assert _infer_kind(autopay[0], autopay[1]) == "billpay"


def test_capital_one_credit_card_month_name_dates_and_cr_suffix_parse():
    """Regression: a real user's Capital One import came back with zero rows
    parsed. Root cause was month-abbreviation dates (no numeric slashes) and
    a trailing 'CR' credit marker instead of a leading minus."""
    pdf = pdf_from_lines(CAPITAL_ONE_CREDIT_CARD_MONTHNAME_LINES)
    stmt = parse_capital_one_pdf(pdf, is_credit_card=True, year_hint=2026)
    assert len(stmt.transactions) == 3

    by_desc = {t.description: t.amount for t in stmt.transactions}
    shell = next(v for k, v in by_desc.items() if "SHELL" in k)
    assert shell == -38.00  # charge -> expense (negative)

    autopay = next((k, v) for k, v in by_desc.items() if "AUTOPAY" in k)
    assert _infer_kind(autopay[0], autopay[1]) == "billpay"

    trader_joes = next(t for t in stmt.transactions if "TRADER JOE" in t.description)
    assert trader_joes.date.month == 7 and trader_joes.date.day == 2 and trader_joes.date.year == 2026


def test_capital_one_checking_pdf_excludes_card_payment_as_billpay():
    pdf = pdf_from_lines(CAPITAL_ONE_CHECKING_LINES)
    stmt = parse_capital_one_pdf(pdf, is_credit_card=False, year_hint=2026)
    kinds = {t.description: _infer_kind(t.description, t.amount) for t in stmt.transactions}

    payroll = next(k for k in kinds if "PAYROLL" in k)
    assert kinds[payroll] == "income"
    card_payment = next(k for k in kinds if "AUTOPAY" in k)
    assert kinds[card_payment] == "billpay"


def test_real_capital_one_statement_shape_parses_and_excludes_all_credits():
    """Regression, from an actual Capital One statement screenshot: amounts
    print with a SPACE between the leading minus and the dollar sign
    ("- $14.00", "- $5,117.85") — easy to lose if the amount regex requires
    the minus immediately before "$". Credits (negative in the raw
    statement) must end up positive in our convention (reduces what's
    owed) and excluded from spend regardless of their exact wording —
    "CAPITAL ONE MOBILE PYMT" (self-payment — the only one the user actually
    asked to have excluded) vs. "AMAZON MKTPLACE PMTS ..." and an IKEA line
    (both under the statement's own "Payments, Credits and Adjustments"
    section, but real marketplace credits/refunds, not self-payments — must
    count as income, not silently disappear) — while an ordinary charge
    stays a normal expense."""
    lines = [
        "JORDAN SAMPLE #1234: Payments, Credits and Adjustments",
        "Trans Date   Post Date   Description                          Amount",
        "Jun 14   Jun 15   AMAZON MKTPLACE PMTS Amzn.com/bill WA        - $14.00",
        "Jun 14   Jun 15   IKEA 493907022 888-434-4532 MD               - $176.67",
        "Jun 24   Jun 24   CAPITAL ONE MOBILE PYMT                      - $5,117.85",
        "JORDAN SAMPLE #1234: Transactions",
        "Trans Date   Post Date   Description                          Amount",
        "Jun 10   Jun 12   ABIA AIRPORT PARKING AUSTIN TX            $15.00",
    ]
    pdf = pdf_from_lines(lines)
    stmt = parse_capital_one_pdf(pdf, is_credit_card=True, year_hint=2026)
    by_desc = {t.description: t.amount for t in stmt.transactions}

    assert by_desc["AMAZON MKTPLACE PMTS Amzn.com/bill WA"] == 14.00
    assert by_desc["IKEA 493907022 888-434-4532 MD"] == 176.67
    assert by_desc["CAPITAL ONE MOBILE PYMT"] == 5117.85
    assert by_desc["ABIA AIRPORT PARKING AUSTIN TX"] == -15.00  # ordinary charge

    assert _infer_kind("AMAZON MKTPLACE PMTS Amzn.com/bill WA", 14.00, is_credit_card=True) == "credit"
    assert _infer_kind("IKEA 493907022 888-434-4532 MD", 176.67, is_credit_card=True) == "credit"
    assert _infer_kind("CAPITAL ONE MOBILE PYMT", 5117.85, is_credit_card=True) == "billpay"


def test_real_capital_one_section_header_is_not_parsed_as_a_transaction():
    """Regression, from the app's actual preview output on a real import:
    "JORDAN SAMPLE #1234: Payments, C..." showed up as a fake +$14.00
    transaction — that's the statement's own section header line, which
    happened to have a nearby date + amount glued onto it during text
    extraction. Generic on the "#<digits>: <section word>" shape, not tied
    to any specific cardholder name."""
    lines = [
        "Jun 24, 2026   JORDAN SAMPLE #1234: Payments, Credits and Adjustments   $14.00",
        "Jun 24, 2026   JORDAN SAMPLE #1234: Transactions   $14.00",
        "Jun 22   SHELL OIL 57443210   $38.00",
    ]
    pdf = pdf_from_lines(lines)
    stmt = parse_capital_one_pdf(pdf, is_credit_card=True, year_hint=2026)
    descriptions = [t.description for t in stmt.transactions]

    assert not any("SAMPLE" in d for d in descriptions)
    assert len(stmt.transactions) == 1
    assert "SHELL" in descriptions[0]


def test_bank_detection_works_when_capital_one_is_only_a_logo_not_text():
    """Regression, from a real statement header screenshot: "Capital One" is
    rendered as a LOGO IMAGE on page 1 — it is never extractable as plain
    text there. The only real text near it is the card product name
    ("VENTURE X") and generic framing ("Payment Information", "Account
    Summary", "Page 1 of 7") — none of which contain the substring "capital
    one" at all. Detection must still succeed via the product-name
    fallback."""
    header_only_text = (
        "VENTURE X\n"
        "Page 1 of 7\n"
        "Venture X Card | Visa Infinite ending in 1234\n"
        "May 13, 2026 - Jun 11, 2026 | 30 days in Billing Cycle\n"
        "Payment Information\n"
        "Account Summary\n"
    )
    assert "capital one" not in header_only_text.lower()
    assert statement_parsers.detect_bank(header_only_text) == "capital_one"


def test_real_capital_one_statement_uses_trans_date_not_post_date():
    lines = [
        "Trans Date   Post Date   Description                          Amount",
        "Jun 10   Jun 12   ABIA AIRPORT PARKING AUSTIN TX            $15.00",
    ]
    pdf = pdf_from_lines(lines)
    stmt = parse_capital_one_pdf(pdf, is_credit_card=True, year_hint=2026)
    txn = next(t for t in stmt.transactions if "PARKING" in t.description)
    assert (txn.date.month, txn.date.day) == (6, 10)  # Trans Date, not Jun 12 (Post Date)
