"""One-time seed: known Jan 2, 2026 closing prices, used as the YTD anchor.

Free price tiers (Finnhub included) don't offer historical daily closes, so
without this seed, YTD gain for any holding bought before 2026 falls back to
counting only this year's purchases (see services/investment_service.py:
_anchor_price / _value_at). This script inserts the real closing prices
directly into the existing security_prices cache under kind="historical",
as_of=Jan 1 2026 (the exact date the anchor lookup uses) — the code already
checks this cache before ever calling a live provider, so no other code
changes anywhere in the app.

This is a ONE-TIME bridge for 2026 only. From 2027 onward the app's regular
daily price refresh will organically cache a snapshot near Jan 1 of its own
accord, which the existing near-anchor fallback already picks up automatically
(_ANCHOR_TOLERANCE_DAYS = 21) — no script needed for future years.

Usage (run once, inside the deployed backend container):
    docker exec -it moneyman_backend python scripts/seed_anchor_prices.py

Safe to re-run: each price is an upsert (core.prices._cache_put), so running
this twice just re-confirms the same values rather than erroring or
duplicating rows.
"""

import os
import sys
from datetime import date

# Running as `python scripts/seed_anchor_prices.py` only puts this file's own
# directory on sys.path, not the backend root where `core/` lives — add it
# explicitly so the import works regardless of the working directory it's run
# from (matches how `docker exec` invokes it).
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.abspath(__file__))))

from core.database import SessionLocal  # noqa: E402
from core.prices import _cache_put  # noqa: E402

ANCHOR_DATE = date(2026, 1, 1)

# Jan 2, 2026 close (first trading day of the year; Jan 1 is a market
# holiday), sourced from Yahoo Finance's historical daily data and spot-checked
# by the user against their own Fidelity price history.
#
# NOTE: Barrick Gold's NYSE ticker changed from "GOLD" to "B" in May 2025, and
# "GOLD" was later reissued to an unrelated company (Gold.com, Inc.) — so the
# Barrick price below is seeded under "B", matching the renamed holding.
PRICES = {
    "AAPL": 271.01,
    "NVDA": 188.85,
    "AMD": 223.47,
    "INTC": 39.38,
    "B": 44.08,       # Barrick Mining Corp (formerly "GOLD")
    "QQQM": 252.44,
    "SCHD": 27.73,
    "SDY": 140.04,
    "SPYM": 80.39,
    "VBR": 214.42,
    "VOO": 628.30,
    "VTI": 336.31,
    "XLE": 45.65,
}


def main() -> None:
    db = SessionLocal()
    try:
        for ticker, price in sorted(PRICES.items()):
            _cache_put(db, ticker, price, ANCHOR_DATE, "historical", "manual_seed")
            print(f"  {ticker:6s} -> ${price:.2f}  (as of {ANCHOR_DATE})")
        db.commit()
        print(f"\nSeeded {len(PRICES)} anchor prices for {ANCHOR_DATE}.")
    finally:
        db.close()


if __name__ == "__main__":
    main()
