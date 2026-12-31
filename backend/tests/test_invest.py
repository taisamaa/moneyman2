"""The Invest tab (v0.14.0): Savings groups and tags, Retirement growth, and transfers between the member's own accounts (checking to a
brokerage, bank to bank). Rows are built directly (the way a Plaid sync leaves them) so the tests do not depend on any bank's wording."""
from datetime import date, datetime

import pytest

from core import clock
from core.database import SessionLocal
from ledger_helpers import ledger_of, user_in_new_ledger
from models.account import AccountModel
from models.balance_history import BalanceHistoryModel
from models.holding import HoldingModel
from models.investment_lot import InvestmentLotModel
from models.investment_transaction import InvestmentTransactionModel
from models.transaction import TransactionModel


@pytest.fixture(autouse=True)
def _today(monkeypatch):
    monkeypatch.setattr(clock, "today", lambda: date(2026, 12, 3))


@pytest.fixture
def db():
    s = SessionLocal()
    try:
        yield s
    finally:
        s.close()


def _uid(client):
    return client.get("/api/auth/me").json()["id"]


def _acct(db, client, name, type_, balance=0.0, *, investment=False, carved=False, plaid=True):
    uid = _uid(client)
    a = AccountModel(user_id=uid, ledger_id=ledger_of(uid), name=name, type=type_, balance=balance, is_investment=investment, lot_driven=investment,
                     plaid_account_id=f"pa-{name}" if plaid and investment else None)
    if carved:  # what a Plaid sync makes for a brokerage's cash sweep: an HYSA-type account whose Plaid id ends in ":cash"
        a.plaid_account_id = f"pa-{name}:cash"
    db.add(a)
    db.commit()
    db.refresh(a)
    return a


def _holding(db, account, ticker, name, price, shares=1.0, security_type=None):
    h = HoldingModel(user_id=account.user_id, account_id=account.id, ticker=ticker, name=name, manual_price=price, security_type=security_type,
                     manual_price_at=datetime(2026, 12, 1))
    db.add(h)
    db.flush()
    db.add(InvestmentLotModel(user_id=account.user_id, holding_id=h.id, shares=shares, price_per_share=price, source="plaid_no_basis"))
    db.commit()
    db.refresh(h)
    return h


def _itxn(db, account, day, type_, subtype, amount, ticker=None, name="row", quantity=None, price=None):
    r = InvestmentTransactionModel(user_id=account.user_id, account_id=account.id, plaid_transaction_id=f"t-{account.id}-{day}-{type_}-{subtype}-{amount}-{ticker}-{name}",
                                   date=day, name=name, type=type_, subtype=subtype, ticker=ticker, amount=amount, quantity=quantity, price=price)
    db.add(r)
    db.commit()
    db.refresh(r)
    return r


def _btxn(client, acct_id, day, amount, desc="Transfer", kind=None):
    r = client.post("/api/expenses/transactions", json={"account_id": acct_id, "date": day, "amount": amount, "description": desc,
                                                       "kind": kind or ("expense" if amount < 0 else "income")})
    assert r.status_code == 201, r.text
    return r.json()["id"]


def _savings(client):
    r = client.get("/api/invest/savings")
    assert r.status_code == 200, r.text
    return r.json()


def _by_key(s, key):
    return next(i for g in ("cash", "invest") for i in s[g]["items"] if i["key"] == key)


# ── Savings: groups and tags ─────────────────────────────────────────────────

def test_a_cash_sweep_account_defaults_to_hysa_and_cash_and_a_stock_to_investments(client, db):
    fid = _acct(db, client, "Fidelity Stocks", "Stocks", 1000, investment=True)
    _acct(db, client, "Fidelity cash", "HYSA", 500, carved=True)
    _holding(db, fid, "VTI", "Vanguard Total Market", 250.0, 4, "etf")
    s = _savings(client)
    assert [i["name"] for i in s["cash"]["items"]] == ["Fidelity cash"] and s["cash"]["total"] == 500
    assert s["cash"]["items"][0]["kind"] == "Money market fund"
    assert [i["ticker"] for i in s["invest"]["items"]] == ["VTI"] and s["invest"]["total"] == 1000
    assert s["total"] == 1500


def test_a_plain_hysa_account_counts_as_cash_and_a_checking_account_does_not(client, db):
    _acct(db, client, "Ally HYSA", "HYSA", 8000)
    _acct(db, client, "Chase Checking", "Checking", 2500)
    s = _savings(client)
    assert [(i["name"], i["kind"]) for i in s["cash"]["items"]] == [("Ally HYSA", "HYSA account")]
    assert s["invest"]["items"] == []


def test_a_position_can_be_tagged_cash_and_the_position_tag_beats_the_account_tag(client, db):
    a = _acct(db, client, "Schwab", "Stocks", 0, investment=True)
    h1 = _holding(db, a, "SGOV", "iShares 0-3 Month Treasury Bond ETF", 100.0, 10, "etf")
    _holding(db, a, "AAPL", "Apple", 200.0, 1, "equity")
    r = client.put("/api/invest/tags", json={"account_id": a.id, "ticker": "SGOV", "group": "cash", "kind": "T-bills"})
    assert r.status_code == 200, r.text
    s = _savings(client)
    sgov = _by_key(s, f"h:{h1.id}")
    assert (sgov["group"], sgov["kind"], sgov["source"]) == ("cash", "T-bills", "tag")
    assert _by_key(s, f"h:{db.query(HoldingModel).filter_by(ticker='AAPL').first().id}")["group"] == "invest"
    # tag the whole account cash, but SGOV's own tag still wins and AAPL follows the account
    client.put("/api/invest/tags", json={"account_id": a.id, "group": "cash"})
    client.put("/api/invest/tags", json={"account_id": a.id, "ticker": "AAPL", "group": "invest"})
    s = _savings(client)
    assert {i["ticker"]: i["group"] for i in s["cash"]["items"] + s["invest"]["items"]} == {"SGOV": "cash", "AAPL": "invest"}


def test_clearing_a_tag_goes_back_to_the_default_and_hidden_leaves_the_totals(client, db):
    a = _acct(db, client, "Brokerage", "Stocks", 0, investment=True)
    h = _holding(db, a, "VTI", "Vanguard Total Market", 100.0, 3, "etf")
    client.put("/api/invest/tags", json={"account_id": a.id, "ticker": "VTI", "group": "hidden"})
    s = _savings(client)
    assert s["total"] == 0 and s["hidden_count"] == 1
    client.put("/api/invest/tags", json={"account_id": a.id, "ticker": "VTI", "group": None})
    s = _savings(client)
    assert s["total"] == 300 and _by_key(s, f"h:{h.id}")["source"] == "default"


def test_a_money_market_like_holding_is_suggested_not_decided_unless_the_ledger_rule_says_so(client, db):
    a = _acct(db, client, "Robinhood", "Stocks", 0, investment=True)
    h = _holding(db, a, "FDRXX", "Fidelity Government Cash Reserves", 1.0, 700, "mutual fund")
    s = _savings(client)
    item = _by_key(s, f"h:{h.id}")
    assert item["group"] == "invest" and item["suggestion"]["group"] == "cash" and s["to_decide"] == 1
    assert client.put("/api/invest/rules", json={"new_holdings": "cash"}).status_code == 200
    s = _savings(client)
    item = _by_key(s, f"h:{h.id}")
    assert (item["group"], item["source"], s["to_decide"]) == ("cash", "rule", 0)
    assert client.put("/api/invest/rules", json={"new_holdings": "nonsense"}).status_code == 400


def test_tag_guard_rails(client, db):
    a = _acct(db, client, "Brokerage", "Stocks", 0, investment=True)
    _holding(db, a, "VTI", "Vanguard", 100.0, 1, "etf")
    assert client.put("/api/invest/tags", json={"account_id": a.id, "group": "bogus"}).status_code == 400
    assert client.put("/api/invest/tags", json={"account_id": a.id, "ticker": "NOPE", "group": "cash"}).status_code == 404
    assert client.put("/api/invest/tags", json={"account_id": a.id, "ticker": "VTI", "group": "retirement"}).status_code == 400
    assert client.put("/api/invest/tags", json={"account_id": a.id, "group": "cash", "kind": "Magic"}).status_code == 400
    assert client.put("/api/invest/tags", json={"account_id": 999999, "group": "cash"}).status_code == 404


def test_retirement_accounts_are_not_in_savings(client, db):
    r = _acct(db, client, "My 401k", "401k", 90000, investment=True)
    _holding(db, r, "FXAIX", "Fidelity 500 Index", 200.0, 450, "mutual fund")
    assert _savings(client)["total"] == 0


# ── Retirement ───────────────────────────────────────────────────────────────

def _ret(client, period=None):
    r = client.get("/api/invest/retirement", params={"period": period} if period else {})
    assert r.status_code == 200, r.text
    return r.json()


def test_growth_is_end_minus_start_minus_put_in_and_conversions_are_not_contributions(client, db):
    ira = _acct(db, client, "Trad IRA", "IRA", 1000, investment=True)
    roth = _acct(db, client, "Roth IRA", "Roth IRA", 9000, investment=True)
    # backdoor Roth: $7,500 contributed to the IRA in cash, then converted out to the Roth
    _itxn(db, ira, date(2026, 4, 6), "cash", "contribution", -7499.94, name="CASH CONTRIBUTION CURRENT YEAR")
    _itxn(db, ira, date(2026, 10, 8), "cash", "withdrawal", 7500.0, name="CONV TO ROTH IRA")
    _itxn(db, roth, date(2026, 10, 9), "cash", "deposit", -7500.0, name="CONVERSION FROM TRAD IRA")
    client.put("/api/invest/retirement/anchors", json={"account_id": ira.id, "year": 2026, "start_balance": 0})
    client.put("/api/invest/retirement/anchors", json={"account_id": roth.id, "year": 2026, "start_balance": 1000})
    out = _ret(client, "y2026")
    rows = {r["name"]: r for r in out["accounts"]}
    # IRA: 1000 end - 0 start - 7499.94 put in - 0 conv in + 7500 conv out = 1000.06
    assert rows["Trad IRA"]["put_in"] == 7499.94 and rows["Trad IRA"]["growth"] == 1000.06
    # Roth: 9000 - 1000 - 0 put in - 7500 converted in = 500
    assert rows["Roth IRA"]["put_in"] == 0 and rows["Roth IRA"]["converted"] == 7500.0 and rows["Roth IRA"]["growth"] == 500.0
    assert out["totals"]["put_in"] == 7499.94


def test_a_401k_paycheck_with_two_fund_rows_counts_once_per_row_from_the_buys(client, db):
    k = _acct(db, client, "401k", "401k", 110000, investment=True)
    for d in (date(2026, 11, 7), date(2026, 11, 21)):
        _itxn(db, k, d, "buy", "contribution", 800.0, ticker="FXAIX", name="FID 500 INDEX")
        _itxn(db, k, d, "buy", "contribution", 503.63, ticker="FSPSX", name="FID INTL INDEX")
    client.put("/api/invest/retirement/anchors", json={"account_id": k.id, "year": 2026, "start_balance": 100000})
    row = _ret(client, "y2026")["accounts"][0]
    assert row["put_in"] == round(2 * 1303.63, 2) and row["growth"] == round(110000 - 100000 - 2 * 1303.63, 2)


def test_cash_and_buy_contribution_rows_for_the_same_money_are_not_added_twice(client, db):
    k = _acct(db, client, "IRA", "IRA", 5000, investment=True)
    _itxn(db, k, date(2026, 5, 1), "cash", "contribution", -1000.0, name="CONTRIBUTION")
    _itxn(db, k, date(2026, 5, 2), "buy", "contribution", 1000.0, ticker="VTI", name="BUY WITH CONTRIBUTION")
    client.put("/api/invest/retirement/anchors", json={"account_id": k.id, "year": 2026, "start_balance": 3500})
    assert _ret(client, "y2026")["accounts"][0]["put_in"] == 1000.0


def test_without_the_typed_start_balance_the_year_asks_for_it_instead_of_guessing(client, db):
    k = _acct(db, client, "401k", "401k", 50000, investment=True)
    row = _ret(client, "y2026")["accounts"][0]
    assert row["growth"] is None and "start_balance" in row["needs"]
    assert _ret(client, "y2026")["incomplete"] == 1


def test_a_year_plaid_only_saw_part_of_is_flagged_partial_with_where_the_data_starts(client, db):
    k = _acct(db, client, "IRA", "IRA", 8000, investment=True)
    _itxn(db, k, date(2026, 4, 6), "cash", "contribution", -3000.0, name="CONTRIBUTION")
    client.put("/api/invest/retirement/anchors", json={"account_id": k.id, "year": 2026, "start_balance": 4000})
    row = _ret(client, "y2026")["accounts"][0]
    assert row["partial"] is True and row["data_from"] == "2026-04-06"
    # typing the year's total put in resolves it
    client.put("/api/invest/retirement/anchors", json={"account_id": k.id, "year": 2026, "contributions": 7000})
    row = _ret(client, "y2026")["accounts"][0]
    assert row["partial"] is False and row["put_in"] == 7000 and row["growth"] == 8000 - 4000 - 7000


def test_last_year_needs_two_typed_numbers_and_the_balance_at_the_start_of_this_year(client, db):
    k = _acct(db, client, "401k", "401k", 60000, investment=True)
    client.put("/api/invest/retirement/anchors", json={"account_id": k.id, "year": 2025, "start_balance": 20000, "contributions": 15000})
    row = _ret(client, "y2025")["accounts"][0]
    assert row["growth"] is None and "end_balance" in row["needs"]
    client.put("/api/invest/retirement/anchors", json={"account_id": k.id, "year": 2026, "start_balance": 41000})
    row = _ret(client, "y2025")["accounts"][0]
    assert row["growth"] == 41000 - 20000 - 15000 and row["growth_pct"] == round(6000 / 35000 * 100, 2)


def test_since_linked_needs_nothing_typed(client, db):
    k = _acct(db, client, "401k", "401k", 12000, investment=True)
    db.add(BalanceHistoryModel(user_id=k.user_id, account_id=k.id, balance=10000, recorded_at=datetime(2026, 9, 20), source="plaid"))
    db.commit()
    _itxn(db, k, date(2026, 10, 1), "buy", "contribution", 500.0, ticker="FXAIX")
    row = _ret(client, "l")["accounts"][0]
    assert row["started"] == 10000 and row["put_in"] == 500 and row["growth"] == 1500


def test_anchors_can_be_cleared_and_validated(client, db):
    k = _acct(db, client, "401k", "401k", 1000, investment=True)
    other = _acct(db, client, "Brokerage", "Stocks", 1000, investment=True)
    assert client.put("/api/invest/retirement/anchors", json={"account_id": other.id, "year": 2026, "start_balance": 1}).status_code == 404
    assert client.put("/api/invest/retirement/anchors", json={"account_id": k.id, "year": 2026, "start_balance": -5}).status_code == 400
    assert client.put("/api/invest/retirement/anchors", json={"account_id": k.id, "year": 1990, "start_balance": 5}).status_code == 400
    client.put("/api/invest/retirement/anchors", json={"account_id": k.id, "year": 2026, "start_balance": 500})
    client.put("/api/invest/retirement/anchors", json={"account_id": k.id, "year": 2026, "start_balance": None})
    assert _ret(client, "y2026")["accounts"][0]["growth"] is None
    assert client.get("/api/invest/retirement", params={"period": "bogus"}).status_code == 400


def test_tagging_an_account_retirement_moves_it_there(client, db):
    odd = _acct(db, client, "Solo 401(k) thing", "Stocks", 5000, investment=True)
    _holding(db, odd, "VTI", "Vanguard", 100.0, 50, "etf")
    assert _savings(client)["invest"]["total"] == 5000
    client.put("/api/invest/tags", json={"account_id": odd.id, "group": "retirement"})
    assert _savings(client)["total"] == 0 and [r["name"] for r in _ret(client)["accounts"]] == ["Solo 401(k) thing"]


# ── Transfers: checking to a brokerage ───────────────────────────────────────

def _brokerage(db, client):
    b = _acct(db, client, "Fidelity Stocks", "Stocks", 5000, investment=True)
    _holding(db, b, "NVDA", "NVIDIA", 100.0, 5, "equity")
    return b


def test_a_deposit_is_paired_with_the_bank_line_of_the_same_amount_without_any_bank_wording(client, db):
    chk = client.post("/api/accounts", json={"name": "Checking", "type": "Checking", "balance": 0}).json()["id"]
    b = _brokerage(db, client)
    out = _btxn(client, chk, "2026-11-10", -5000.0, "WIRE 99812 REF")  # nothing Fidelity-like in the text
    dep = _itxn(db, b, date(2026, 11, 12), "cash", "deposit", -5000.0, name="Electronic Funds Transfer Received")
    s = client.get("/api/invest/transfers/suggestions").json()
    assert [(x["deposit"]["inv_txn_id"], x["txn"]["id"], x["days"]) for x in s["to_brokerage"]] == [(dep.id, out, 2)]


def test_a_deposit_with_no_matching_bank_line_is_listed_on_its_own(client, db):
    client.post("/api/accounts", json={"name": "Checking", "type": "Checking", "balance": 0})
    b = _brokerage(db, client)
    dep = _itxn(db, b, date(2026, 11, 12), "cash", "deposit", -1234.0)
    s = client.get("/api/invest/transfers/suggestions").json()
    assert s["to_brokerage"] == [] and [d["inv_txn_id"] for d in s["unmatched_deposits"]] == [dep.id]


def test_a_bank_line_too_far_away_or_of_another_amount_is_not_offered(client, db):
    chk = client.post("/api/accounts", json={"name": "Checking", "type": "Checking", "balance": 0}).json()["id"]
    b = _brokerage(db, client)
    _btxn(client, chk, "2026-10-01", -5000.0)  # 40 days early
    _btxn(client, chk, "2026-11-10", -4999.0)
    _itxn(db, b, date(2026, 11, 12), "cash", "deposit", -5000.0)
    assert client.get("/api/invest/transfers/suggestions").json()["to_brokerage"] == []


def test_confirming_stops_the_bank_line_counting_as_spending_and_unlinking_restores_it(client, db):
    chk = client.post("/api/accounts", json={"name": "Checking", "type": "Checking", "balance": 0}).json()["id"]
    b = _brokerage(db, client)
    out = _btxn(client, chk, "2026-11-10", -5000.0)
    dep = _itxn(db, b, date(2026, 11, 12), "cash", "deposit", -5000.0)
    link = client.post("/api/invest/flow/links", json={"out_txn_id": out, "inv_txn_id": dep.id})
    assert link.status_code == 200, link.text
    kind = lambda: next(t for t in client.get("/api/expenses/transactions").json() if t["id"] == out)["kind"]
    assert kind() == "hysa_to"
    # it is not offered again, and the Savings tab knows it moved
    assert client.get("/api/invest/transfers/suggestions").json()["to_brokerage"] == []
    assert _savings(client)["moved"] == {"year": 2026, "amount": 5000.0, "count": 1}
    assert client.delete(f"/api/invest/transfers/links/{link.json()['id']}").status_code == 200
    assert kind() == "expense"
    assert _savings(client)["moved"]["amount"] == 0


def test_confirm_refuses_mismatched_amounts_and_double_links(client, db):
    chk = client.post("/api/accounts", json={"name": "Checking", "type": "Checking", "balance": 0}).json()["id"]
    b = _brokerage(db, client)
    out = _btxn(client, chk, "2026-11-10", -5000.0)
    out2 = _btxn(client, chk, "2026-11-10", -5000.0, "second")
    dep = _itxn(db, b, date(2026, 11, 12), "cash", "deposit", -5000.0)
    bad = _btxn(client, chk, "2026-11-10", -10.0)
    assert client.post("/api/invest/flow/links", json={"out_txn_id": bad, "inv_txn_id": dep.id}).status_code == 400
    assert client.post("/api/invest/flow/links", json={"out_txn_id": out, "inv_txn_id": dep.id}).status_code == 200
    assert client.post("/api/invest/flow/links", json={"out_txn_id": out2, "inv_txn_id": dep.id}).status_code == 409


def test_a_rejected_pair_is_never_proposed_again(client, db):
    chk = client.post("/api/accounts", json={"name": "Checking", "type": "Checking", "balance": 0}).json()["id"]
    b = _brokerage(db, client)
    out = _btxn(client, chk, "2026-11-10", -5000.0)
    dep = _itxn(db, b, date(2026, 11, 12), "cash", "deposit", -5000.0)
    assert client.post("/api/invest/transfers/reject", json={"out_txn_id": out, "inv_txn_id": dep.id}).status_code == 200
    s = client.get("/api/invest/transfers/suggestions").json()
    assert s["to_brokerage"] == [] and s["unmatched_deposits"] == []  # a decided deposit is not shown as unmatched either


def test_flow_allocates_buys_to_the_oldest_cash_first_and_ignores_sweeps_and_reinvested_dividends(client, db):
    chk = client.post("/api/accounts", json={"name": "Checking", "type": "Checking", "balance": 0}).json()["id"]
    b = _brokerage(db, client)
    o1, o2 = _btxn(client, chk, "2026-11-02", -5000.0), _btxn(client, chk, "2026-11-20", -2000.0)
    d1 = _itxn(db, b, date(2026, 11, 3), "cash", "deposit", -5000.0)
    d2 = _itxn(db, b, date(2026, 11, 21), "cash", "deposit", -2000.0)
    for o, d in ((o1, d1), (o2, d2)):
        client.post("/api/invest/flow/links", json={"out_txn_id": o, "inv_txn_id": d.id})
    # a $3,000 order on one day arrives as a whole-share row and a fractional row
    _itxn(db, b, date(2026, 11, 5), "buy", "buy", 2999.0, ticker="NVDA", quantity=29, price=103.4)
    _itxn(db, b, date(2026, 11, 5), "buy", "buy", 1.0, ticker="NVDA", quantity=0.0097, price=103.4)
    _itxn(db, b, date(2026, 11, 6), "buy", "buy", 5000.0, ticker="SPAXX", quantity=5000, price=1)  # cash sweep: not an investment
    _itxn(db, b, date(2026, 11, 7), "cash", "dividend", -12.0, ticker="VTI")
    _itxn(db, b, date(2026, 11, 7), "buy", "buy", 12.0, ticker="VTI")  # reinvested dividend: not new money
    f = client.get("/api/invest/flow").json()
    first = next(t for t in f["transfers"] if t["amount"] == 5000.0)
    assert [(x["ticker"], x["amount"]) for x in first["bought"]] == [("NVDA", 3000.0)] and first["left"] == 2000.0
    second = next(t for t in f["transfers"] if t["amount"] == 2000.0)
    assert second["bought"] == [] and second["left"] == 2000.0
    assert f["invested"] == 3000.0 and f["still_cash"] == 4000.0


def test_a_buy_bigger_than_the_cash_moved_in_is_funded_by_older_money_not_this_flow(client, db):
    chk = client.post("/api/accounts", json={"name": "Checking", "type": "Checking", "balance": 0}).json()["id"]
    b = _brokerage(db, client)
    out = _btxn(client, chk, "2026-11-02", -1000.0)
    dep = _itxn(db, b, date(2026, 11, 3), "cash", "deposit", -1000.0)
    client.post("/api/invest/flow/links", json={"out_txn_id": out, "inv_txn_id": dep.id})
    _itxn(db, b, date(2026, 11, 5), "buy", "buy", 4000.0, ticker="NVDA")
    t = client.get("/api/invest/flow").json()["transfers"][0]
    assert t["bought"] == [{"ticker": "NVDA", "date": "2026-11-05", "amount": 1000.0}] and t["left"] == 0.0


def test_earned_this_year_is_dividends_and_interest_only(client, db):
    b = _brokerage(db, client)
    _itxn(db, b, date(2026, 3, 1), "cash", "dividend", -40.0, ticker="VTI")
    _itxn(db, b, date(2026, 4, 1), "cash", "interest", -10.0)
    _itxn(db, b, date(2025, 12, 1), "cash", "dividend", -99.0, ticker="VTI")  # last year
    _itxn(db, b, date(2026, 5, 1), "cash", "deposit", -500.0)  # money in, not earnings
    assert _savings(client)["earned"] == {"year": 2026, "amount": 50.0}


def test_interest_paid_into_a_bank_type_hysa_counts_as_earned(client, db):
    """Found with real Plaid Sandbox data: an HYSA that is a bank account has its interest on a bank line, not an investment row."""
    from models.transaction import TransactionModel
    hysa = client.post("/api/accounts", json={"name": "Ally Savings", "type": "HYSA", "balance": 18500}).json()["id"]
    interest = _btxn(client, hysa, "2026-11-07", 61.2, "Interest Paid")
    deposit = _btxn(client, hysa, "2026-11-23", 500.0, "Deposit")          # money moved in, not earnings
    last_year = _btxn(client, hysa, "2025-12-07", 55.0, "Interest Paid")   # last year
    for tid, cat in ((interest, "INCOME_INTEREST_EARNED"), (deposit, "TRANSFER_IN_OTHER_TRANSFER_IN"), (last_year, "INCOME_INTEREST_EARNED")):
        db.query(TransactionModel).filter(TransactionModel.id == tid).update({"plaid_category_detailed": cat})
    db.commit()
    assert _savings(client)["earned"] == {"year": 2026, "amount": 61.2}


# ── Transfers: bank to bank ──────────────────────────────────────────────────

def test_bank_to_bank_pairs_need_a_reason_so_two_unrelated_amounts_are_not_matched(client):
    a = client.post("/api/accounts", json={"name": "Checking", "type": "Checking", "balance": 0}).json()["id"]
    b = client.post("/api/accounts", json={"name": "Visa", "type": "Checking", "balance": 0}).json()["id"]
    _btxn(client, a, "2026-11-10", -50.0, "Trader Joes")
    _btxn(client, b, "2026-11-11", 50.0, "Venmo from Sam")
    assert client.get("/api/invest/transfers/suggestions").json()["between_banks"] == []


def test_checking_to_hysa_is_proposed_without_any_text_and_confirming_re_kinds_both_sides(client):
    a = client.post("/api/accounts", json={"name": "Checking", "type": "Checking", "balance": 0}).json()["id"]
    h = client.post("/api/accounts", json={"name": "Ally", "type": "HYSA", "balance": 0}).json()["id"]
    out = _btxn(client, a, "2026-11-10", -700.0, "ONLINE PMT 5521")
    inn = _btxn(client, h, "2026-11-11", 700.0, "DEPOSIT 5521")
    s = client.get("/api/invest/transfers/suggestions").json()["between_banks"]
    assert [(p["out"]["id"], p["in"]["id"]) for p in s] == [(out, inn)]
    link = client.post("/api/invest/transfers/links", json={"out_txn_id": out, "in_txn_id": inn})
    assert link.status_code == 200, link.text
    kinds = {t["id"]: t["kind"] for t in client.get("/api/expenses/transactions").json()}
    assert kinds[out] == "hysa_to" and kinds[inn] == "billpay" or kinds[inn] == "hysa_from"
    assert client.delete(f"/api/invest/transfers/links/{link.json()['id']}").status_code == 200
    kinds = {t["id"]: t["kind"] for t in client.get("/api/expenses/transactions").json()}
    assert (kinds[out], kinds[inn]) == ("expense", "income")


def test_bank_confirm_guard_rails(client):
    a = client.post("/api/accounts", json={"name": "Checking", "type": "Checking", "balance": 0}).json()["id"]
    h = client.post("/api/accounts", json={"name": "Ally", "type": "HYSA", "balance": 0}).json()["id"]
    out = _btxn(client, a, "2026-11-10", -700.0)
    same = _btxn(client, a, "2026-11-10", 700.0)
    inn = _btxn(client, h, "2026-11-11", 600.0)
    assert client.post("/api/invest/transfers/links", json={"out_txn_id": out, "in_txn_id": same}).status_code == 400
    assert client.post("/api/invest/transfers/links", json={"out_txn_id": out, "in_txn_id": inn}).status_code == 400


# ── ledgers ──────────────────────────────────────────────────────────────────

def test_another_ledger_cannot_read_or_change_my_invest_data(client, db):
    a = _acct(db, client, "Brokerage", "Stocks", 100, investment=True)
    _holding(db, a, "VTI", "Vanguard", 100.0, 1, "etf")
    other, _uid2, _lid = user_in_new_ledger("invest_outsider")
    assert other.get("/api/invest/savings").json()["total"] == 0
    assert other.put("/api/invest/tags", json={"account_id": a.id, "group": "hidden"}).status_code == 404
    assert other.put("/api/invest/retirement/anchors", json={"account_id": a.id, "year": 2026, "start_balance": 1}).status_code == 404
    assert other.delete("/api/invest/transfers/links/1").status_code == 404


# ── Sections that exist ──────────────────────────────────────────────────────

def test_the_invest_tab_offers_only_the_sections_the_ledger_has(db):
    client, _, _ = user_in_new_ledger("sections-only")
    assert client.get("/api/invest/sections").json() == {"savings": False, "retirement": False}
    _acct(db, client, "Everyday", "Checking", 100)
    assert client.get("/api/invest/sections").json() == {"savings": False, "retirement": False}
    _acct(db, client, "Work plan", "401k", 1000, investment=True)
    assert client.get("/api/invest/sections").json() == {"savings": False, "retirement": True}
    _acct(db, client, "Rainy day", "HYSA", 50)
    assert client.get("/api/invest/sections").json() == {"savings": True, "retirement": True}


def test_the_expense_summary_names_the_kinds_the_ledger_has_whatever_the_range(db):
    client, _, _ = user_in_new_ledger("kinds-present")
    acct = _acct(db, client, "Everyday2", "Checking", 100)
    _btxn(client, acct.id, "2024-02-01", 10.0, "Pay")
    s = client.get("/api/expenses/summary", params={"start": "2026-01-01", "end": "2026-01-31"}).json()
    assert s["kinds_present"] == ["income"]
