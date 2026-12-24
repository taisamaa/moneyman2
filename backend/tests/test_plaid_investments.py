"""Plaid investments sync (services/plaid_investment_sync_service.py), the
link-token changes (history length + investments + update mode), and the
sync-hardening changes. Every Plaid SDK call is faked — nothing here may hit
Plaid's real API.
"""
import json
from datetime import date, datetime

import plaid as plaid_sdk
import pytest
from cryptography.fernet import Fernet

from core import config, plaid_crypto
from models.account import AccountModel
from models.holding import HoldingModel
from models.investment_lot import InvestmentLotModel
from models.plaid_item import PlaidItemModel
from models.transaction import TransactionModel
from services import plaid_service, plaid_sync_service
from ledger_helpers import ledger_of


@pytest.fixture(autouse=True)
def _encryption_key(monkeypatch):
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())


class _Err(plaid_sdk.ApiException):
    """ApiException with a Plaid-shaped JSON body, without needing a real
    urllib3 response object."""

    def __init__(self, code, status=400):
        super().__init__(status=status, reason=code)
        self.body = json.dumps({"error_code": code, "error_message": code})


def _make_item(db, user_id, item_id="item-1", token="access-tok", status="active", purpose="investments"):
    item = PlaidItemModel(
        user_id=user_id, ledger_id=ledger_of(user_id), item_id=item_id, institution_name="Fidelity",
        access_token_encrypted=plaid_crypto.encrypt_token(token), status=status, purpose=purpose,
    )
    db.add(item)
    db.commit()
    db.refresh(item)
    return item


def _make_account(db, item, plaid_account_id, name, *, investment, type_="401k"):
    account = AccountModel(
        user_id=item.user_id, ledger_id=ledger_of(item.user_id), name=name, type=type_, balance=0.0,
        is_investment=investment, lot_driven=False,
        is_plaid_linked=not investment,
        plaid_item_id=item.id, plaid_account_id=plaid_account_id,
    )
    db.add(account)
    db.flush()
    db.commit()
    db.refresh(account)
    return account


def _plaid_acct(account_id, type_, subtype, current):
    return {"account_id": account_id, "type": type_, "subtype": subtype, "balances": {"current": current}}


def _sec(security_id, ticker, name, *, cash=False, type_="equity", close=10.0):
    return {
        "security_id": security_id, "ticker_symbol": ticker, "name": name,
        "is_cash_equivalent": cash, "type": type_, "close_price": close,
    }


def _hold(account_id, security_id, qty, price, basis=None, tax_lots=None):
    return {
        "account_id": account_id, "security_id": security_id, "quantity": qty,
        "institution_price": price, "institution_value": qty * price,
        "cost_basis": basis, "tax_lots": tax_lots,
    }


def _sync_ok(req):
    return {"added": [], "modified": [], "removed": [], "has_more": False, "next_cursor": "c1"}


@pytest.fixture
def plaid(fake_plaid_client):
    fake_plaid_client.transactions_sync = _sync_ok
    fake_plaid_client.accounts_get = lambda req: {"accounts": []}
    return fake_plaid_client


# --------------------------------------------------------------------------
# Holdings sync
# --------------------------------------------------------------------------

def test_holdings_become_holdings_and_lots_priced_by_plaid(db, plaid, test_user_id):
    item = _make_item(db, test_user_id)
    acct = _make_account(db, item, "inv-1", "Fidelity 401k", investment=True)
    plaid.accounts_get = lambda req: {"accounts": [_plaid_acct("inv-1", "investment", "401k", 5000.0)]}
    plaid.investments_holdings_get = lambda req: {
        "holdings": [
            _hold("inv-1", "s1", 10, 100.0, basis=800.0),
            _hold("inv-1", "s2", 40, 100.0, basis=None),  # 401k funds often report no basis
        ],
        "securities": [_sec("s1", "FXAIX", "Fidelity 500 Index"), _sec("s2", None, "Target Date 2050 Fund")],
    }

    plaid_sync_service.sync_item(db, item)

    holdings = {h.ticker: h for h in db.query(HoldingModel).filter_by(account_id=acct.id)}
    assert set(holdings) == {"FXAIX", "TARGET-DATE-2050-FUND"}  # tickerless fund still gets a stable key
    fx = holdings["FXAIX"]
    assert fx.manual_price == 100.0
    lot = db.query(InvestmentLotModel).filter_by(holding_id=fx.id).one()
    assert (lot.shares, lot.price_per_share, lot.source) == (10, 80.0, "plaid")  # 800 basis / 10 sh
    nobasis = db.query(InvestmentLotModel).filter_by(holding_id=holdings["TARGET-DATE-2050-FUND"].id).one()
    assert nobasis.price_per_share == 100.0  # no basis -> priced at market, zero gain

    db.refresh(item)
    assert item.investments_status == "ok"
    assert item.status == "active"
    db.refresh(acct)
    assert acct.balance == 5000.0


def test_holdings_sync_is_an_idempotent_snapshot_that_drops_sold_positions(db, plaid, test_user_id):
    item = _make_item(db, test_user_id)
    acct = _make_account(db, item, "inv-1", "Brokerage", investment=True, type_="Stocks")
    plaid.accounts_get = lambda req: {"accounts": [_plaid_acct("inv-1", "investment", "brokerage", 1000.0)]}
    securities = [_sec("s1", "AAPL", "Apple"), _sec("s2", "MSFT", "Microsoft")]
    plaid.investments_holdings_get = lambda req: {
        "holdings": [_hold("inv-1", "s1", 5, 100.0, 400.0), _hold("inv-1", "s2", 5, 100.0, 300.0)],
        "securities": securities,
    }
    plaid_sync_service.sync_item(db, item)
    plaid_sync_service.sync_item(db, item)  # same data again
    assert db.query(HoldingModel).filter_by(account_id=acct.id).count() == 2
    assert db.query(InvestmentLotModel).count() == 2  # lots replaced, not duplicated

    # MSFT sold at the brokerage, AAPL quantity changed.
    plaid.investments_holdings_get = lambda req: {
        "holdings": [_hold("inv-1", "s1", 8, 110.0, 640.0)], "securities": securities,
    }
    plaid_sync_service.sync_item(db, item)
    remaining = db.query(HoldingModel).filter_by(account_id=acct.id).all()
    assert [h.ticker for h in remaining] == ["AAPL"]
    lot = db.query(InvestmentLotModel).filter_by(holding_id=remaining[0].id).one()
    assert (lot.shares, lot.price_per_share) == (8, 80.0)


def test_real_tax_lots_are_used_when_they_add_up(db, plaid, test_user_id):
    item = _make_item(db, test_user_id)
    acct = _make_account(db, item, "inv-1", "Brokerage", investment=True, type_="Stocks")
    plaid.accounts_get = lambda req: {"accounts": [_plaid_acct("inv-1", "investment", "brokerage", 1000.0)]}
    plaid.investments_holdings_get = lambda req: {
        "holdings": [_hold("inv-1", "s1", 10, 100.0, 700.0, tax_lots=[
            {"quantity": 4, "purchase_price": 50.0, "cost_basis": 200.0,
             "original_purchase_datetime": datetime(2023, 3, 1)},
            {"quantity": 6, "purchase_price": None, "cost_basis": 300.0,
             "original_purchase_datetime": datetime(2025, 6, 15)},
        ])],
        "securities": [_sec("s1", "VTI", "Vanguard Total Market")],
    }
    plaid_sync_service.sync_item(db, item)
    lots = db.query(InvestmentLotModel).order_by(InvestmentLotModel.acquired_on).all()
    assert [(l.shares, l.price_per_share, l.acquired_on) for l in lots] == [
        (4, 50.0, date(2023, 3, 1)), (6, 50.0, date(2025, 6, 15)),
    ]


def test_tax_lots_that_dont_add_up_fall_back_to_one_lot(db, plaid, test_user_id):
    item = _make_item(db, test_user_id)
    _make_account(db, item, "inv-1", "Brokerage", investment=True, type_="Stocks")
    plaid.accounts_get = lambda req: {"accounts": [_plaid_acct("inv-1", "investment", "brokerage", 1000.0)]}
    plaid.investments_holdings_get = lambda req: {
        "holdings": [_hold("inv-1", "s1", 10, 100.0, 700.0, tax_lots=[
            {"quantity": 2, "purchase_price": 50.0, "cost_basis": 100.0,
             "original_purchase_datetime": datetime(2023, 3, 1)},
        ])],
        "securities": [_sec("s1", "VTI", "Vanguard")],
    }
    plaid_sync_service.sync_item(db, item)
    lot = db.query(InvestmentLotModel).one()
    assert (lot.shares, lot.price_per_share, lot.acquired_on) == (10, 70.0, None)


def test_cash_position_is_dollars_at_one(db, plaid, test_user_id):
    item = _make_item(db, test_user_id)
    _make_account(db, item, "inv-1", "Brokerage", investment=True, type_="Stocks")
    plaid.accounts_get = lambda req: {"accounts": [_plaid_acct("inv-1", "investment", "brokerage", 250.0)]}
    plaid.investments_holdings_get = lambda req: {
        "holdings": [_hold("inv-1", "cash", 250.0, 1.0)],
        "securities": [_sec("cash", "CUR:USD", "U S Dollar", cash=True, type_="cash", close=1.0)],
    }
    plaid_sync_service.sync_item(db, item)
    h = db.query(HoldingModel).one()
    lot = db.query(InvestmentLotModel).one()
    assert h.ticker == "CASH" and (lot.shares, lot.price_per_share) == (250.0, 1.0)


def test_zero_quantity_positions_are_skipped(db, plaid, test_user_id):
    item = _make_item(db, test_user_id)
    _make_account(db, item, "inv-1", "Brokerage", investment=True, type_="Stocks")
    plaid.accounts_get = lambda req: {"accounts": [_plaid_acct("inv-1", "investment", "brokerage", 0.0)]}
    plaid.investments_holdings_get = lambda req: {
        "holdings": [_hold("inv-1", "s1", 0, 100.0)], "securities": [_sec("s1", "AAPL", "Apple")],
    }
    plaid_sync_service.sync_item(db, item)
    assert db.query(HoldingModel).count() == 0


# --------------------------------------------------------------------------
# Robustness: a holdings problem must never break the (already-saved) sync
# --------------------------------------------------------------------------

def test_missing_investments_consent_is_flagged_not_fatal(db, plaid, test_user_id):
    item = _make_item(db, test_user_id)
    acct = _make_account(db, item, "inv-1", "Fidelity 401k", investment=True)
    plaid.accounts_get = lambda req: {"accounts": [_plaid_acct("inv-1", "investment", "401k", 9000.0)]}

    def no_consent(req):
        raise _Err("ADDITIONAL_CONSENT_REQUIRED")

    plaid.investments_holdings_get = no_consent

    result = plaid_sync_service.sync_item(db, item)  # must not raise

    assert result["holdings"] == 0
    db.refresh(item)
    assert item.status == "active" and item.last_error is None
    assert item.investments_status == "needs_consent"
    db.refresh(acct)
    assert acct.balance == 9000.0  # 401k still shows its balance without holdings


@pytest.mark.parametrize("code,expected", [
    ("PRODUCTS_NOT_SUPPORTED", "unsupported"),
    ("NO_INVESTMENT_ACCOUNTS", "unsupported"),
    ("PRODUCT_NOT_READY", "error"),
    ("INTERNAL_SERVER_ERROR", "error"),
])
def test_plaid_investment_error_codes_map_to_statuses(db, plaid, test_user_id, code, expected):
    item = _make_item(db, test_user_id)
    _make_account(db, item, "inv-1", "Brokerage", investment=True, type_="Stocks")
    plaid.accounts_get = lambda req: {"accounts": [_plaid_acct("inv-1", "investment", "brokerage", 1.0)]}

    def boom(req):
        raise _Err(code, status=500)

    plaid.investments_holdings_get = boom
    plaid_sync_service.sync_item(db, item)
    db.refresh(item)
    assert item.investments_status == expected
    assert item.status == "active"


def test_unexpected_exception_in_investments_never_fails_the_sync(db, plaid, test_user_id):
    item = _make_item(db, test_user_id)
    _make_account(db, item, "inv-1", "Brokerage", investment=True, type_="Stocks")
    plaid.accounts_get = lambda req: {"accounts": [_plaid_acct("inv-1", "investment", "brokerage", 1.0)]}
    def explode(req):
        raise RuntimeError("something unforeseen")

    plaid.investments_holdings_get = explode

    result = plaid_sync_service.sync_item(db, item)  # must not raise
    assert result["added"] == 0
    db.refresh(item)
    assert item.status == "active" and item.last_error is None
    assert item.investments_status == "error"
    assert "something unforeseen" in item.investments_error


def test_holdings_are_not_requested_when_there_are_no_investment_accounts(db, plaid, test_user_id):
    item = _make_item(db, test_user_id, purpose="expenses")
    _make_account(db, item, "chk", "Checking", investment=False, type_="checking")
    plaid.accounts_get = lambda req: {"accounts": [_plaid_acct("chk", "depository", "checking", 10.0)]}

    def must_not_be_called(req):
        raise AssertionError("holdings requested for a bank with no investment accounts")

    plaid.investments_holdings_get = must_not_be_called
    plaid_sync_service.sync_item(db, item)
    db.refresh(item)
    assert item.investments_status is None


def test_legacy_expense_flagged_investment_account_is_converted(db, plaid, test_user_id):
    """A 401k committed before this feature was created as an expense
    account (invisible to net worth and the Invest tab)."""
    item = _make_item(db, test_user_id)
    acct = _make_account(db, item, "inv-1", "Fidelity 401k", investment=False, type_="401k")
    assert acct.is_plaid_linked and not acct.is_investment
    plaid.accounts_get = lambda req: {"accounts": [_plaid_acct("inv-1", "investment", "401k", 7000.0)]}
    plaid.investments_holdings_get = lambda req: {"holdings": [], "securities": []}

    plaid_sync_service.sync_item(db, item)
    db.refresh(acct)
    assert acct.is_investment is True
    assert acct.is_plaid_linked is False
    assert acct.balance == 7000.0


# --------------------------------------------------------------------------
# Accounts + Invest tab + read-only guards
# --------------------------------------------------------------------------

_MIXED_PLAID_ACCOUNTS = {"accounts": [
    {"account_id": "inv-1", "name": "Roth IRA", "mask": "1234", "type": "investment", "subtype": "roth",
     "balances": {"current": 4200.0}},
    {"account_id": "chk-1", "name": "Cash Mgmt", "mask": "9", "type": "depository", "subtype": "checking",
     "balances": {"current": 50.0}},
]}


def test_investments_item_offers_and_creates_only_investment_accounts(client, db, plaid, test_user_id):
    item = _make_item(db, test_user_id, purpose="investments")
    plaid.accounts_get = lambda req: _MIXED_PLAID_ACCOUNTS
    offered = client.get(f"/api/plaid/items/{item.id}/accounts").json()
    assert [o["plaid_account_id"] for o in offered] == ["inv-1"]  # the checking account isn't offered

    resp = client.post(f"/api/plaid/items/{item.id}/accounts", json={"plaid_account_ids": ["inv-1"]})
    assert resp.status_code == 201, resp.text
    inv = resp.json()[0]
    assert inv["is_investment"] is True and inv["is_plaid_linked"] is False
    assert inv["is_plaid_synced"] is True and inv["type"] == "Roth IRA"

    # and can't smuggle in an account of the wrong kind by id
    resp = client.post(f"/api/plaid/items/{item.id}/accounts", json={"plaid_account_ids": ["chk-1"]})
    assert resp.status_code == 400


def test_expenses_item_offers_and_creates_only_expense_accounts(client, db, plaid, test_user_id):
    item = _make_item(db, test_user_id, item_id="item-x", purpose="expenses")
    plaid.accounts_get = lambda req: _MIXED_PLAID_ACCOUNTS
    offered = client.get(f"/api/plaid/items/{item.id}/accounts").json()
    assert [o["plaid_account_id"] for o in offered] == ["chk-1"]
    resp = client.post(f"/api/plaid/items/{item.id}/accounts", json={"plaid_account_ids": ["chk-1"]})
    chk = resp.json()[0]
    assert chk["is_plaid_linked"] is True and chk["is_investment"] in (False, None)


def test_synced_investments_appear_in_invest_tab_with_plaid_priced_totals(client, db, plaid, test_user_id):
    item = _make_item(db, test_user_id)
    _make_account(db, item, "inv-1", "Fidelity 401k", investment=True)
    plaid.accounts_get = lambda req: {"accounts": [_plaid_acct("inv-1", "investment", "401k", 1500.0)]}
    plaid.investments_holdings_get = lambda req: {
        "holdings": [_hold("inv-1", "s1", 10, 150.0, basis=1000.0)],
        "securities": [_sec("s1", "FXAIX", "Fidelity 500 Index")],
    }
    plaid_sync_service.sync_item(db, item)

    resp = client.get("/api/investments")
    assert resp.status_code == 200
    accounts = resp.json()
    assert len(accounts) == 1
    a = accounts[0]
    assert a["is_plaid_synced"] is True
    assert a["current_value"] == 1500.0
    assert a["cost_basis"] == 1000.0 and a["gain"] == 500.0
    h = a["holdings"][0]
    assert h["current_price"] == 150.0 and h["price_source"] == "plaid"


def test_synced_investment_account_is_read_only(client, db, plaid, test_user_id):
    item = _make_item(db, test_user_id)
    acct = _make_account(db, item, "inv-1", "Fidelity 401k", investment=True)
    plaid.accounts_get = lambda req: {"accounts": [_plaid_acct("inv-1", "investment", "401k", 1500.0)]}
    plaid.investments_holdings_get = lambda req: {
        "holdings": [_hold("inv-1", "s1", 10, 150.0, basis=1000.0)],
        "securities": [_sec("s1", "FXAIX", "Fidelity 500 Index")],
    }
    plaid_sync_service.sync_item(db, item)
    lot_id = db.query(InvestmentLotModel).one().id
    holding_id = db.query(HoldingModel).one().id

    assert client.post(f"/api/investments/{acct.id}/lots", json={
        "ticker": "X", "shares": 1, "price_per_share": 1, "acquired_on": "2024-01-01"}).status_code == 400
    assert client.put(f"/api/investments/lots/{lot_id}", json={"shares": 99}).status_code == 400
    assert client.delete(f"/api/investments/lots/{lot_id}").status_code == 400
    assert client.post(f"/api/investments/holdings/{holding_id}/manual-price", json={"price": 1}).status_code == 400
    assert client.post(f"/api/investments/holdings/{holding_id}/ticker", json={"ticker": "ZZZ"}).status_code == 400
    assert client.post(f"/api/investments/{acct.id}/lot-driven", json={"lot_driven": True}).status_code == 400
    assert client.post(f"/api/investments/{acct.id}/tracking", json={"is_investment": False}).status_code == 400
    assert client.put(f"/api/accounts/{acct.id}", json={"name": "Renamed"}).status_code == 400
    # nothing changed
    assert db.query(InvestmentLotModel).one().shares == 10


# --------------------------------------------------------------------------
# Link tokens: history length, investments, update mode, safe fallback
# --------------------------------------------------------------------------

class _Recorder:
    def __init__(self, fail_first=False):
        self.requests, self.fail_first = [], fail_first

    def link_token_create(self, req):
        self.requests.append(req)
        if self.fail_first and len(self.requests) == 1:
            raise _Err("INVALID_PRODUCT")
        return {"link_token": f"link-{len(self.requests)}"}


def _scope(db, test_user_id):
    from services import ledger_service
    return ledger_service.scope_for_user(db, test_user_id)


def test_expenses_link_token_requests_transactions_with_max_history(db, monkeypatch, test_user_id):
    rec = _Recorder()
    monkeypatch.setattr(plaid_service, "get_plaid_client_for_ledger", lambda db, ledger_id: rec)
    assert plaid_service.create_link_token(db, _scope(db, test_user_id)) == "link-1"
    req = rec.requests[0]
    assert req.transactions.days_requested == 730 == plaid_service.MAX_HISTORY_DAYS
    assert [str(p) for p in req.products] == ["transactions"]


def test_investments_link_token_requests_only_the_investments_product(db, monkeypatch, test_user_id):
    rec = _Recorder()
    monkeypatch.setattr(plaid_service, "get_plaid_client_for_ledger", lambda db, ledger_id: rec)
    plaid_service.create_link_token(db, _scope(db, test_user_id), purpose="investments")
    req = rec.requests[0]
    assert [str(p) for p in req.products] == ["investments"]
    assert getattr(req, "transactions", None) is None


def test_link_token_rejects_unknown_purpose(db, monkeypatch, test_user_id):
    monkeypatch.setattr(plaid_service, "get_plaid_client_for_ledger", lambda db, ledger_id: _Recorder())
    with pytest.raises(Exception) as exc:
        plaid_service.create_link_token(db, _scope(db, test_user_id), purpose="crypto")
    assert exc.value.status_code == 400


def test_update_mode_token_adds_investments_to_existing_item(db, monkeypatch, test_user_id):
    rec = _Recorder()
    monkeypatch.setattr(plaid_service, "get_plaid_client_for_item", lambda db, item: rec)
    item = _make_item(db, test_user_id, token="access-existing")
    plaid_service.create_link_token(db, _scope(db, test_user_id), item_id=item.id)
    req = rec.requests[0]
    assert req.access_token == "access-existing"
    assert [str(p) for p in req.additional_consented_products] == ["investments"]
    assert getattr(req, "products", None) in (None, [])  # update mode must not re-request products


def test_update_mode_rejects_disconnected_item(db, monkeypatch, test_user_id):
    rec = _Recorder()
    monkeypatch.setattr(plaid_service, "get_plaid_client_for_item", lambda db, item: rec)
    item = _make_item(db, test_user_id)
    item.access_token_encrypted = None
    item.status = "disconnected"
    db.commit()
    with pytest.raises(Exception) as exc:
        plaid_service.create_link_token(db, _scope(db, test_user_id), item_id=item.id)
    assert "disconnected" in str(exc.value.detail)
    assert rec.requests == []


# --------------------------------------------------------------------------
# Sync hardening
# --------------------------------------------------------------------------

def test_scheduler_retries_items_left_in_error(db, plaid, test_user_id):
    """An Item that failed once used to be skipped forever."""
    item = _make_item(db, test_user_id, purpose="expenses", status="error")
    item.last_error = "old transient failure"
    db.commit()
    _make_account(db, item, "chk", "Checking", investment=False, type_="checking")

    plaid_sync_service.run_plaid_sync_all()

    db.refresh(item)
    assert item.status == "active"
    assert item.last_error is None
    assert item.last_sync_at is not None


def test_scheduler_never_syncs_disconnected_items(db, plaid, test_user_id):
    item = _make_item(db, test_user_id, purpose="expenses", status="disconnected")
    item.access_token_encrypted = None
    db.commit()
    plaid.transactions_sync = lambda req: (_ for _ in ()).throw(AssertionError("synced a disconnected item"))
    plaid_sync_service.run_plaid_sync_all()  # must not raise or call Plaid


def test_manual_sync_allowed_for_errored_item(client, db, plaid, test_user_id):
    item = _make_item(db, test_user_id, purpose="expenses", status="error")
    _make_account(db, item, "chk", "Checking", investment=False, type_="checking")
    resp = client.post(f"/api/plaid/items/{item.id}/sync")
    assert resp.status_code == 200
    db.refresh(item)
    assert item.status == "active"


def test_pagination_mutation_restarts_from_original_cursor_without_duplicates(db, plaid, test_user_id):
    item = _make_item(db, test_user_id, purpose="expenses")
    item.cursor = "start"
    db.commit()
    _make_account(db, item, "chk", "Checking", investment=False, type_="checking")

    def txn(tid):
        return {"account_id": "chk", "transaction_id": tid, "amount": 1.0, "name": tid,
                "merchant_name": None, "date": date(2026, 8, 1), "personal_finance_category": None}

    calls = []

    def sync(req):
        cur = getattr(req, "cursor", None)
        calls.append(cur)
        if len(calls) == 1:  # page 1 fine
            return {"added": [txn("a")], "modified": [], "removed": [], "has_more": True, "next_cursor": "p2"}
        if len(calls) == 2:  # Plaid mutates the data under us mid-pagination
            raise _Err("TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION")
        if cur == "start":  # restart from the ORIGINAL cursor
            return {"added": [txn("a")], "modified": [], "removed": [], "has_more": True, "next_cursor": "p2b"}
        return {"added": [txn("b")], "modified": [], "removed": [], "has_more": False, "next_cursor": "final"}

    plaid.transactions_sync = sync
    result = plaid_sync_service.sync_item(db, item)

    assert calls[:3] == ["start", "p2", "start"]
    assert result["added"] == 2  # "a" was not double counted
    assert db.query(TransactionModel).count() == 2
    db.refresh(item)
    assert item.cursor == "final"


def test_pagination_restart_is_bounded(db, plaid, test_user_id):
    item = _make_item(db, test_user_id, purpose="expenses")
    _make_account(db, item, "chk", "Checking", investment=False, type_="checking")
    n = {"calls": 0}

    def always_mutating(req):
        n["calls"] += 1
        raise _Err("TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION")

    plaid.transactions_sync = always_mutating
    with pytest.raises(RuntimeError):
        plaid_sync_service.sync_item(db, item)
    assert n["calls"] == plaid_sync_service._MAX_PAGINATION_RESTARTS + 1


def test_plaid_client_applies_a_default_request_timeout(monkeypatch):
    """The SDK's default is no timeout, so a stalled bank would hang the
    sync thread forever. Stub the SDK's own call_api beneath our wrapper and
    check what actually reaches it."""
    from core import plaid_client

    seen = []
    monkeypatch.setattr(plaid_sdk.ApiClient, "call_api", lambda self, *a, **kw: seen.append(kw))
    monkeypatch.setattr(config, "PLAID_CLIENT_ID", "cid")
    monkeypatch.setattr(config, "PLAID_SECRET", "sec")
    api = plaid_client._build_client(("cid", "sec", "sandbox"))

    api.api_client.call_api("/x", "POST", _request_timeout=None)  # how generated endpoints call it
    api.api_client.call_api("/x", "POST", _request_timeout=5)      # an explicit value is respected
    assert seen[0]["_request_timeout"] == plaid_client._REQUEST_TIMEOUT
    assert seen[1]["_request_timeout"] == 5


# --------------------------------------------------------------------------
# Display data: cost-basis availability, undated gains, balance history
# --------------------------------------------------------------------------

def _sync_holdings(db, plaid, test_user_id, holdings, securities, balance=1000.0, type_="401k"):
    item = _make_item(db, test_user_id)
    acct = _make_account(db, item, "inv-1", "Acct", investment=True, type_=type_)
    plaid.accounts_get = lambda req: {"accounts": [_plaid_acct("inv-1", "investment", type_, balance)]}
    plaid.investments_holdings_get = lambda req: {"holdings": holdings, "securities": securities}
    plaid_sync_service.sync_item(db, item)
    return item, acct


def test_account_without_any_cost_basis_is_flagged_not_shown_as_zero_gain(client, db, plaid, test_user_id):
    """A 401k that reports no basis: gain is unknowable, not $0."""
    _sync_holdings(
        db, plaid, test_user_id,
        [_hold("inv-1", "s1", 100, 50.0, basis=None), _hold("inv-1", "s2", 10, 20.0, basis=None)],
        [_sec("s1", "VEXRX", "Vanguard Explorer"), _sec("s2", None, "Target 2055")],
    )
    assert {l.source for l in db.query(InvestmentLotModel)} == {"plaid_no_basis"}
    a = client.get("/api/investments").json()[0]
    assert a["basis_unavailable"] is True
    assert all(h["basis_known"] is False for h in a["holdings"])


def test_partial_basis_is_not_flagged_unavailable(client, db, plaid, test_user_id):
    _sync_holdings(
        db, plaid, test_user_id,
        [_hold("inv-1", "s1", 10, 100.0, basis=500.0), _hold("inv-1", "s2", 1, 1.0, basis=None)],
        [_sec("s1", "AAPL", "Apple"), _sec("s2", "SPAXX", "Cash", cash=True)],
    )
    a = client.get("/api/investments").json()[0]
    assert a["basis_unavailable"] is False
    by = {h["ticker"]: h for h in a["holdings"]}
    assert by["AAPL"]["basis_known"] is True and by["SPAXX"]["basis_known"] is False


def test_undated_gain_is_reported_when_positions_have_no_purchase_dates(client, db, plaid, test_user_id):
    """Gain exists (basis known) but there are no dates, so it can't be split
    short/long-term — it must surface as undated_gain, and YTD stays 0."""
    _sync_holdings(
        db, plaid, test_user_id,
        [_hold("inv-1", "s1", 10, 300.0, basis=2000.0)], [_sec("s1", "AAPL", "Apple")],
        balance=3000.0, type_="brokerage",
    )
    a = client.get("/api/investments").json()[0]
    assert a["gain"] == 1000.0
    assert a["undated_gain"] == 1000.0
    assert a["short_term_gain"] == 0.0 and a["long_term_gain"] == 0.0
    assert a["period_gain"] == 0.0


def test_synced_investment_balance_is_recorded_in_history(db, plaid, test_user_id):
    from models.balance_history import BalanceHistoryModel
    item, acct = _sync_holdings(
        db, plaid, test_user_id, [_hold("inv-1", "s1", 1, 100.0, basis=50.0)],
        [_sec("s1", "AAPL", "Apple")], balance=100.0,
    )
    rows = db.query(BalanceHistoryModel).filter_by(account_id=acct.id).all()
    assert [(r.balance, r.source) for r in rows] == [(100.0, "plaid")]

    plaid_sync_service.sync_item(db, item)  # unchanged balance -> no duplicate point
    assert db.query(BalanceHistoryModel).filter_by(account_id=acct.id).count() == 1

    plaid.accounts_get = lambda req: {"accounts": [_plaid_acct("inv-1", "investment", "401k", 120.0)]}
    plaid_sync_service.sync_item(db, item)  # changed -> new point
    assert [r.balance for r in db.query(BalanceHistoryModel).filter_by(account_id=acct.id).order_by(BalanceHistoryModel.id)] == [100.0, 120.0]


def test_synced_checking_gets_balance_history_but_credit_cards_do_not(db, plaid, test_user_id):
    """Checking/savings count toward net worth so they accumulate a trend;
    cards are not part of net worth, so they don't."""
    from models.balance_history import BalanceHistoryModel
    item = _make_item(db, test_user_id, purpose="expenses")
    chk = _make_account(db, item, "chk", "Checking", investment=False, type_="checking")
    card = _make_account(db, item, "cc", "Card", investment=False, type_="credit card")
    plaid.accounts_get = lambda req: {"accounts": [
        _plaid_acct("chk", "depository", "checking", 55.0),
        _plaid_acct("cc", "credit", "credit card", 900.0),
    ]}
    plaid_sync_service.sync_item(db, item)
    assert [r.balance for r in db.query(BalanceHistoryModel).filter_by(account_id=chk.id)] == [55.0]
    assert db.query(BalanceHistoryModel).filter_by(account_id=card.id).count() == 0
