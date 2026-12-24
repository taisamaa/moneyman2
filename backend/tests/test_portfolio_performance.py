"""A portfolio's return with deposits taken out (services/portfolio_performance_service.py). The expected numbers are worked by hand in the
comments, so the test checks the maths, not just that something comes back."""
from datetime import date, datetime

import pytest

from models.account import AccountModel
from models.balance_history import BalanceHistoryModel
from models.holding import HoldingModel
from models.investment_lot import InvestmentLotModel
from models.investment_transaction import InvestmentTransactionModel
from services import portfolio_performance_service as pp
from ledger_helpers import ledger_of


def _account(db, uid, name, lot_driven=True, plaid=False):
    a = AccountModel(user_id=uid, ledger_id=ledger_of(uid), name=name, type="Brokerage", balance=0.0, is_investment=True, lot_driven=lot_driven,
                     plaid_item_id=None)
    db.add(a)
    db.commit()
    if plaid:
        from models.plaid_item import PlaidItemModel
        item = PlaidItemModel(user_id=uid, ledger_id=ledger_of(uid), item_id=f"i-{name}", status="active", purpose="investments")
        db.add(item)
        db.commit()
        a.plaid_item_id = item.id
        a.lot_driven = False
        db.commit()
    return a


def _snap(db, account, when, balance):
    db.add(BalanceHistoryModel(user_id=account.user_id, account_id=account.id, balance=balance, recorded_at=datetime(when.year, when.month, when.day, 12)))
    db.commit()


def _lot(db, account, when, shares, price, ticker="VTI"):
    h = db.query(HoldingModel).filter(HoldingModel.account_id == account.id, HoldingModel.ticker == ticker).first()
    if h is None:
        h = HoldingModel(user_id=account.user_id, account_id=account.id, ticker=ticker)
        db.add(h)
        db.commit()
    db.add(InvestmentLotModel(user_id=account.user_id, holding_id=h.id, shares=shares, price_per_share=price, acquired_on=when))
    db.commit()


def _tx(db, account, when, type_, subtype, amount, pid):
    db.add(InvestmentTransactionModel(user_id=account.user_id, account_id=account.id, plaid_transaction_id=pid, date=when, type=type_, subtype=subtype,
                                      amount=amount))
    db.commit()


def _perf(client, **params):
    return client.get("/api/investments/performance", params=params).json()


def test_a_deposit_is_not_counted_as_a_gain(client, db, test_user_id):
    # Jan 1: 1,000.  Jan 15: bought 1,000 more, value 2,000.  Jan 31: 2,100.
    #   period 1: (2000 - 1000 - 1000) / (1000 + 500) = 0%      period 2: (2100 - 2000) / 2000 = 5%      chained: 5.00%
    # The raw change in value would say +110%.
    a = _account(db, test_user_id, "Brokerage")
    _lot(db, a, date(2026, 1, 1), 10, 100.0)
    _snap(db, a, date(2026, 1, 1), 1000)
    _lot(db, a, date(2026, 1, 15), 10, 100.0)
    _snap(db, a, date(2026, 1, 15), 2000)
    _snap(db, a, date(2026, 1, 31), 2100)
    out = _perf(client)
    assert out["adjusted"] is True and out["included"] == ["Brokerage"] and out["excluded"] == []
    assert [p["return_pct"] for p in out["points"]] == [0.0, 0.0, 5.0]
    assert out["points"][-1]["value"] == 2100.0 and out["flows"] == 2


def test_market_gains_before_and_after_a_deposit_are_chained(client, db, test_user_id):
    # 1,000 -> 1,100 (+10%), then a 1,000 purchase makes 2,100, then 2,310 (+10%).   1.10 * 1.00 * 1.10 - 1 = 21.00%
    a = _account(db, test_user_id, "Brokerage")
    _lot(db, a, date(2026, 1, 1), 10, 100.0)
    _snap(db, a, date(2026, 1, 1), 1000)
    _snap(db, a, date(2026, 1, 10), 1100)
    _lot(db, a, date(2026, 1, 20), 10, 100.0)
    _snap(db, a, date(2026, 1, 20), 2100)
    _snap(db, a, date(2026, 1, 31), 2310)
    assert _perf(client)["points"][-1]["return_pct"] == 21.0


def test_a_plaid_accounts_deposits_come_from_its_investment_transactions_and_dividends_stay_as_returns(client, db, test_user_id):
    # 5,000 on Feb 1 -> deposit 1,000 on Feb 10 + dividend 50 -> 6,150 on Feb 28 (27 days; the deposit was in for 18 of them = 2/3).
    #   (6150 - 5000 - 1000) / (5000 + 1000 * 18/27) = 150 / 5666.67 = 2.647%
    a = _account(db, test_user_id, "Plaid IRA", plaid=True)
    _snap(db, a, date(2026, 2, 1), 5000)
    _tx(db, a, date(2026, 2, 10), "cash", "contribution", -1000.0, "p1")     # cash credited: Plaid shows it negative
    _tx(db, a, date(2026, 2, 12), "cash", "dividend", -50.0, "p2")           # a return, not a deposit
    _tx(db, a, date(2026, 2, 12), "buy", "buy", 900.0, "p3")                  # internal
    _snap(db, a, date(2026, 2, 28), 6150)
    out = _perf(client)
    assert out["adjusted"] is True and out["flows"] == 1
    assert out["points"][-1]["return_pct"] == pytest.approx(2.65, abs=0.01)
    assert [p["date"] for p in out["points"]] == ["2026-02-01", "2026-02-28"]       # the deposit date is not a point of its own


def test_a_withdrawal_is_a_negative_deposit(client, db, test_user_id):
    # 10,000 on Mar 1 -> withdraw 2,000 on Mar 10 -> 8,400 on Mar 31 (30 days; out for the last 21 = 0.7).
    #   (8400 - 10000 + 2000) / (10000 - 2000 * 0.7) = 400 / 8600 = 4.651%
    a = _account(db, test_user_id, "Plaid IRA", plaid=True)
    _snap(db, a, date(2026, 3, 1), 10000)
    _tx(db, a, date(2026, 3, 10), "cash", "withdrawal", 2000.0, "w1")
    _snap(db, a, date(2026, 3, 31), 8400)
    assert _perf(client)["points"][-1]["return_pct"] == pytest.approx(4.65, abs=0.01)


def test_an_account_whose_deposits_are_unknown_is_left_out_and_named(client, db, test_user_id):
    good = _account(db, test_user_id, "With lots")
    _lot(db, good, date(2026, 1, 1), 10, 100.0)
    _snap(db, good, date(2026, 1, 1), 1000)
    _snap(db, good, date(2026, 1, 31), 1100)
    manual = _account(db, test_user_id, "401k total", lot_driven=False)
    _snap(db, manual, date(2026, 1, 1), 50000)
    _snap(db, manual, date(2026, 1, 31), 60000)                               # could be a deposit or a gain: we cannot tell
    out = _perf(client)
    assert out["included"] == ["With lots"] and out["excluded"] == ["401k total"]
    assert out["points"][-1]["return_pct"] == 10.0 and out["points"][-1]["value"] == 1100.0


def test_a_lot_with_no_purchase_date_makes_the_account_uncovered(client, db, test_user_id):
    a = _account(db, test_user_id, "Undated")
    h = HoldingModel(user_id=test_user_id, account_id=a.id, ticker="VTI")
    db.add(h)
    db.commit()
    db.add(InvestmentLotModel(user_id=test_user_id, holding_id=h.id, shares=1, price_per_share=100.0, acquired_on=None))
    db.commit()
    _snap(db, a, date(2026, 1, 1), 100)
    _snap(db, a, date(2026, 1, 31), 150)
    out = _perf(client)
    assert out["adjusted"] is False and out["excluded"] == ["Undated"]
    assert out["points"][-1]["return_pct"] == 50.0                            # plain change in value, flagged as not adjusted


def test_start_trims_the_series_and_restarts_from_zero(client, db, test_user_id):
    a = _account(db, test_user_id, "Brokerage")
    _lot(db, a, date(2026, 1, 1), 10, 100.0)
    _snap(db, a, date(2026, 1, 1), 1000)
    _snap(db, a, date(2026, 2, 1), 1100)
    _snap(db, a, date(2026, 3, 1), 1210)
    out = _perf(client, start="2026-02-01")
    assert [p["date"] for p in out["points"]] == ["2026-02-01", "2026-03-01"]
    assert [p["return_pct"] for p in out["points"]] == [0.0, 10.0]


def test_no_accounts_or_no_history_returns_an_empty_series_not_an_error(client, db, test_user_id):
    assert _perf(client)["points"] == []
    a = _account(db, test_user_id, "Empty")
    assert _perf(client)["points"] == []


def test_the_maths_alone(db):
    values = {date(2026, 1, 1): 1000.0, date(2026, 1, 15): 2000.0, date(2026, 1, 31): 2100.0}
    got = pp.adjusted_returns(values, {date(2026, 1, 15): 1000.0}, list(values))
    assert got == pytest.approx([0.0, 0.0, 0.05])
    # a deposit half way through a period counts half: 1000 -> 1100 with 100 added on day 15 of 30: (1100 - 1000 - 100) / (1000 + 50) = 0%
    half = pp.adjusted_returns({date(2026, 1, 1): 1000.0, date(2026, 1, 31): 1100.0}, {date(2026, 1, 16): 100.0}, [date(2026, 1, 1), date(2026, 1, 31)])
    assert half == pytest.approx([0.0, 0.0])
    assert pp.adjusted_returns({date(2026, 1, 1): 0.0, date(2026, 1, 2): 0.0}, {}, [date(2026, 1, 1), date(2026, 1, 2)]) == [0.0, 0.0]   # no division by zero


def test_another_ledgers_portfolio_is_never_included(client, db, test_user_id):
    from ledger_helpers import user_in_new_ledger
    other, uid, lid = user_in_new_ledger("perf_outsider")
    a = AccountModel(user_id=uid, ledger_id=lid, name="Theirs", type="Brokerage", balance=0.0, is_investment=True, lot_driven=True)
    db.add(a)
    db.commit()
    _snap(db, a, date(2026, 1, 1), 999)
    assert _perf(client)["points"] == [] and _perf(client)["included"] == []
