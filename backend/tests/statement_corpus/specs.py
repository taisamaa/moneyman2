"""The layout families the corpus covers. Each is the *shape* of a real bank's statement, under a made-up name."""

from datetime import date

from .generator import Spec

H = "l"
R = "r"


def _period_slash(a: date, b: date) -> str:
    return f"Statement Period: {a:%m/%d/%Y} - {b:%m/%d/%Y}"


SPECS = {
    # one signed amount column, running balance, MM/DD with no year
    "signed_running_bank": Spec(
        name="signed_running_bank", kind="bank", date_fmt="%m/%d",
        cols=[("date", 40, 80), ("desc", 90, 330), ("amount", 330, 430), ("balance", 430, 530)],
        headers=[("DATE", 40, H), ("DESCRIPTION", 90, H), ("AMOUNT", 430, R), ("BALANCE", 530, R)],
        money="plain", balance="running", summary="bank", sections={"all": "TRANSACTION DETAIL"},
    ),
    # a card: one date, "$ Amount", credits negative inside "PAYMENTS AND OTHER CREDITS", purchases positive
    "single_date_card": Spec(
        name="single_date_card", kind="card", date_fmt="%m/%d",
        cols=[("date", 40, 80), ("desc", 90, 400), ("amount", 400, 540)],
        headers=[("Date of Transaction", 40, H), ("Merchant Name or Transaction Description", 90, H), ("$ Amount", 540, R)],
        money="plain", sectioned=True, summary="card",
        sections={"in": "PAYMENTS AND OTHER CREDITS", "out": "PURCHASE"},
        period=lambda a, b: f"Opening/Closing Date {a:%m/%d/%y} - {b:%m/%d/%y}",
    ),
    # deposits and withdrawals in their own sections, withdrawals printed negative
    "sectioned_signed_bank": Spec(
        name="sectioned_signed_bank", kind="bank", date_fmt="%m/%d/%y",
        cols=[("date", 40, 90), ("desc", 100, 400), ("amount", 400, 540)],
        headers=[("Date", 40, H), ("Description", 100, H), ("Amount", 540, R)],
        money="plain", sectioned=True, debit_section_neg=True, summary="bank",
        sections={"in": "Deposits and other credits", "out": "Withdrawals and other debits"},
        period=lambda a, b: f"for {a:%B %d, %Y} to {b:%B %d, %Y}",
    ),
    # a card with posting date, transaction date, reference and account numbers
    "two_date_ref_card": Spec(
        name="two_date_ref_card", kind="card", date_fmt="%m/%d",
        cols=[("post", 40, 100), ("date", 110, 190), ("desc", 200, 350), ("ref", 360, 440), ("amount", 440, 560)],
        headers=[("Posting Date", 40, H), ("Transaction Date", 110, H), ("Description", 200, H), ("Reference Number", 360, H), ("Amount", 560, R)],
        money="plain", sectioned=True, ref_col=True, summary="card", wrap_at=30,
        sections={"in": "Payments and Other Credits", "out": "Purchases and Adjustments"},
        period=lambda a, b: f"for {a:%B %d, %Y} to {b:%B %d, %Y}",
    ),
    # separate Deposits and Withdrawals columns, balance only at the end of each day
    "debit_credit_columns_bank": Spec(
        name="debit_credit_columns_bank", kind="bank", date_fmt="%m/%d",
        cols=[("date", 40, 80), ("desc", 90, 300), ("credit", 300, 390), ("debit", 390, 470), ("balance", 470, 560)],
        headers=[("Date", 40, H), ("Description", 90, H), ("Deposits/Credits", 390, R), ("Withdrawals/Debits", 470, R), ("Ending daily balance", 560, R)],
        money="plain", balance="day", summary="wf", sections={"all": "Transaction history"},
        period=_period_slash,
    ),
    # month-name dates ("Dec 12"), transaction and post date, dollar signs, credits as -$
    "monthname_card": Spec(
        name="monthname_card", kind="card", date_fmt="%b %d",
        cols=[("date", 40, 80), ("post", 90, 130), ("desc", 140, 420), ("amount", 440, 560)],
        headers=[("Trans. Date", 40, H), ("Post Date", 90, H), ("Description", 140, H), ("Amount", 560, R)],
        money="dollar", sectioned=True, summary="card",
        sections={"in": "Payments, Credits and Adjustments", "out": "Standard Purchases"},
        period=lambda a, b: f"Billing Period: {a:%b %d} - {b:%b %d, %Y}",
    ),
    # a card where credits are marked "CR" after the amount and there is no minus anywhere
    "cr_suffix_card": Spec(
        name="cr_suffix_card", kind="card", date_fmt="%m/%d/%y",
        cols=[("date", 40, 95), ("desc", 105, 400), ("amount", 440, 560)],
        headers=[("Date", 40, H), ("Description", 105, H), ("Amount", 560, R)],
        money="cr", summary="card", sections={"all": "Account activity"},
        period=lambda a, b: f"Closing Date {b:%m/%d/%Y}   Statement Period {a:%m/%d/%Y} - {b:%m/%d/%Y}",
    ),
    # withdrawals printed with a trailing minus ("15.00-"), a reference column, three kinds of sections
    "trailing_minus_bank": Spec(
        name="trailing_minus_bank", kind="bank", date_fmt="%b %d",
        cols=[("date", 40, 80), ("desc", 90, 330), ("ref", 340, 390), ("amount", 440, 560)],
        headers=[("Date", 40, H), ("Description / Payee", 90, H), ("Ref Number", 340, H), ("Amount", 560, R)],
        money="trailing", sectioned=True, ref_col=True, debit_section_neg=True, summary="bank",
        sections={"in": "Other Deposits", "out": "Other Withdrawals"},
        period=lambda a, b: f"{a:%b %d, %Y} through {b:%b %d, %Y}",
    ),
    # an Apple-style card with a cash-back column between the description and the amount
    "cashback_column_card": Spec(
        name="cashback_column_card", kind="card", date_fmt="%m/%d/%Y",
        cols=[("date", 40, 100), ("desc", 110, 330), ("skip", 340, 420), ("amount", 440, 560)],
        headers=[("Date", 40, H), ("Description", 110, H), ("Daily Cash", 420, R), ("Amount", 560, R)],
        money="dollar", sectioned=True, summary="card",
        sections={"in": "Payments", "out": "Transactions"},
        period=lambda a, b: f"{a:%B %d, %Y} - {b:%B %d, %Y}",
    ),
    # dd-mm-yyyy with dashes and separate money-out / money-in columns
    "dash_dates_columns_bank": Spec(
        name="dash_dates_columns_bank", kind="bank", date_fmt="%m-%d-%Y",
        cols=[("date", 40, 110), ("desc", 120, 300), ("debit", 300, 400), ("credit", 400, 480), ("balance", 480, 560)],
        headers=[("Date", 40, H), ("Transaction Detail", 120, H), ("Withdrawals", 400, R), ("Deposits", 480, R), ("Balance", 560, R)],
        money="plain", balance="running", summary="bank", sections={"all": "Account activity"},
        period=_period_slash,
    ),
    # day/month/year, day above twelve somewhere in the statement
    "day_first_bank": Spec(
        name="day_first_bank", kind="bank", date_fmt="%d/%m/%Y",
        cols=[("date", 40, 110), ("desc", 120, 330), ("debit", 330, 420), ("credit", 420, 490), ("balance", 490, 565)],
        headers=[("Date", 40, H), ("Details", 120, H), ("Paid out", 420, R), ("Paid in", 490, R), ("Balance", 565, R)],
        money="plain", balance="running", summary="bank", sections={"all": "Your transactions"},
        period=lambda a, b: f"Statement period {a:%d/%m/%Y} to {b:%d/%m/%Y}",
    ),
    # decimal commas and dots for thousands
    "decimal_comma_bank": Spec(
        name="decimal_comma_bank", kind="bank", date_fmt="%d.%m.%Y",
        cols=[("date", 40, 110), ("desc", 120, 340), ("amount", 340, 450), ("balance", 450, 560)],
        headers=[("Date", 40, H), ("Description", 120, H), ("Amount", 450, R), ("Balance", 560, R)],
        money="eu", balance="running", summary="bank", sections={"all": "Transactions"},
        period=lambda a, b: f"Statement period {a:%d.%m.%Y} - {b:%d.%m.%Y}",
    ),
    # the first line of each row has the date and half the description; the amount is on the last line
    "amount_on_last_line_bank": Spec(
        name="amount_on_last_line_bank", kind="bank", date_fmt="%m/%d",
        cols=[("date", 40, 80), ("desc", 90, 400), ("amount", 400, 540)],
        headers=[("Date", 40, H), ("Description", 90, H), ("Amount", 540, R)],
        money="dollar", sectioned=True, amount_on_second_line=True, wrap_at=26, summary="wf",
        sections={"in": "Deposits and interest", "out": "Other withdrawals"},
        period=lambda a, b: f"Statement Date: {b:%B %d, %Y}   Activity from {a:%m/%d} to {b:%m/%d}",
    ),
    # a two-line column header ("Transaction" over "Date", "Post" over "Date")
    "two_line_header_card": Spec(
        name="two_line_header_card", kind="card", date_fmt="%m/%d",
        cols=[("date", 40, 80), ("post", 90, 130), ("desc", 140, 420), ("amount", 440, 560)],
        headers=[("Transaction", 40, H), ("Post", 90, H)],
        header2=[("Date", 40, H), ("Date", 90, H), ("Description", 140, H), ("Amount", 560, R)],
        money="plain", sectioned=True, summary="card",
        sections={"in": "PAYMENTS AND OTHER CREDITS", "out": "PURCHASES"},
        period=lambda a, b: f"Statement Date: {b:%m/%d/%y}   Opening/Closing Date {a:%m/%d/%y} - {b:%m/%d/%y}",
    ),
    # Amex-style: dates with a star, dollar amounts, credits as -$
    "starred_dates_card": Spec(
        name="starred_dates_card", kind="card", date_fmt="%m/%d/%y",
        cols=[("date", 40, 100), ("desc", 110, 420), ("amount", 440, 560)],
        headers=[("Date", 40, H), ("Description", 110, H), ("Amount", 560, R)],
        money="dollar", sectioned=True, star=True, summary="card",
        sections={"in": "Payments and Credits", "out": "New Charges"},
        period=lambda a, b: f"Closing Date {b:%m/%d/%y}   Billing Period {a:%b %d} - {b:%b %d, %Y}",
    ),
}
