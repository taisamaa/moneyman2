"""Load the TEST WORLD into a MoneyMan database: an invented household whose banks and brokerages look exactly like what a Plaid sync
leaves behind, so every v0.14.0 screen (Spread, Recurring & spread, Savings, Sort accounts, Money flow, Retirement) can be driven on a
phone without real accounts or Plaid keys.

Run INSIDE the running backend container, once, on an empty database (scripts/test_world.sh does this):

    python testworld/seed_test_world.py  # inside the test container (scripts/test_world.sh does this)

Bank-side rows go in through the app's own HTTP API (so the real validation and bookkeeping run). Brokerage-side rows (Plaid's
investment transactions, holdings, lots, the carved cash account of a brokerage sweep, balance history) are written the way
services/plaid_investment_sync_service.py leaves them. Nothing here talks to Plaid. Everything is dated relative to today, so
the world is always "current".

What is in it, and what to look for on the phone, is in docs/TEST_WORLD.md.
"""
import os
import random
import sys
from datetime import date, datetime, timedelta

sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from fastapi.testclient import TestClient  # noqa: E402

import main  # noqa: E402
from core import security  # noqa: E402
from core.database import SessionLocal  # noqa: E402
from models.account import AccountModel  # noqa: E402
from models.balance_history import BalanceHistoryModel  # noqa: E402
from models.holding import HoldingModel  # noqa: E402
from models.investment_lot import InvestmentLotModel  # noqa: E402
from models.investment_transaction import InvestmentTransactionModel  # noqa: E402
from models.plaid_item import PlaidItemModel  # noqa: E402
from models.user import UserModel  # noqa: E402
from services import ledger_service  # noqa: E402

TODAY = date.today()
rng = random.Random(14)  # the same world every time


def d(days_ago: int) -> date:
    return TODAY - timedelta(days=days_ago)


def month_day(months_ago: int, day: int) -> date:
    """The given day of the month `months_ago` back; a day that has not happened yet this month is the same day last month (no future rows)."""
    y, m = TODAY.year, TODAY.month - months_ago
    while m <= 0:
        m += 12
        y -= 1
    out = date(y, m, min(day, 28))
    if out > TODAY:
        y, m = (y, m - 1) if m > 1 else (y - 1, 12)
        out = date(y, m, min(day, 28))
    return out


# ── the API client (the same calls the app makes) ───────────────────────────

db = SessionLocal()
admin = db.query(UserModel).order_by(UserModel.id.asc()).first()
if admin is None:
    sys.exit("No user yet: start the backend once with BOOTSTRAP_ADMIN_USERNAME/PASSWORD set, then run this.")
LEDGER = ledger_service.get_default_ledger(db)
if admin.must_change_password:  # a throw-away world: skip the first-sign-in password change a real install demands
    admin.must_change_password = False
    db.commit()
if os.environ.get("TEST_WORLD_SEED") == "none":  # a Sandbox-only world: just the admin, no simulated household
    print("Empty world ready (nothing simulated). Link Plaid Sandbox with scripts/testworld/seed_plaid_sandbox.py.")
    sys.exit(0)
api = TestClient(main.app)
api.headers.update({"Authorization": f"Bearer {security.create_access_token(admin.id)}"})

if db.query(AccountModel).filter(AccountModel.ledger_id == LEDGER.id, AccountModel.name == "Chase Checking").first():
    print("The test world is already loaded (scripts/test_world.sh reset starts it over).")
    sys.exit(0)

_cats = {c["name"]: c["id"] for kind in ("expense", "income") for c in api.get("/api/expenses/categories", params={"kind": kind}).json()}


def cat(*names):
    for n in names:
        if n in _cats:
            return _cats[n]
    return None


def ok(r):
    assert r.status_code in (200, 201), f"{r.request.method} {r.request.url} -> {r.status_code} {r.text}"
    return r.json()


def account(name, type_, balance=0.0, liability=False):
    return ok(api.post("/api/accounts", json={"name": name, "type": type_, "balance": balance, "is_liability": liability}))["id"]


def txn(acct, day, amount, desc, kind, category=None):
    body = {"account_id": acct, "date": day.isoformat(), "amount": abs(amount), "description": desc, "kind": kind}
    if category:
        body["category_id"] = category
    return ok(api.post("/api/expenses/transactions", json=body))["id"]


def retag(tid, kind):
    ok(api.patch(f"/api/expenses/transactions/{tid}", json={"kind": kind}))


# ── banks ────────────────────────────────────────────────────────────────────

chk = account("Chase Checking", "Checking", 6400)
card = account("Chase Sapphire", "Credit Card", 0, liability=True)
ally = account("Ally Savings", "HYSA", 18500)
print("banks…")

# paychecks, rent, bills, subscriptions, everyday spending: ten months back
for i in range(0, 300, 14):
    txn(chk, d(i + 3), 3250.00, "ACME CORP PAYROLL", "income", cat("Salary", "Paycheck", "Income"))
for m in range(0, 11):
    txn(chk, month_day(m, 1), 2150.00, "RENT OAK APARTMENTS", "expense", cat("Rent", "Housing"))
    txn(chk, month_day(m, 8), round(rng.uniform(60, 120), 2), "PG&E ELECTRIC", "expense", cat("Utilities", "Bills & Utilities"))
    txn(chk, month_day(m, 12), 15.49, "NETFLIX.COM", "expense", cat("Entertainment", "Subscriptions"))
    txn(chk, month_day(m, 20), 11.99, "SPOTIFY USA", "expense", cat("Entertainment", "Subscriptions"))
    txn(chk, month_day(m, 5), 49.00, "PLANET FITNESS", "expense", cat("Health & Fitness", "Fitness", "Health"))
    t = txn(chk, month_day(m, 25), 800.00, "CHASE CREDIT CRD AUTOPAY", "expense")
    retag(t, "billpay")
    txn(ally, month_day(m, 28), round(rng.uniform(55, 70), 2), "INTEREST PAID", "income", cat("Interest", "Income"))
for i in range(0, 300, 6):
    txn(card, d(i + 1), round(rng.uniform(18, 140), 2), rng.choice(["TRADER JOES", "WHOLE FOODS", "SAFEWAY"]), "expense", cat("Groceries"))
for i in range(0, 300, 9):
    txn(card, d(i + 2), round(rng.uniform(12, 85), 2), rng.choice(["CHIPOTLE", "BLUE BOTTLE COFFEE", "SWEETGREEN", "DOORDASH"]), "expense", cat("Dining", "Restaurants", "Food & Drink"))
for i in range(0, 300, 20):
    txn(card, d(i + 4), round(rng.uniform(30, 70), 2), "SHELL OIL", "expense", cat("Gas", "Transportation", "Transport"))
txn(chk, d(40), 35.50, "VENMO CASHOUT 9988", "income")
retag(ok(api.get("/api/expenses/transactions", params={"search": "VENMO CASHOUT", "limit": 1}))[0]["id"], "credit")

# spread cases (Non-monthly expenses)
print("spread cases…")
car_ins = txn(card, month_day(1, 3), 1260.00, "GEICO AUTO INSURANCE 6 MONTH", "expense", cat("Insurance", "Auto & Transport", "Transportation"))
ok(api.put(f"/api/spreads/{car_ins}", json={"start_month": month_day(1, 1).strftime("%Y-%m"), "months": 6}))
laptop = txn(card, month_day(2, 15), 1899.00, "APPLE STORE MACBOOK AIR", "expense", cat("Shopping", "Electronics"))
ok(api.put(f"/api/spreads/{laptop}", json={"start_month": month_day(2, 1).strftime("%Y-%m"), "months": 12}))
flight = txn(card, month_day(3, 20), 640.00, "UNITED AIRLINES", "expense", cat("Travel"))
ok(api.put(f"/api/spreads/{flight}", json={"start_month": month_day(3, 1).strftime("%Y-%m"), "months": 4}))
flight_refund = txn(card, month_day(2, 5), 210.00, "UNITED AIRLINES REFUND", "income")
retag(flight_refund, "credit")
ok(api.post(f"/api/spreads/{flight}/refund", json={"credit_id": flight_refund}))  # a partial refund: the spread shrinks by 210
tv = txn(card, month_day(2, 28), 899.00, "BEST BUY 65IN TV", "expense", cat("Shopping", "Electronics"))
ok(api.put(f"/api/spreads/{tv}", json={"start_month": month_day(2, 1).strftime("%Y-%m"), "months": 6}))
tv_refund = txn(card, month_day(1, 8), 899.00, "BEST BUY RETURN", "income")
retag(tv_refund, "credit")
ok(api.post(f"/api/spreads/{tv}/refund", json={"credit_id": tv_refund}))  # a full return: it vanishes from every month
txn(card, d(3), 640.00, "DELTA AIR LINES", "expense", cat("Travel"))  # un-spread and waiting for a decision, same size as the United flight
# yearly and quarterly charges the app should offer to spread (they were not)
for day in (month_day(13, 14), month_day(1, 14)):  # exactly a year apart
    txn(card, day, 119.00, "AAA MEMBERSHIP", "expense", cat("Insurance", "Auto & Transport"))
    txn(card, day - timedelta(days=2), 65.00, "COSTCO WHOLESALE MEMBERSHIP", "expense", cat("Shopping"))
for q in (9, 6, 3, 0):
    txn(chk, month_day(q, 2), 87.00, "STATE FARM RENTERS", "expense", cat("Insurance"))

# bank-to-bank moves, none of them worded "transfer" except the first
print("transfers…")
txn(chk, month_day(1, 5), 1000.00, "ONLINE TRANSFER TO SAV 4411", "expense")
txn(ally, month_day(1, 5), 1000.00, "ONLINE TRANSFER FROM CHK 7720", "income")
txn(chk, d(44), 500.00, "REF 88213 TO 5531", "expense")  # no 'transfer' anywhere: matched by amount and date alone
txn(ally, d(43), 500.00, "DEPOSIT REF 88213", "income")

# money going to brokerages: wording is whatever each bank prints
w1 = txn(chk, d(63), 5000.00, "WIRE OUT 4471", "expense")  # confirmed through the API below
txn(chk, d(21), 2000.00, "WIRE OUT 4502", "expense")
txn(chk, d(22), 2000.00, "WIRE OUT 4503", "expense")  # a decoy of the same amount one day earlier: reject it to see the app move on
txn(chk, d(2), 750.00, "ACH FID BKG SVC LLC", "expense")
txn(chk, d(13), 600.00, "ROBINHOOD DEBITS", "expense")
txn(chk, d(8), 3000.00, "SCHWAB BROKERAGE MONEYLINK", "expense")
txn(chk, d(30), 700.00, "ZELLE PAYMENT TO ALEX", "expense")  # a person, not a brokerage: nothing should match it

# ── brokerages, the way a Plaid sync leaves them ─────────────────────────────

print("brokerages…")


def plaid_item(institution, purpose):
    item = PlaidItemModel(user_id=admin.id, ledger_id=LEDGER.id, item_id=f"testworld-{institution.lower()}-{purpose}", institution_name=institution,
                          institution_id=f"ins_testworld_{institution.lower()}", purpose=purpose, status="active", health="healthy",
                          last_success_at=datetime.utcnow(), last_checked_at=datetime.utcnow())
    db.add(item)
    db.commit()
    return item


def broker_account(item, name, type_, plaid_suffix, *, carved_of=None):
    plaid_id = (f"{carved_of.plaid_account_id}:cash" if carved_of else f"testworld-{plaid_suffix}")
    a = AccountModel(user_id=admin.id, ledger_id=LEDGER.id, name=name, type=type_, balance=0.0, is_investment=carved_of is None, lot_driven=carved_of is None,
                     plaid_item_id=item.id, plaid_account_id=plaid_id)
    db.add(a)
    db.commit()
    db.refresh(a)
    return a


def holding(a, ticker, name, shares, price, security_type="equity"):
    h = HoldingModel(user_id=admin.id, account_id=a.id, ticker=ticker, name=name, manual_price=price, security_type=security_type, manual_price_at=datetime.utcnow())
    db.add(h)
    db.flush()
    db.add(InvestmentLotModel(user_id=admin.id, holding_id=h.id, shares=shares, price_per_share=price, source="plaid_no_basis"))
    a.balance = round((a.balance or 0.0) + shares * price, 2)
    db.commit()
    return h


_n = [0]


def itxn(a, day, type_, subtype, amount, name, ticker=None, quantity=None, price=None):
    _n[0] += 1
    db.add(InvestmentTransactionModel(user_id=admin.id, account_id=a.id, plaid_transaction_id=f"testworld-{_n[0]}", date=day, name=name, type=type_, subtype=subtype,
                                      ticker=ticker, amount=amount, quantity=quantity, price=price))
    db.commit()


def history(a, day, balance):
    db.add(BalanceHistoryModel(user_id=admin.id, account_id=a.id, balance=balance, recorded_at=datetime.combine(day, datetime.min.time()), source="plaid"))
    db.commit()


# Fidelity: a brokerage with a cash sweep (SPAXX), a 401k, a Roth IRA and a Traditional IRA that converts to the Roth
fid_item = plaid_item("Fidelity", "investments")
fid = broker_account(fid_item, "Fidelity Brokerage", "Stocks", "fid-brokerage")
holding(fid, "QQQM", "Invesco NASDAQ 100 ETF", 150, 214.40, "etf")
holding(fid, "NVDA", "NVIDIA Corp", 90, 182.15)
holding(fid, "AAPL", "Apple Inc", 40, 228.50)
holding(fid, "VTI", "Vanguard Total Stock Market ETF", 60, 335.20, "etf")
holding(fid, "SGOV", "iShares 0-3 Month Treasury Bond ETF", 50, 100.50, "etf")  # looks like cash: the app asks where it belongs
fid_cash = broker_account(fid_item, "Fidelity HYSA", "HYSA", "fid-brokerage", carved_of=fid)
fid_cash.balance = 48250.13
db.commit()

# what the wires bought, oldest cash first: WIRE OUT 4471 ($5,000, confirmed) bought NVDA in two orders and AAPL, leaving $1,500 cash
itxn(fid, d(62), "cash", "deposit", -5000.00, "Electronic Funds Transfer Received (Cash)")
itxn(fid, d(61), "buy", "buy", 1780.00, "YOU BOUGHT NVIDIA CORP", "NVDA", 10, 178.00)
itxn(fid, d(61), "buy", "buy", 891.00, "YOU BOUGHT NVIDIA CORP", "NVDA", 5, 178.20)  # a split order: one purchase, two lines
itxn(fid, d(60), "buy", "buy", 829.00, "YOU BOUGHT APPLE INC", "AAPL", 3, 276.33)
itxn(fid, d(60), "buy", "buy", 1500.00, "YOU BOUGHT FIDELITY GOVERNMENT CASH RESERVES", "SPAXX", 1500, 1.00)  # the sweep: not a purchase to count
itxn(fid, d(20), "cash", "deposit", -2000.00, "Electronic Funds Transfer Received (Cash)")  # WIRE OUT 4502 (a suggestion)
itxn(fid, d(1), "cash", "deposit", -750.00, "Electronic Funds Transfer Received (Cash)")  # ACH FID BKG SVC LLC (a suggestion)
itxn(fid, d(90), "cash", "deposit", -1234.00, "Electronic Funds Transfer Received (Cash)")  # from a stock sale elsewhere: matches no bank line
for i in range(0, 270, 30):
    itxn(fid, d(i + 5), "cash", "interest", -round(rng.uniform(150, 215), 2), "FIDELITY GOVERNMENT CASH RESERVES INTEREST", "SPAXX")
for i, ticker in ((40, "QQQM"), (130, "QQQM"), (80, "VTI"), (170, "VTI")):  # a dividend and its same-day reinvestment: one event, not two
    amt = round(rng.uniform(40, 90), 2)
    itxn(fid, d(i), "cash", "dividend", -amt, f"DIVIDEND RECEIVED {ticker}", ticker)
    itxn(fid, d(i), "buy", "dividend", amt, f"REINVESTMENT {ticker}", ticker, round(amt / 200, 4), 200.0)
history(fid, d(240), 41000.0)

k401 = broker_account(fid_item, "Fidelity 401k", "401k", "fid-401k")
holding(k401, "FXAIX", "Fidelity 500 Index Fund", 400, 218.72, "mutual fund")
holding(k401, "FSPSX", "Fidelity International Index Fund", 520, 51.40, "mutual fund")
k401.balance = 108185.33
db.commit()
for i in range(0, 430, 14):  # a paycheck contribution every other week, for over a year; the buy it paid for is a second line of the same event
    itxn(k401, d(i + 3), "cash", "contribution", -1153.85, "CONTRIBUTION")
    itxn(k401, d(i + 3), "buy", "contribution", 1153.85, "YOU BOUGHT FIDELITY 500 INDEX", "FXAIX", 5.27, 218.9)
history(k401, month_day(14, 1), 61200.0)  # Plaid saw it before last year: the 2025 view has numbers to show

roth = broker_account(fid_item, "Fidelity Roth IRA", "Roth IRA", "fid-roth")
holding(roth, "VOO", "Vanguard S&P 500 ETF", 22, 612.20, "etf")
roth.balance = 16056.20
db.commit()
for m in range(0, 8):
    itxn(roth, month_day(m, 13), "cash", "contribution", -583.33, "CONTRIBUTION")
itxn(roth, month_day(6, 20), "cash", "deposit", -6000.00, "ROTH CONVERSION IN")
history(roth, month_day(8, 13), 3200.0)  # linked in the middle of 2026: its start balance is the one the app has to ask for

trad = broker_account(fid_item, "Fidelity Traditional IRA", "Traditional IRA", "fid-trad")
holding(trad, "FXNAX", "Fidelity US Bond Index Fund", 1800, 11.89, "mutual fund")
trad.balance = 21400.0
db.commit()
itxn(trad, month_day(6, 20), "transfer", "transfer", 6000.00, "ROTH CONVERSION OUT")
history(trad, month_day(14, 1), 24000.0)

# Robinhood: stocks, its own dollar balance as a holding, and a Roth IRA; one deposit with no matching bank line is not in the world on purpose
rh_item = plaid_item("Robinhood", "investments")
rh = broker_account(rh_item, "Robinhood Individual", "Stocks", "rh-individual")
holding(rh, "TSLA", "Tesla Inc", 12, 412.50)
holding(rh, "PLTR", "Palantir Technologies", 80, 168.20)
holding(rh, "SOFI", "SoFi Technologies", 300, 31.40)
holding(rh, "USD", "U.S. Dollar", 2310, 1.00, "cash")  # Robinhood reports its cash as a holding: the app asks where it belongs
itxn(rh, d(12), "cash", "deposit", -600.00, "ACH Deposit")  # ROBINHOOD DEBITS (a suggestion)
itxn(rh, d(11), "buy", "buy", 412.50, "Market buy TSLA", "TSLA", 1, 412.50)
history(rh, d(200), 25000.0)
rh_roth = broker_account(rh_item, "Robinhood Roth IRA", "Roth IRA", "rh-roth")
holding(rh_roth, "VOO", "Vanguard S&P 500 ETF", 16, 612.20, "etf")
rh_roth.balance = 9880.0
db.commit()
itxn(rh_roth, month_day(10, 15), "cash", "contribution", -7000.00, "CONTRIBUTION")  # a lump sum, partway through the history
history(rh_roth, month_day(10, 15) - timedelta(days=1), 0.0)  # opened empty the day before the lump-sum contribution

# Schwab: a money market fund, a T-bill ETF, a CD and a stock (the rule 'Money market funds go to HYSA & cash' sorts only the first)
sw_item = plaid_item("Schwab", "investments")
sw = broker_account(sw_item, "Schwab Brokerage", "Stocks", "sw-brokerage")
holding(sw, "SWVXX", "Schwab Value Advantage Money Fund", 22300, 1.00, "mutual fund")
holding(sw, "SGOV", "iShares 0-3 Month Treasury Bond ETF", 99, 100.00, "etf")
holding(sw, "CD4427", "Bank CD 4.45% 2027", 10000, 1.00, "fixed income")
holding(sw, "SCHD", "Schwab US Dividend Equity ETF", 100, 28.20, "etf")
itxn(sw, d(6), "cash", "deposit", -3000.00, "MoneyLink Transfer")  # SCHWAB BROKERAGE MONEYLINK (a suggestion)
history(sw, d(150), 30000.0)

# Vanguard: an old rollover IRA with no activity Plaid can see: its growth is only what is typed
vg_item = plaid_item("Vanguard", "investments")
vg = broker_account(vg_item, "Vanguard Rollover IRA", "IRA", "vg-ira")
holding(vg, "VTSAX", "Vanguard Total Stock Market Index", 300, 148.60, "mutual fund")
holding(vg, "VBTLX", "Vanguard Total Bond Market Index", 800, 9.80, "mutual fund")
history(vg, d(120), 49000.0)

# the banks are linked too (Chase and Ally), so Settings shows linked items next to the brokerages
chase_item = plaid_item("Chase", "expenses")
for name in ("Chase Checking", "Chase Sapphire"):
    a = db.query(AccountModel).filter(AccountModel.ledger_id == LEDGER.id, AccountModel.name == name).one()
    a.plaid_item_id, a.plaid_account_id, a.is_plaid_linked = chase_item.id, f"testworld-{name.lower().replace(' ', '-')}", True  # what a bank sync sets
ally_item = plaid_item("Ally", "expenses")
a = db.query(AccountModel).filter(AccountModel.ledger_id == LEDGER.id, AccountModel.name == "Ally Savings").one()
a.plaid_item_id, a.plaid_account_id, a.is_plaid_linked = ally_item.id, "testworld-ally-savings", True
db.commit()

# ── through the API again: confirm one wire, type the numbers an app would be told ──

print("links and anchors…")
inv_dep = db.query(InvestmentTransactionModel).filter(InvestmentTransactionModel.account_id == fid.id, InvestmentTransactionModel.amount == -5000.00).one()
ok(api.post("/api/invest/flow/links", json={"out_txn_id": w1, "inv_txn_id": inv_dep.id}))
# the 401k's start-of-2026 balance and the Traditional IRA's are typed; the Roth IRA's and the Vanguard IRA's are left for the phone
ok(api.put("/api/invest/retirement/anchors", json={"account_id": k401.id, "year": TODAY.year, "start_balance": 72000.00}))
ok(api.put("/api/invest/retirement/anchors", json={"account_id": trad.id, "year": TODAY.year, "start_balance": 27000.00}))
ok(api.put("/api/invest/retirement/anchors", json={"account_id": k401.id, "year": TODAY.year - 1, "start_balance": 61200.00, "contributions": 8100.00}))

# budgets so spread shares show in Money Map and budgets
for name, cats in (("Dining out", ["Dining", "Restaurants", "Food & Drink"]), ("Shopping", ["Shopping", "Electronics"]), ("Travel", ["Travel"]), ("Insurance", ["Insurance"])):
    ids = [c for c in (cat(x) for x in cats) if c]
    if ids:
        api.post("/api/expenses/budgets", json={"name": name, "category_ids": ids, "effective_month": month_day(10, 1).strftime("%Y-%m"), "monthly_limit": 400})

print(f"""
Test world loaded for {admin.username}.
  Banks: Chase Checking, Chase Sapphire (card), Ally Savings.   Brokerages: Fidelity (brokerage + HYSA sweep, 401k, Roth IRA, Traditional IRA),
  Robinhood (individual + Roth IRA), Schwab, Vanguard Rollover IRA.   See docs/TEST_WORLD.md for what to check on each screen.""")
