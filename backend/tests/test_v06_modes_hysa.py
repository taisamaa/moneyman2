"""v0.6: expense_mode's manual-auto switch, Ledger scoping, SPAXX->HYSA
carve-out, investment transactions and Auto-mode metrics.

Investment accounts used to have their OWN manual/auto switch here too,
mirroring expense_mode's — removed (see decisions.md / account_scope_
service.py): a hand-tracked investment account with no Plaid counterpart
(the textbook case is a spouse's 401k the household's brokerage can't
reach) vanished from the Ledger/net worth and became uneditable the moment
ANY other investment was Plaid-synced and the switch flipped to Auto.
Manual and synced investment accounts now always show together, gated only
per-account by whether THAT account itself is Plaid-synced.

Every Plaid call is faked.
"""
import json
from datetime import date, timedelta

import plaid as plaid_sdk
import pytest
from cryptography.fernet import Fernet

from core import config, plaid_crypto
from models.account import AccountModel
from models.balance_history import BalanceHistoryModel
from models.holding import HoldingModel
from models.investment_transaction import InvestmentTransactionModel
from models.plaid_item import PlaidItemModel
from models.user import UserModel
from services import plaid_sync_service
from services import ledger_service
from ledger_helpers import ledger_of


@pytest.fixture(autouse=True)
def _encryption_key(monkeypatch):
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())


@pytest.fixture
def plaid_configured(monkeypatch):
    monkeypatch.setattr(config, "PLAID_CLIENT_ID", "cid")
    monkeypatch.setattr(config, "PLAID_SECRET", "secret")


class _Err(plaid_sdk.ApiException):
    def __init__(self, code, status=400):
        super().__init__(status=status, reason=code)
        self.body = json.dumps({"error_code": code})


def _item(db, user_id, purpose, item_id, institution="Fidelity"):
    it = PlaidItemModel(
        user_id=user_id, ledger_id=ledger_of(user_id), item_id=item_id, institution_name=institution, purpose=purpose, status="active",
        access_token_encrypted=plaid_crypto.encrypt_token("tok-" + item_id),
    )
    db.add(it)
    db.commit()
    db.refresh(it)
    return it


def _acct(db, user_id, name, type_, *, item=None, plaid_id=None, investment=False, plaid_linked=False,
          liability=False, balance=0.0):
    a = AccountModel(
        user_id=user_id, ledger_id=ledger_of(user_id), name=name, type=type_, balance=balance, is_investment=investment, lot_driven=False,
        is_liability=liability, is_plaid_linked=plaid_linked,
        plaid_item_id=item.id if item else None, plaid_account_id=plaid_id,
    )
    db.add(a)
    db.flush()
    db.commit()
    db.refresh(a)
    return a


def _expense_mode(db, user_id, mode):
    """expense_mode is a LEDGER setting now (every member sees the same accounts)."""
    ledger_service.get_ledger(db, ledger_service.scope_for_user(db, user_id).ledger_id).expense_mode = mode
    db.commit()


def _paccount(pid, type_, subtype, current):
    return {"account_id": pid, "type": type_, "subtype": subtype, "balances": {"current": current}}


def _sec(sid, ticker, name, type_="equity", cash=False, close=10.0):
    return {"security_id": sid, "ticker_symbol": ticker, "name": name, "type": type_,
            "is_cash_equivalent": cash, "close_price": close}


def _hold(pid, sid, qty, price, basis=None):
    return {"account_id": pid, "security_id": sid, "quantity": qty, "institution_price": price,
            "institution_value": qty * price, "cost_basis": basis, "tax_lots": None}


@pytest.fixture
def plaid(fake_plaid_client):
    fake_plaid_client.transactions_sync = lambda req: {
        "added": [], "modified": [], "removed": [], "has_more": False, "next_cursor": "c"}
    fake_plaid_client.accounts_get = lambda req: {"accounts": []}
    fake_plaid_client.investments_transactions_get = lambda req: {
        "investment_transactions": [], "securities": [], "total_investment_transactions": 0}
    return fake_plaid_client


# ---------------------------------------------------------------------------
# Ledger scoping across all four (expense × investment) combinations
# ---------------------------------------------------------------------------

@pytest.fixture
def world(db, test_user_id):
    """One of every kind of account."""
    exp = _item(db, test_user_id, "expenses", "i-exp", "Chase")
    inv = _item(db, test_user_id, "investments", "i-inv")
    return {
        "manual_cash": _acct(db, test_user_id, "Manual Savings", "Savings", balance=1000),
        "manual_invest": _acct(db, test_user_id, "Manual Brokerage", "Stocks", investment=True, balance=500),
        "plaid_checking": _acct(db, test_user_id, "Chase Checking", "checking", item=exp, plaid_id="chk",
                                plaid_linked=True, balance=11600),
        "plaid_card": _acct(db, test_user_id, "Chase Card", "credit card", item=exp, plaid_id="cc",
                            plaid_linked=True, balance=400),
        "plaid_invest": _acct(db, test_user_id, "Joint WROS", "Stocks", item=inv, plaid_id="inv",
                              investment=True, balance=200000),
        "plaid_hysa": _acct(db, test_user_id, "Fidelity HYSA", "HYSA", item=inv, plaid_id="inv:cash",
                            balance=25000),
    }


def _visible(client, world):
    ids = {a["id"]: a["ledger_visible"] for a in client.get("/api/accounts").json()}
    return {name for name, acct in world.items() if ids[acct.id]}


def test_every_cash_and_investment_account_counts_and_cards_never_do(client, db, test_user_id, world):
    """v0.13.0: no ledger-wide mode. A bank-linked cash account is real money and counts like any other, synced or switched to By hand;
    investments always count; a synced card or loan never does."""
    visible = _visible(client, world)
    assert visible == {"manual_cash", "plaid_checking", "manual_invest", "plaid_invest", "plaid_hysa"}
    assert "plaid_card" not in visible
    client.post(f"/api/accounts/{world['plaid_checking'].id}/sync/pause")    # by hand: still money in the bank
    assert "plaid_checking" in _visible(client, world)


@pytest.mark.parametrize("subtype", ["auto", "home equity", "business", "commercial", "construction", "consumer", "overdraft", "other",
                                     "loan", "mortgage", "student", "line of credit"])
def test_no_kind_of_synced_loan_counts_as_money(client, db, test_user_id, world, subtype):
    """A synced account keeps only Plaid's subtype, and several loan subtypes do not say "loan"."""
    item = db.get(PlaidItemModel, world["plaid_checking"].plaid_item_id)
    loan = _acct(db, test_user_id, "Some Loan", subtype, item=item, plaid_id="loan", plaid_linked=True, balance=23000)
    world["loan"] = loan
    assert "loan" not in _visible(client, world)
    assert client.get("/api/accounts/net-worth-breakdown").json()["cash"] == 1000 + 11600 + 25000


def test_net_worth_history_ends_at_the_visible_accounts_total(client, db, test_user_id, world):
    _expense_mode(db, test_user_id, "plaid")
    for name in ("manual_cash", "plaid_checking", "plaid_invest", "plaid_hysa"):
        a = world[name]
        db.add(BalanceHistoryModel(user_id=test_user_id, account_id=a.id, balance=a.balance, source="plaid"))
    db.commit()
    points = client.get("/api/accounts/net-worth-history").json()["points"]
    # manual_invest has no explicit BalanceHistoryModel row above, but it's
    # always ledger-visible now, and get_net_worth_history synthesizes a
    # "now" point from an account's live balance when it has no history —
    # so its 500 counts too, same as if it had been in the loop above.
    assert points[-1]["net_worth"] == 1000 + 500 + 11600 + 200000 + 25000


# ---------------------------------------------------------------------------
# Investment accounts: no more global mode — manual and synced coexist,
# gated only per-account by whether THAT account is Plaid-synced
# ---------------------------------------------------------------------------

def test_investment_mode_endpoint_was_removed(client):
    """Deliberately gone, not just deprecated-but-working — there's no
    setting left for it to read or write (see account_scope_service.py)."""
    assert client.get("/api/plaid/investment-mode").status_code == 404
    # 405, not 404, when the SPA static-file mount is present (main.py only
    # mounts it when backend/web_app/ exists, e.g. a real deployment or a
    # dev tree with a leftover `flutter build web` output): the mount's own
    # GET/HEAD-only route still path-matches "/", so an unmatched PUT gets
    # "method not allowed" from Starlette's router before ever reaching a
    # real 404 — same routing quirk as test_admin_ops's traversal test.
    # Either status proves the same thing: no working PUT handler remains.
    assert client.put("/api/plaid/investment-mode", json={"mode": "plaid"}).status_code in (404, 405)


def test_invest_tab_shows_manual_and_synced_accounts_together(client, db, test_user_id, world):
    names = {a["name"] for a in client.get("/api/investments").json()}
    assert names == {"Manual Brokerage", "Joint WROS"}
    for a in client.get("/api/investments").json():
        assert a["is_plaid_synced"] == (a["name"] == "Joint WROS")


def test_manual_investing_always_works_alongside_synced_accounts(client, db, test_user_id, world):
    """The presence of a Plaid-synced investment (or the old global 'Auto'
    mode) must never block hand-entry on a DIFFERENT, manual account — each
    account is gated only by its own plaid_account_id."""
    manual = world["manual_invest"]
    assert client.post(f"/api/investments/{manual.id}/lots", json={
        "ticker": "AAPL", "shares": 1, "price_per_share": 1, "acquired_on": "2024-01-01"}).status_code == 201
    assert client.post(f"/api/investments/{manual.id}/contributions", json={
        "amount": 100, "on": "2024-01-01", "splits": [{"ticker": "AAPL", "pct": 100}]}).status_code == 201
    assert client.post(f"/api/investments/{manual.id}/tracking", json={"is_investment": True}).status_code == 200
    assert client.post("/api/accounts", json={
        "name": "Hand Brokerage", "type": "Stocks", "balance": 1, "is_investment": True}).status_code == 201


def test_synced_investment_accounts_stay_read_only_per_account(client, world):
    """The flip side: a Plaid-synced account is still correctly rejected for
    hand-entry — that protection is per-account (reject_if_plaid_synced),
    not the removed global mode, so it must still hold on its own."""
    synced = world["plaid_invest"]
    assert client.post(f"/api/investments/{synced.id}/lots", json={
        "ticker": "AAPL", "shares": 1, "price_per_share": 1, "acquired_on": "2024-01-01"}).status_code == 400
    assert client.post(f"/api/investments/{synced.id}/contributions", json={
        "amount": 100, "on": "2024-01-01", "splits": [{"ticker": "AAPL", "pct": 100}]}).status_code == 400
    assert client.post(f"/api/investments/{synced.id}/tracking", json={"is_investment": False}).status_code == 400


def test_deposit_into_a_synced_account_is_rejected(client, world):
    resp = client.post(f"/api/accounts/{world['plaid_checking'].id}/deposit", json={"amount": 100})
    assert resp.status_code == 400


# ---------------------------------------------------------------------------
# SPAXX -> HYSA carve-out
# ---------------------------------------------------------------------------

def _brokerage_sync(db, plaid, test_user_id, holdings, securities, subtype="brokerage", total=220000.0):
    item = _item(db, test_user_id, "investments", "i-fid")
    acct = _acct(db, test_user_id, "Joint WROS ••6597", "Stocks", item=item, plaid_id="inv-1",
                 investment=True, balance=total)
    plaid.accounts_get = lambda req: {"accounts": [_paccount("inv-1", "investment", subtype, total)]}
    plaid.investments_holdings_get = lambda req: {"holdings": holdings, "securities": securities}
    return item, acct


def test_taxable_brokerage_spaxx_becomes_a_hysa_account(db, plaid, test_user_id):
    item, acct = _brokerage_sync(
        db, plaid, test_user_id,
        [_hold("inv-1", "s1", 10, 200.0, 1500.0), _hold("inv-1", "cash", 25000.0, 1.0)],
        [_sec("s1", "AAPL", "Apple"), _sec("cash", "SPAXX", "Fidelity Government Money Market", "cash", True, 1.0)],
        total=27000.0,
    )
    plaid_sync_service.sync_item(db, item)

    tickers = [h.ticker for h in db.query(HoldingModel).filter_by(account_id=acct.id)]
    assert tickers == ["AAPL"]                                  # SPAXX isn't a holding any more

    hysa = db.query(AccountModel).filter(AccountModel.plaid_account_id == "inv-1:cash").one()
    assert (hysa.type, hysa.balance) == ("HYSA", 25000.0)
    assert hysa.is_investment is False and hysa.is_plaid_linked is False
    assert hysa.name == "Fidelity HYSA"
    assert hysa.plaid_item_id == item.id and hysa.user_id == test_user_id

    db.refresh(acct)
    assert acct.balance == 2000.0                                # 27,000 − 25,000: nothing counted twice
    assert hysa.ledger_id == acct.ledger_id  # the cash account lives in the brokerage's ledger
    assert [r.balance for r in db.query(BalanceHistoryModel).filter_by(account_id=hysa.id)] == [25000.0]


def test_hysa_is_idempotent_and_tracks_the_cash_balance(db, plaid, test_user_id):
    item, acct = _brokerage_sync(
        db, plaid, test_user_id, [_hold("inv-1", "cash", 25000.0, 1.0)],
        [_sec("cash", "SPAXX", "MM", "cash", True, 1.0)], total=25000.0,
    )
    plaid_sync_service.sync_item(db, item)
    plaid_sync_service.sync_item(db, item)
    assert db.query(AccountModel).filter(AccountModel.plaid_account_id == "inv-1:cash").count() == 1

    plaid.accounts_get = lambda req: {"accounts": [_paccount("inv-1", "investment", "brokerage", 26000.0)]}
    plaid.investments_holdings_get = lambda req: {
        "holdings": [_hold("inv-1", "cash", 26000.0, 1.0)], "securities": [_sec("cash", "SPAXX", "MM", "cash", True)]}
    plaid_sync_service.sync_item(db, item)
    hysa = db.query(AccountModel).filter(AccountModel.plaid_account_id == "inv-1:cash").one()
    assert hysa.balance == 26000.0
    assert [r.balance for r in db.query(BalanceHistoryModel).filter_by(account_id=hysa.id).order_by(BalanceHistoryModel.id)] \
        == [25000.0, 26000.0]


def test_a_holdings_failure_cannot_double_count_the_carved_out_cash(db, plaid, test_user_id):
    item, acct = _brokerage_sync(
        db, plaid, test_user_id, [_hold("inv-1", "cash", 25000.0, 1.0), _hold("inv-1", "s1", 10, 100.0, 500.0)],
        [_sec("cash", "SPAXX", "MM", "cash", True), _sec("s1", "AAPL", "Apple")], total=26000.0,
    )
    plaid_sync_service.sync_item(db, item)
    db.refresh(acct)
    assert acct.balance == 1000.0

    def boom(req):
        raise _Err("INTERNAL_SERVER_ERROR", 500)

    plaid.investments_holdings_get = boom       # holdings step fails on the next sync…
    plaid_sync_service.sync_item(db, item)
    db.refresh(acct)
    assert acct.balance == 1000.0               # …the brokerage still excludes the HYSA's cash


def test_retirement_accounts_keep_their_money_market_fund(db, plaid, test_user_id):
    item, acct = _brokerage_sync(
        db, plaid, test_user_id, [_hold("inv-1", "cash", 0.09, 1.0)],
        [_sec("cash", "SPAXX", "MM", "cash", True)], subtype="roth", total=8000.0,
    )
    plaid_sync_service.sync_item(db, item)
    assert [h.ticker for h in db.query(HoldingModel).filter_by(account_id=acct.id)] == ["SPAXX"]
    assert db.query(AccountModel).filter(AccountModel.plaid_account_id == "inv-1:cash").count() == 0


def test_hysa_name_collision_gets_disambiguated(db, plaid, test_user_id):
    _acct(db, test_user_id, "Fidelity HYSA", "HYSA", balance=1)     # user already has one by hand
    item, acct = _brokerage_sync(
        db, plaid, test_user_id, [_hold("inv-1", "cash", 100.0, 1.0)],
        [_sec("cash", "SPAXX", "MM", "cash", True)], total=100.0,
    )
    plaid_sync_service.sync_item(db, item)
    names = [a.name for a in db.query(AccountModel).filter(AccountModel.plaid_account_id == "inv-1:cash")]
    assert names == ["Fidelity HYSA (Joint WROS ••6597)"]


def test_hysa_is_read_only(client, db, plaid, test_user_id):
    item, _ = _brokerage_sync(
        db, plaid, test_user_id, [_hold("inv-1", "cash", 100.0, 1.0)],
        [_sec("cash", "SPAXX", "MM", "cash", True)], total=100.0,
    )
    plaid_sync_service.sync_item(db, item)
    hysa = db.query(AccountModel).filter(AccountModel.plaid_account_id == "inv-1:cash").one()
    assert client.put(f"/api/accounts/{hysa.id}", json={"name": "Renamed"}).status_code == 400


# ---------------------------------------------------------------------------
# Investment transactions -> HYSA activity + Auto-mode insights
# ---------------------------------------------------------------------------

def _itxn(tid, account, type_, subtype, amount, security=None, qty=None, price=None, day=None, name="x"):
    return {"investment_transaction_id": tid, "account_id": account, "security_id": security,
            "date": day or date.today(), "name": name, "quantity": qty, "amount": amount, "price": price,
            "type": type_, "subtype": subtype}


def test_investment_transactions_sync_dedupes_and_pages(db, plaid, test_user_id):
    item, acct = _brokerage_sync(
        db, plaid, test_user_id, [_hold("inv-1", "s1", 1, 10.0, 5.0)], [_sec("s1", "AAPL", "Apple")], total=10.0)
    calls = []

    def txns(req):
        calls.append(req.options.offset)
        page1 = [_itxn("t1", "inv-1", "buy", "buy", 100.0, "s1", 1, 100.0),
                 _itxn("t2", "inv-1", "cash", "dividend", -5.0)]
        page2 = [_itxn("t3", "inv-1", "cash", "contribution", -500.0)]
        batch = page1 if req.options.offset == 0 else page2
        return {"investment_transactions": batch, "securities": [_sec("s1", "AAPL", "Apple")],
                "total_investment_transactions": 3}

    plaid.investments_transactions_get = txns
    plaid_sync_service.sync_item(db, item)
    plaid_sync_service.sync_item(db, item)       # again: nothing duplicated
    assert calls[:2] == [0, 2]                   # second page requested at the right offset
    assert db.query(InvestmentTransactionModel).count() == 3
    assert db.query(InvestmentTransactionModel).filter_by(plaid_transaction_id="t1").one().ticker == "AAPL"


def test_transaction_history_failure_never_undoes_the_holdings_sync(db, plaid, test_user_id):
    item, acct = _brokerage_sync(
        db, plaid, test_user_id, [_hold("inv-1", "s1", 1, 10.0, 5.0)], [_sec("s1", "AAPL", "Apple")], total=10.0)

    def boom(req):
        raise _Err("INTERNAL_SERVER_ERROR", 500)

    plaid.investments_transactions_get = boom
    plaid_sync_service.sync_item(db, item)       # must not raise
    db.refresh(item)
    assert item.status == "active" and item.investments_status == "ok"
    assert "transaction history failed" in item.investments_error
    assert db.query(HoldingModel).count() == 1


def test_hysa_activity_lists_sweep_buys_and_sells(client, db, plaid, test_user_id):
    item, acct = _brokerage_sync(
        db, plaid, test_user_id,
        [_hold("inv-1", "cash", 25000.0, 1.0), _hold("inv-1", "s1", 1, 10.0, 5.0)],
        [_sec("cash", "SPAXX", "MM", "cash", True, 1.0), _sec("s1", "AAPL", "Apple")], total=25010.0)
    d = date.today()
    plaid.investments_transactions_get = lambda req: {
        "investment_transactions": [
            _itxn("a", "inv-1", "buy", "buy", 0, "cash", 1000.0, 1.0, d, "YOU BOUGHT SPAXX"),
            _itxn("b", "inv-1", "sell", "sell", 0, "cash", 400.0, 1.0, d - timedelta(days=1), "YOU SOLD SPAXX"),
            _itxn("c", "inv-1", "buy", "buy", 100.0, "s1", 1, 100.0, d, "BOUGHT AAPL"),      # not cash-sweep
            _itxn("e", "inv-1", "cash", "dividend", -3.0, None, None, None, d, "DIVIDEND"),  # no double count
        ],
        "securities": [_sec("cash", "SPAXX", "MM", "cash", True), _sec("s1", "AAPL", "Apple")],
        "total_investment_transactions": 4,
    }
    plaid_sync_service.sync_item(db, item)
    hysa = db.query(AccountModel).filter(AccountModel.plaid_account_id == "inv-1:cash").one()
    rows = client.get(f"/api/accounts/{hysa.id}/activity").json()
    assert [(r["description"], r["amount"], r["kind"]) for r in rows] == [
        ("YOU BOUGHT SPAXX", 1000.0, "deposit"), ("YOU SOLD SPAXX", -400.0, "withdrawal")]
    # any other account has no cash activity
    assert client.get(f"/api/accounts/{acct.id}/activity").json() == []


def test_auto_insights_allocation_dividends_and_contributions(client, db, plaid, test_user_id):
    item, acct = _brokerage_sync(
        db, plaid, test_user_id,
        [_hold("inv-1", "s1", 10, 100.0, 500.0), _hold("inv-1", "s2", 10, 300.0, 2000.0),
         _hold("inv-1", "s3", 20, 50.0, None)],
        [_sec("s1", "AAPL", "Apple", "equity"), _sec("s2", "VOO", "Vanguard 500", "etf"),
         _sec("s3", "BND", "Bond fund", "mutual fund")], total=5000.0)
    today, last_year = date.today(), date(date.today().year - 1, 1, 1)
    plaid.investments_transactions_get = lambda req: {
        "investment_transactions": [
            _itxn("d1", "inv-1", "cash", "dividend", -20.0, day=today),
            _itxn("d2", "inv-1", "cash", "interest", -5.0, day=today),
            _itxn("d3", "inv-1", "cash", "dividend", -99.0, day=last_year),           # outside both windows
            _itxn("c1", "inv-1", "cash", "contribution", -1000.0, day=today),
            _itxn("w1", "inv-1", "cash", "withdrawal", 300.0, day=today),
            _itxn("f1", "inv-1", "fee", "account fee", 10.0, day=today),              # ignored
        ], "securities": [], "total_investment_transactions": 6}
    plaid_sync_service.sync_item(db, item)

    d = client.get("/api/investments/insights").json()
    assert {a["label"]: a["value"] for a in d["allocation"]} == {"ETFs": 3000.0, "Mutual funds": 1000.0, "Stocks": 1000.0}
    assert d["allocation"][0]["label"] == "ETFs" and d["allocation"][0]["pct"] == 60.0
    assert d["dividends_ytd"] == 25.0 and d["dividends_12m"] == 25.0
    assert d["net_contributions_ytd"] == 700.0          # +1000 contribution −300 withdrawal
    assert d["have_transactions"] is True


def test_auto_insights_are_empty_not_an_error_with_nothing_synced(client):
    d = client.get("/api/investments/insights").json()
    assert d["allocation"] == [] and d["dividends_ytd"] == 0 and d["have_transactions"] is False


# ---------------------------------------------------------------------------
# Item purpose: investments Items don't pull expense transactions
# ---------------------------------------------------------------------------

def test_investments_item_never_calls_transactions_sync(db, plaid, test_user_id):
    item, _ = _brokerage_sync(db, plaid, test_user_id, [], [], total=1.0)

    def must_not_run(req):
        raise AssertionError("expense transaction sync ran for an investments Item")

    plaid.transactions_sync = must_not_run
    result = plaid_sync_service.sync_item(db, item)
    assert result["added"] == 0
    db.refresh(item)
    assert item.status == "active" and item.last_sync_at is not None


def test_investments_item_fails_loudly_if_accounts_cant_be_fetched(db, plaid, test_user_id):
    item, _ = _brokerage_sync(db, plaid, test_user_id, [], [], total=1.0)

    def boom(req):
        raise _Err("INTERNAL_SERVER_ERROR", 500)

    plaid.accounts_get = boom
    with pytest.raises(RuntimeError):
        plaid_sync_service.sync_item(db, item)


def test_exchange_stores_the_purpose_and_lists_expose_it(client, db, monkeypatch, plaid):
    from services import plaid_service

    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())
    plaid.item_public_token_exchange = lambda req: {"access_token": "a-tok", "item_id": "it-9"}
    resp = client.post("/api/plaid/exchange_public_token", json={
        "public_token": "p", "institution_name": "Robinhood", "purpose": "investments"})
    assert resp.status_code == 200, resp.text
    assert resp.json()["item"]["purpose"] == "investments"
    assert [i["purpose"] for i in client.get("/api/plaid/items").json()] == ["investments"]


def test_hysa_activity_resolves_tickers_from_the_holdings_securities(client, db, plaid, test_user_id):
    """If Plaid doesn't repeat a security in the transactions response, the
    ticker is still resolved from the holdings response — otherwise the HYSA
    would silently show no activity."""
    item, acct = _brokerage_sync(
        db, plaid, test_user_id, [_hold("inv-1", "cash", 25000.0, 1.0)],
        [_sec("cash", "SPAXX", "MM", "cash", True, 1.0)], total=25000.0)
    plaid.investments_transactions_get = lambda req: {
        "investment_transactions": [_itxn("a", "inv-1", "buy", "buy", 0, "cash", 500.0, 1.0, name="YOU BOUGHT SPAXX")],
        "securities": [],                       # deliberately empty
        "total_investment_transactions": 1,
    }
    plaid_sync_service.sync_item(db, item)
    hysa = db.query(AccountModel).filter(AccountModel.plaid_account_id == "inv-1:cash").one()
    assert [(r["description"], r["amount"]) for r in client.get(f"/api/accounts/{hysa.id}/activity").json()] \
        == [("YOU BOUGHT SPAXX", 500.0)]
