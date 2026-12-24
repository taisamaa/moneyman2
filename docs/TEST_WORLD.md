# The test world

A throw-away backend loaded with an invented household, so every screen can be driven on a phone without real accounts or Plaid
keys. Banks and brokerages are written the way a Plaid sync leaves them (investment transactions, holdings, lots, a brokerage's cash
sweep as its own HYSA account, balance history), so the app's real code runs on them. Nothing talks to Plaid.

```bash
scripts/test_world.sh up       # build, start on port 2224, load the world
scripts/test_world.sh reset    # throw the data away and load it again (after changing the seed or a migration)
scripts/test_world.sh down
```

Sign in with **admin / TestWorld!ChangeMe1** at `http://<this computer's LAN address>:2224` (the app's server address, in the app's
connection screen). It is separate from any real instance (production runs on 2222 by default), with its own data folder (`data-testworld/`,
git-ignored). Dates are relative to the day it was loaded, so reset it when you come back after a few weeks.

Seeded by `scripts/testworld/seed_test_world.py` (banks through the app's own API, brokerages directly).

## What is in it

| Where | What |
|---|---|
| Chase Checking | Paychecks every two weeks, rent, bills, Netflix / Spotify / gym monthly, card autopay, a Venmo cash-out |
| Chase Sapphire (card) | Groceries, dining, gas, the spread cases below |
| Ally Savings (HYSA) | $18,500 and monthly interest |
| Fidelity Brokerage | QQQM, NVDA, AAPL, VTI, SGOV; a split NVDA buy; a SPAXX sweep; dividends with same-day reinvestment; monthly SPAXX interest |
| Fidelity HYSA | The carved cash account of that brokerage's sweep ($48,250.13) |
| Fidelity 401k | A contribution every two weeks for over a year; balance $108,185.33 |
| Fidelity Roth IRA | Monthly contributions and a $6,000 conversion in; linked partway through the year |
| Fidelity Traditional IRA | The $6,000 conversion out |
| Robinhood Individual | TSLA, PLTR, SOFI and its cash as a holding ("U.S. Dollar") |
| Robinhood Roth IRA | One $7,000 lump-sum contribution partway through the year |
| Schwab Brokerage | A money market fund, a T-bill ETF, a CD, a dividend ETF |
| Vanguard Rollover IRA | No activity Plaid can see |

## What to check, screen by screen

**Invest > Savings**
- Total $224,736.63 = HYSA & cash $66,750.13 (Fidelity HYSA, Ally Savings) + Investments $157,986.50.
- The amber banner says 5 holdings look like cash: both SGOV positions, the Schwab money fund, the CD, Robinhood's "U.S. Dollar".
- "Moved from checking" shows $5,000, 1 transfer. "Dividends & interest" is the SPAXX interest and the dividends, this year.

**Sort accounts**
- Move SGOV (Fidelity) to HYSA & cash with kind T-bills: the totals shift by $5,025 and the banner count drops. Tag a whole account Hidden: it leaves Savings and shows under it here with a way back.
- Tag one position (a position beats its account), then Reset it.
- Turn on "Money market funds go to HYSA & cash": the Schwab money fund moves by itself; the T-bill ETF and the CD do not.

**Money flow**
- The confirmed $5,000 wire (WIRE OUT 4471): bought NVDA $2,671 (the split order counted as one) and AAPL $829; $1,500 still cash. The SPAXX sweep is not listed as a purchase.
- Waiting for a yes: WIRE OUT 4502 ($2,000), ACH FID BKG SVC LLC ($750), ROBINHOOD DEBITS ($600), SCHWAB BROKERAGE MONEYLINK ($3,000). None of them is worded "transfer"; they match by amount and date. Confirm one: its bank line stops counting as spending. Unlink it again.
- WIRE OUT 4503 (the decoy, same $2,000 a day earlier) is never offered while 4502 is the closer match. "ZELLE PAYMENT TO ALEX" ($700) is offered to nothing.
- Between your bank accounts: "ONLINE TRANSFER TO SAV" ($1,000) and "REF 88213 TO 5531" ($500, no "transfer" in the words). Confirm and reject.
- "Arrived with no matching payment": the $1,234 deposit into Fidelity.

**Retirement** (2026 / 2025 / Since linking)
- 2026: Fidelity 401k and Traditional IRA show numbers (their start balances are typed in the seed). The Roth IRAs and the Vanguard IRA say what they need; use **Enter** to type a start balance and see growth appear. Nothing is guessed.
- The conversion appears as "Converted", not as money put in. The Traditional IRA's growth is not hurt by the $6,000 leaving.
- 2025 is a past year: the sheet also asks for the balance on Dec 31. Partial years say "Partial year" and show where Plaid's data starts.
- Since linking uses the first balance Plaid recorded.

**Expenses > a charge > Spread**
- GEICO ($1,260, 6 months), the MacBook ($1,899, 12 months), the United flight ($640 over 4 months, $210 refunded so it counts $430), the Best Buy TV (fully returned: counts $0 everywhere, past months too).
- Budgets and Money Map show the monthly share, not the whole charge. The Delta flight ($640, same size as the United one) is not spread: spread it yourself (start month and months are asked, nothing is assumed), then match a refund.

**Recurring & spread**
- Total this month = recurring (rent, gym, Netflix, Spotify) + this month's spread shares. Spread list with progress, "found" charges the app offers to spread (AAA and Costco memberships yearly, State Farm quarterly), "next up".

## Sandbox (real Plaid, not simulated)

Plaid retired its Development environment, so the only free real Plaid is **Sandbox**. Put your Sandbox keys (dashboard.plaid.com >
Developers > Keys: the client ID and the Sandbox secret) in the environment of both commands. The keys are never written to a file.

```bash
SANDBOX_CLIENT_ID=... SANDBOX_SECRET=... scripts/test_world.sh reset-sandbox      # an empty world whose backend holds the keys
SANDBOX_CLIENT_ID=... SANDBOX_SECRET=... MONEYMAN_PASSWORD='TestWorld!ChangeMe1' python3 scripts/testworld/seed_plaid_sandbox.py
```

`seed_plaid_sandbox.py` links six real Plaid items through the app's own routes and real sync code: a bank (checking, savings, card), a
Fidelity-like and a Schwab-like brokerage, a 401k, a Roth IRA and a Traditional IRA. Checked on 2026-12-07 against Plaid Sandbox:

- Savings: both brokerages grouped, T-bill ETFs and the money market fund suggested for HYSA & cash, the brokerage's cash sweep carved into its own HYSA account, interest on the bank savings account counted as earned.
- Money flow: "Wire Out" and "ACH Schwab Moneylink" paired with brokerage deposits by amount and date, the decoy wire and the Zelle payment not offered, "Ref 88213 To" paired with its savings deposit; the confirmed wire shows $2,671 invested (a split order counted once).
- Retirement: 401k put in $9,000 (20 contributions), Roth $2,500 put in plus $6,000 converted, Traditional $6,000 converted out; typing start balances gives the right growth.
- Spread: the Best Buy TV and its return are matched as an exact refund; syncing again changes nothing.

What Plaid's Sandbox does, so the seed (and your own experiments) make sense:
- Its `user_custom` user returns only about 90 days of transactions, so older scripted rows never arrive.
- A cash row's quantity is its dollars at price 1 and the **sign** decides the direction: negative = money arriving (deposit, contribution, dividend, interest), positive = leaving. Plaid derives the subtype from it.
- Every investment transaction needs `"currency"`, or Plaid rejects the whole user with INVALID_CREDENTIALS.
- All investment accounts of one scripted user receive the same investment-transaction list, so each is linked as its own item.
- It rewrites descriptions ("WIRE OUT 4471" becomes "Wire Out", payroll becomes a merchant name) and a security's name, as real Plaid does.
