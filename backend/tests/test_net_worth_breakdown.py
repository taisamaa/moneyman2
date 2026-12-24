"""GET /api/accounts/net-worth-breakdown: cash / investments / debt split of
the same accounts and total the Ledger's net-worth figure already uses."""
from ledger_helpers import ledger_of


def _account(client, name, type_, balance, **kw):
    resp = client.post("/api/accounts", json={
        "name": name, "type": type_, "balance": balance, **kw,
    })
    assert resp.status_code == 201, resp.text
    return resp.json()


def _breakdown(client):
    resp = client.get("/api/accounts/net-worth-breakdown")
    assert resp.status_code == 200, resp.text
    return resp.json()


def test_breakdown_splits_cash_investments_and_debt(client, db):
    from models.account import AccountModel
    _account(client, "Checking", "Checking", 1500.0)
    _account(client, "Brokerage", "Stocks", 20000.0, is_investment=True)
    card = _account(client, "Credit Card", "Credit Card", 0.0, is_liability=True, opening_balance=400.0)
    # A liability's balance is derived (opening_balance minus its transactions,
    # see recompute_liability_balance) — none posted yet, so set it directly
    # rather than exercising that unrelated machinery here.
    db.query(AccountModel).filter_by(id=card["id"]).update({"balance": 400.0})
    db.commit()

    d = _breakdown(client)
    assert d["cash"] == 1500.0
    assert d["investments"] == 20000.0
    assert d["debt"] == 400.0
    assert d["net_worth"] == 1500.0 + 20000.0 - 400.0


def test_breakdown_is_empty_with_no_accounts(client):
    assert _breakdown(client) == {"cash": 0.0, "investments": 0.0, "debt": 0.0, "net_worth": 0.0}


def test_breakdown_counts_a_bank_linked_cash_account(client, db, test_user_id):
    from models.account import AccountModel
    _account(client, "Checking", "Checking", 500.0)
    a = AccountModel(user_id=test_user_id, ledger_id=ledger_of(test_user_id), name="Chase Checking", type="checking", balance=99999.0,
                     is_plaid_linked=True, plaid_account_id="plaid-acc-1")
    db.add(a); db.commit()

    d = _breakdown(client)
    assert d["cash"] == 500.0 + 99999.0  # v0.13.0: a bank-linked cash account is real money and counts (there is no hiding mode)


def test_breakdown_matches_net_worth_history_latest_point(client):
    """Same accounts, same total — the number a user sees on the hero and on
    this new breakdown card must never disagree."""
    _account(client, "Checking", "Checking", 1000.0)
    _account(client, "Brokerage", "Stocks", 5000.0, is_investment=True)

    hist = client.get("/api/accounts/net-worth-history").json()["points"]
    d = _breakdown(client)
    assert hist[-1]["net_worth"] == d["net_worth"]


def test_breakdown_sums_multiple_investment_accounts(client):
    _account(client, "Roth IRA", "Roth IRA", 10000.0, is_investment=True)
    _account(client, "Taxable Brokerage", "Stocks", 30000.0, is_investment=True)

    d = _breakdown(client)
    assert d["investments"] == 40000.0
