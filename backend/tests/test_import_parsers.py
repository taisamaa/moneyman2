"""Import parsers: bank statement (OFX/QFX + CSV) and Fidelity investment
exports (Positions CSV + NetBenefits PDF text). These are pure functions —
no DB, no network — so they're tested directly rather than through the API.
"""

from datetime import date

from services.import_service import _parse_csv, _parse_ofx, _detect_format, _parse_loose_date, _to_float
from services.investment_import_service import parse_fidelity_csv, parse_positions_from_text


# ---------------------------------------------------------------------------
# _to_float: money-string tolerance (real statements mark negatives several
# different ways, not just a leading minus)
# ---------------------------------------------------------------------------

def test_to_float_handles_leading_minus():
    assert _to_float("-42.50") == -42.50


def test_to_float_handles_parentheses():
    assert _to_float("($42.50)") == -42.50


def test_to_float_handles_trailing_minus_accounting_style():
    assert _to_float("150.00-") == -150.00


def test_to_float_handles_trailing_cr_suffix():
    """Credit-card statements often mark a payment/credit with a trailing
    'CR' instead of a sign — previously this silently parsed as positive."""
    assert _to_float("$150.00 CR") == -150.00
    assert _to_float("150.00CR") == -150.00


def test_to_float_dollar_and_commas_still_positive_by_default():
    assert _to_float("$1,234.56") == 1234.56


# ---------------------------------------------------------------------------
# Bank statement: OFX/QFX
# ---------------------------------------------------------------------------

def test_parse_ofx_balance_and_transactions():
    raw = """OFXHEADER:100
DATA:OFXSGML
VERSION:102

<OFX><BANKMSGSRSV1><STMTTRNRS><STMTRS>
<BANKACCTFROM><ACCTID>1234<ACCTTYPE>CHECKING</BANKACCTFROM>
<BANKTRANLIST>
<STMTTRN><TRNTYPE>DEBIT<DTPOSTED>20260115<TRNAMT>-42.50<NAME>Grocery Store<FITID>1
<STMTTRN><TRNTYPE>CREDIT<DTPOSTED>20260116<TRNAMT>1000.00<NAME>Payroll<FITID>2
</BANKTRANLIST>
<LEDGERBAL><BALAMT>957.50<DTASOF>20260116</LEDGERBAL>
</STMTRS></STMTTRNRS></BANKMSGSRSV1></OFX>"""
    stmt = _parse_ofx(raw)
    assert stmt.balance == 957.50
    assert stmt.balance_date == date(2026, 1, 16)
    assert len(stmt.transactions) == 2
    assert stmt.transactions[0]["amount"] == -42.50
    assert stmt.transactions[0]["description"] == "Grocery Store"
    assert stmt.transactions[1]["amount"] == 1000.00


def test_parse_ofx_investment_statement_flags_cash_only():
    raw = """<OFX><INVSTMTMSGSRSV1><INVSTMTTRNRS><INVSTMTRS>
<AVAILCASH>250.00
</INVSTMTRS></INVSTMTTRNRS></INVSTMTMSGSRSV1></OFX>"""
    stmt = _parse_ofx(raw)
    assert stmt.balance == 250.00
    assert any("investment statement" in w for w in stmt.warnings)


def test_detect_format_ofx_vs_csv():
    assert _detect_format("statement.ofx", "") == "ofx"
    assert _detect_format("statement.csv", "") == "csv"
    assert _detect_format(None, "OFXHEADER:100\n<OFX>") == "ofx"
    assert _detect_format(None, "Date,Amount,Description\n1/1/26,10,Coffee") == "csv"
    assert _detect_format(None, "not a statement at all") is None


# ---------------------------------------------------------------------------
# Bank statement: CSV
# ---------------------------------------------------------------------------

def test_parse_csv_amount_column_and_balance():
    raw = (
        "Date,Description,Amount,Balance\n"
        "01/15/2026,Coffee Shop,-5.25,994.75\n"
        "01/16/2026,Payroll,1000.00,1994.75\n"
    )
    stmt = _parse_csv(raw)
    assert stmt.balance == 1994.75
    assert stmt.balance_date == date(2026, 1, 16)
    assert len(stmt.transactions) == 2
    assert stmt.transactions[0]["amount"] == -5.25
    assert stmt.transactions[0]["date"] == date(2026, 1, 15)


def test_parse_csv_debit_credit_columns():
    raw = (
        "Date,Description,Debit,Credit,Balance\n"
        "01/15/2026,Rent,1200.00,,300.00\n"
        "01/16/2026,Deposit,,500.00,800.00\n"
    )
    stmt = _parse_csv(raw)
    assert stmt.transactions[0]["amount"] == -1200.00
    assert stmt.transactions[1]["amount"] == 500.00
    assert stmt.balance == 800.00


def test_parse_csv_no_balance_column_warns_but_still_parses_transactions():
    raw = "Date,Description,Amount\n01/15/2026,Coffee,-5.25\n"
    stmt = _parse_csv(raw)
    assert stmt.balance is None
    assert any("No balance column" in w for w in stmt.warnings)
    assert len(stmt.transactions) == 1


def test_parse_loose_date_full_month_name():
    """Regression: NetBenefits statement dates like 'June 30, 2026' weren't
    parsed until '%B %d, %Y' / '%B %d %Y' were added."""
    assert _parse_loose_date("June 30, 2026") == date(2026, 6, 30)
    assert _parse_loose_date("June 30 2026") == date(2026, 6, 30)
    assert _parse_loose_date("06/30/2026") == date(2026, 6, 30)


# ---------------------------------------------------------------------------
# Fidelity Positions CSV (brokerage/Roth)
# ---------------------------------------------------------------------------

def test_parse_fidelity_csv_finds_header_amid_preamble_and_skips_junk_rows():
    raw = (
        "Individual - X12345678\n"
        "\"Date downloaded 01/15/2026 3:00 PM ET\"\n"
        "\n"
        "\"Symbol\",\"Description\",\"Quantity\",\"Last Price\",\"Current Value\","
        "\"Cost Basis\",\"Cost Basis Per Share\"\n"
        "\"AAPL\",\"APPLE INC\",\"10\",\"$200.00\",\"$2,000.00\",\"$1,000.00\",\"$100.00\"\n"
        "\"VTI\",\"VANGUARD TOTAL STOCK\",\"5\",\"$300.00\",\"$1,500.00\",\"$1,250.00\",\"$250.00\"\n"
        "\"Pending Activity\",\"\",\"\",\"\",\"\",\"\",\"\"\n"
        "\"Account Total\",\"\",\"\",\"\",\"$3,500.00\",\"\",\"\"\n"
        "\"Disclaimer: prices delayed 20 minutes.\"\n"
    )
    portfolio = parse_fidelity_csv(raw)
    tickers = {p.ticker: p for p in portfolio.positions}
    assert set(tickers) == {"AAPL", "VTI"}
    assert tickers["AAPL"].shares == 10.0
    assert tickers["AAPL"].cost_basis_per_share == 100.0
    assert tickers["AAPL"].current_price == 200.0
    assert tickers["VTI"].cost_basis_total == 1250.0


def test_parse_fidelity_csv_derives_cbps_from_total_when_missing():
    raw = (
        "\"Symbol\",\"Quantity\",\"Cost Basis\"\n"
        "\"NVDA\",\"4\",\"$800.00\"\n"
    )
    portfolio = parse_fidelity_csv(raw)
    assert portfolio.positions[0].cost_basis_per_share == 200.0  # 800/4


def test_parse_fidelity_csv_no_header_found():
    portfolio = parse_fidelity_csv("just,some,random,csv\n1,2,3,4\n")
    assert portfolio.positions == []
    assert any("header" in w.lower() for w in portfolio.warnings)


# ---------------------------------------------------------------------------
# NetBenefits 401k PDF text (post-extraction)
# ---------------------------------------------------------------------------

def test_parse_positions_from_text_ticker_in_parens_and_statement_date():
    text = (
        "Account Summary\n"
        "Statement Period Ending: June 30, 2026\n"
        "Holdings\n"
        "Fund Name Shares Price Value\n"
        "Vanguard 500 Index Fund (VFIAX) 123.456 $450.00 $55,555.20\n"
    )
    portfolio = parse_positions_from_text(text)
    assert portfolio.statement_date == date(2026, 6, 30)
    assert len(portfolio.positions) == 1
    pos = portfolio.positions[0]
    assert pos.ticker == "VFIAX"
    assert pos.name == "Vanguard 500 Index Fund"
    assert pos.shares == 123.456
    assert pos.current_price == 450.00
    assert pos.market_value == 55555.20
    assert pos.acquired_on == date(2026, 6, 30)


def test_parse_positions_from_text_no_ticker_gets_slug():
    text = "Fidelity Freedom 2050 Fund 50.000 $20.00 $1,000.00\n"
    portfolio = parse_positions_from_text(text)
    assert len(portfolio.positions) == 1
    # slug = first letter of each alnum "word": Fidelity, Freedom, 2050, Fund
    assert portfolio.positions[0].ticker == "FF2F"


def test_parse_positions_from_text_skips_summary_lines():
    text = (
        "Beginning Balance 10,000.00\n"
        "Ending Balance 12,000.00\n"
        "Total Vested Balance 12,000.00\n"
        "Real Fund Name 10.000 $100.00 $1,000.00\n"
    )
    portfolio = parse_positions_from_text(text)
    assert len(portfolio.positions) == 1
    assert portfolio.positions[0].name == "Real Fund Name"


def test_parse_positions_from_text_empty_warns():
    portfolio = parse_positions_from_text("nothing useful here\n")
    assert portfolio.positions == []
    assert "No fund holdings" in portfolio.warnings[0]
