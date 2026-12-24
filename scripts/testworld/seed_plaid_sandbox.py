"""Link REAL Plaid Sandbox data into a running MoneyMan backend, through the app's own routes, so the actual sync code (not a simulation) is
what fills the Invest tab. A companion to seed_test_world.py, which builds a similar household without Plaid.

Plaid retired its standalone Development environment: the only free place to test is Sandbox, with Sandbox keys from
https://dashboard.plaid.com (Developers > Keys). Start an empty world that holds the same keys, then run this:

    SANDBOX_CLIENT_ID=... SANDBOX_SECRET=... scripts/test_world.sh reset-sandbox
    SANDBOX_CLIENT_ID=... SANDBOX_SECRET=... MONEYMAN_PASSWORD='TestWorld!ChangeMe1' python3 scripts/testworld/seed_plaid_sandbox.py

(MONEYMAN_URL and MONEYMAN_USER default to http://localhost:2224 and admin.) A Plaid item only works with the keys that created it, so the
backend and this script must use the same Sandbox keys. Nothing here is written to disk: the keys live in the environment only.

It uses Plaid's `user_custom` sandbox user, which lets the caller script the accounts. Things learned the hard way about that user:
  - Every investment transaction needs "currency", or Plaid answers INVALID_CREDENTIALS for the whole user.
  - A cash row's quantity is its dollars with price 1, and the SIGN decides the direction: negative = money arriving (deposit,
    contribution, dividend, interest), positive = money leaving (withdrawal). Plaid derives the subtype from it.
  - Every investment account of one scripted user gets the same investment-transaction list, so each investment account is linked as
    its own item (and the bank accounts are one item) to keep the data separate.
  - Plaid replaces a security's name with the real one for a real ticker.

What it makes (all dates relative to today), as 6 items:
  bank            Checking (pay, rent, bills, spread cases, wires and ACH to the brokerages, a bank-to-bank transfer, decoys), Savings, a card
  Fidelity-like   a cash sweep, a split buy, a dividend and its reinvestment, interest
  Schwab-like     money market fund, T-bill ETF, dividend ETF; money arrives from checking worded as "MONEYLINK"
  401k            a contribution as a fund purchase every two weeks
  Roth IRA        monthly contributions and a conversion in
  Traditional IRA the conversion out
"""
import json
import os
import sys
import urllib.error
import urllib.request
from datetime import date, timedelta

PLAID = "https://sandbox.plaid.com"
CLIENT_ID, SECRET = os.environ.get("SANDBOX_CLIENT_ID"), os.environ.get("SANDBOX_SECRET")
BASE = os.environ.get("MONEYMAN_URL", "http://localhost:2224").rstrip("/")
if not (CLIENT_ID and SECRET):
    sys.exit("Set SANDBOX_CLIENT_ID and SANDBOX_SECRET (Plaid dashboard > Developers > Keys, the Sandbox secret).")

today = date.today()


def d(days_ago):
    return (today - timedelta(days=days_ago)).isoformat()


def post(url, body, token=None):
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json", **({"Authorization": f"Bearer {token}"} if token else {})})
    try:
        return json.load(urllib.request.urlopen(req))
    except urllib.error.HTTPError as e:
        sys.exit(f"{url} -> {e.code}\n{e.read().decode()}")


# ── building blocks ──────────────────────────────────────────────────────────

def security(ticker, name, kind, price):
    return {"ticker_symbol": ticker, "name": name, "type": kind, "close_price": price, "currency": "USD"}


def holding(ticker, name, kind, qty, price):
    return {"institution_price": price, "institution_price_as_of": d(1), "cost_basis": round(qty * price * 0.8, 2), "quantity": qty, "currency": "USD",
            "security": security(ticker, name, kind, price)}


def _tx(days_ago, name, type_, subtype, ticker=None, qty=0, price=0, kind="equity"):
    row = {"date": d(days_ago), "name": name, "quantity": qty, "price": price, "fees": 0, "type": type_, "subtype": subtype, "currency": "USD"}
    if ticker:
        row["security"] = security(ticker, name, kind, price)
    return row


def cash_in(days_ago, name, subtype, dollars, ticker=None, kind="equity"):
    """Money arriving in the account (deposit, contribution, dividend, interest): a NEGATIVE quantity at price 1."""
    return _tx(days_ago, name, "cash", subtype, ticker, -dollars, 1, kind)


def cash_out(days_ago, name, subtype, dollars):
    return _tx(days_ago, name, "cash", subtype, None, dollars, 1)


def buy(days_ago, name, ticker, qty, price, subtype="buy", kind="equity"):
    return _tx(days_ago, name, "buy", subtype, ticker, qty, price, kind)


def bank_tx(days_ago, description, amount):
    """Plaid's sign: positive = money leaving the account, negative = money arriving."""
    return {"date_transacted": d(days_ago), "date_posted": d(days_ago), "amount": amount, "description": description, "currency": "USD"}


def investment(name, subtype, balance, holdings, transactions):
    return {"type": "investment", "subtype": subtype, "starting_balance": balance, "meta": {"name": name}, "holdings": holdings, "investment_transactions": transactions}


# ── the household ────────────────────────────────────────────────────────────

BANK = [
    {"type": "depository", "subtype": "checking", "starting_balance": 6400, "meta": {"name": "Sandbox Checking"},
     "transactions": (
         [bank_tx(5 + 14 * i, "ACME CORP PAYROLL", -3250) for i in range(10)] +
         [bank_tx(33, "RENT OAK APARTMENTS", 2150), bank_tx(3, "RENT OAK APARTMENTS", 2150)] +
         [bank_tx(10 + 30 * i, "NETFLIX.COM", 15.49) for i in range(4)] +
         [bank_tx(36, "GEICO AUTO INSURANCE 6 MONTH", 1260)] +
         # money to brokerages, worded differently on purpose: only the amounts and dates line up with what arrives
         [bank_tx(63, "WIRE OUT 4471", 5000), bank_tx(20, "WIRE OUT 4502", 2000), bank_tx(21, "WIRE OUT 4503", 2000),
          bank_tx(25, "ACH SCHWAB MONEYLINK", 3000), bank_tx(12, "ZELLE PAYMENT TO ALEX", 700)] +
         # between the member's own banks, no "transfer" in the words
         [bank_tx(15, "REF 88213 TO 5531", 500)])},
    {"type": "depository", "subtype": "savings", "starting_balance": 18500, "meta": {"name": "Sandbox Savings"},
     "transactions": [bank_tx(14, "DEPOSIT REF 5531", -500), bank_tx(30, "INTEREST PAID", -61.2), bank_tx(60, "INTEREST PAID", -60.4)]},
    {"type": "credit", "subtype": "credit card", "starting_balance": 1100, "meta": {"name": "Sandbox Card"},
     "transactions": [bank_tx(50, "BEST BUY 65IN TV", 899), bank_tx(40, "BEST BUY RETURN", -899), bank_tx(45, "APPLE STORE MACBOOK AIR", 1899),
                      bank_tx(8, "WHOLE FOODS", 67.25), bank_tx(6, "TRADER JOES", 127.36), bank_tx(4, "SHELL OIL", 64.58)]},
]

FIDELITY = investment("Sandbox Fidelity Brokerage", "brokerage", 40000, [
    holding("QQQM", "Invesco NASDAQ 100 ETF", "etf", 150, 214.4), holding("NVDA", "NVIDIA Corp", "equity", 90, 182.15),
    holding("SGOV", "iShares 0-3 Month Treasury Bond ETF", "etf", 50, 100.5), holding("SPAXX", "Fidelity Government Cash Reserves", "cash", 5000, 1.0)], [
    cash_in(62, "Electronic Funds Transfer Received (Cash)", "deposit", 5000),
    buy(61, "YOU BOUGHT NVIDIA CORP", "NVDA", 10, 178.0), buy(61, "YOU BOUGHT NVIDIA CORP", "NVDA", 5, 178.2),
    cash_in(40, "DIVIDEND RECEIVED QQQM", "dividend", 40, "QQQM", "etf"), buy(40, "REINVESTMENT QQQM", "QQQM", 0.2, 200.0, kind="etf"),
    cash_in(19, "Electronic Funds Transfer Received (Cash)", "deposit", 2000)] +
    [cash_in(30 * k + 2, "INTEREST EARNED FDIC INSURED DEPOSIT", "interest", 18.4 + k) for k in range(5)])

SCHWAB = investment("Sandbox Schwab Brokerage", "brokerage", 12000, [
    holding("SWVXX", "Schwab Value Advantage Money Fund", "mutual fund", 3000, 1.0), holding("BIL", "SPDR Bloomberg 1-3 Month T-Bill ETF", "etf", 40, 91.5),
    holding("SCHD", "Schwab US Dividend Equity ETF", "etf", 120, 27.1)], [
    cash_in(24, "MONEYLINK DEPOSIT", "deposit", 3000), cash_in(18, "SCHD DIVIDEND", "dividend", 31.2, "SCHD", "etf")])

K401 = investment("Sandbox 401k", "401k", 90000, [holding("FXAIX", "Fidelity 500 Index Fund", "mutual fund", 400, 218.72)],
                  [buy(i * 14 + 3, "CONTRIBUTION", "FXAIX", 2, 225.0, subtype="contribution", kind="mutual fund") for i in range(20)])

ROTH = investment("Sandbox Roth IRA", "roth", 22000, [holding("VTI", "Vanguard Total Stock Market ETF", "etf", 80, 275.0)],
                  [cash_in(30 * k + 4, "CASH CONTRIBUTION CURRENT YEAR", "contribution", 500) for k in range(5)] +
                  [cash_in(100, "CONV FROM TRAD IRA", "deposit", 6000)])

TRAD = investment("Sandbox Traditional IRA", "ira", 31000, [holding("FXAIX", "Fidelity 500 Index Fund", "mutual fund", 140, 218.72)],
                  [cash_out(100, "CONV TO ROTH IRA", "withdrawal", 6000)])

# (what the app calls it, Plaid products, accounts, institution name shown in the app)
ITEMS = [("expenses", ["transactions"], BANK, "First Platypus Bank (Sandbox)")] + [
    ("investments", ["investments"], [a], f"{a['meta']['name']} (Sandbox)") for a in (FIDELITY, SCHWAB, K401, ROTH, TRAD)]

print("signing in to MoneyMan…")
tok = post(f"{BASE}/api/auth/login", {"username": os.environ.get("MONEYMAN_USER", "admin"), "password": os.environ["MONEYMAN_PASSWORD"]})["access_token"]
for purpose, products, accounts, institution_name in ITEMS:
    print(f"[{institution_name}] asking Plaid Sandbox for a public token…")
    pt = post(f"{PLAID}/sandbox/public_token/create", {
        "client_id": CLIENT_ID, "secret": SECRET, "institution_id": "ins_109508", "initial_products": products,
        "options": {"override_username": "user_custom", "override_password": json.dumps({"override_accounts": accounts})},
    })["public_token"]
    item = post(f"{BASE}/api/plaid/exchange_public_token", {"public_token": pt, "institution_id": "ins_109508", "institution_name": institution_name, "purpose": purpose}, tok)["item"]
    opts = json.load(urllib.request.urlopen(urllib.request.Request(f"{BASE}/api/plaid/items/{item['id']}/accounts", headers={"Authorization": f"Bearer {tok}"})))
    post(f"{BASE}/api/plaid/items/{item['id']}/accounts", {"plaid_account_ids": [o["plaid_account_id"] for o in opts]}, tok)
    print(f"[{institution_name}] synced:", post(f"{BASE}/api/plaid/items/{item['id']}/sync", {}, tok))
print("Done. Open the Invest tab: Savings, Retirement and Money flow now come from Plaid's Sandbox.")
