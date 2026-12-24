"""The generic (any-bank) fallback parser, and _infer_kind's credit-card
"payment" detection — kept bank-agnostic here since none of it is specific
to Chase or Capital One.
"""

from pdf_helpers import pdf_from_lines

from services import statement_parsers
from services.expense_import_service import _infer_kind
from services.statement_parsers.generic import parse_generic_bank_pdf


def test_generic_parser_handles_an_unrecognized_bank():
    lines = [
        "Random Community Bank",
        "07/04/26   LOCAL DINER                    -22.10",
        "07/09/26   PAYCHECK DIRECT DEPOSIT         1500.00",
    ]
    pdf = pdf_from_lines(lines)
    assert statement_parsers.detect_bank("\n".join(lines)) is None
    stmt = parse_generic_bank_pdf(pdf, is_credit_card=False, year_hint=2026)
    assert len(stmt.transactions) == 2


def test_payment_worded_credit_card_credit_excluded_regardless_of_issuer():
    """A line whose description literally says "payment"/"pymt"/"pmt" is
    always a self-payment on a credit card's own statement, regardless of
    which issuer's exact phrasing it is — this is what lets a brand-new
    bank's self-payment wording be excluded correctly without needing to be
    enumerated by name."""
    assert _infer_kind("CUSTOMER PAYMENT RECEIVED", 150.0, is_credit_card=True) == "billpay"
    assert _infer_kind("MOBILE PMT SOMETHING WEIRD", 60.0, is_credit_card=True) == "billpay"


def test_unmatched_credit_card_credit_counts_as_credit_not_hidden_or_income():
    """Regression: an earlier version defaulted ANY unmatched credit-card
    credit to "billpay", which silently hid real credits (a real user's
    Amazon Marketplace and IKEA statement credits) that were never asked to
    be excluded — only explicit self-payment wording is. A credit with no
    payment-ish wording at all must count as its own "credit" kind — real
    money, but not "income" in the paycheck/earnings sense (user's explicit
    ask: don't lump a card credit in with real income)."""
    assert _infer_kind("SOME UNRECOGNIZED CREDIT LINE", 12.0, is_credit_card=True) == "credit"
    assert _infer_kind("AMAZON MKTPLACE PMTS Amzn.com/bill WA", 14.0, is_credit_card=True) == "credit"
    assert _infer_kind("IKEA 493907022 888-434-4532 MD", 176.67, is_credit_card=True) == "credit"


def test_credit_card_payment_detection_does_not_apply_to_checking():
    """The "payment" keyword rule is credit-card-only — on checking, a
    "payment" line is very likely a real outgoing bill (e.g. a Comcast
    online payment) and must stay a normal expense/income by sign alone.
    Checking deposits are always real "income", never "credit" — that
    distinction only exists for credit-card statements."""
    assert _infer_kind("CUSTOMER PAYMENT RECEIVED", 150.0, is_credit_card=False) == "income"
    assert _infer_kind("COMCAST ONLINE PAYMENT", -89.00, is_credit_card=False) == "expense"
