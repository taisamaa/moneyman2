"""Detect flight/train/car-rental/lodging booking transactions so the
Expenses tab can prompt "create a trip from this?" — the auto-detect half of
the Trip Tracking feature (see docs/FEATURE_BACKLOG.md). Mirrors
core/categorize.py's MCC-then-regex structure. Never writes anything — it's a
pure classifier, called lazily per-transaction by api/expenses.py when
building the response, not at write time.

Lodging detection was initially left out (too many false positives for a
one-shot prompt from MCC 7011 alone, since standalone hotel MCCs cover a lot
of ground) but is now in scope per the feature's own requirements — narrowed
to the individual-hotel-chain MCC range plus a merchant-name regex (chains +
booking platforms), not the generic "any hotel MCC" catch-all.
"""

import re
from typing import Optional

from core.categorize import normalize_merchant

# Visa/Mastercard MCC ranges, authoritative when a statement import captured
# raw_mcc (Plaid-synced transactions never populate raw_mcc — see
# core/categorize.py's own note — so those rely on the regex fallback below).
_MCC_FLIGHT_RANGE = (3000, 3299)
_MCC_CAR_RENTAL_RANGE = (3351, 3500)
_MCC_LODGING_RANGE = (3501, 3999)  # individual hotel/motel chains
_MCC_TRAIN = {"4112"}
_MCC_LODGING_GENERIC = {"7011"}  # "Hotels, Motels, Resorts" — generic lodging

# Regex fallback over the normalized merchant string, for Plaid-synced rows
# (no MCC) or any carrier/agency/platform outside the MCC ranges above.
_MERCHANT_PATTERNS = [
    (re.compile(r"\b(delta|united|southwest|american air|jetblue|alaska air|spirit air|frontier air)\b"), "flight"),
    (re.compile(r"\bamtrak\b"), "train"),
    (re.compile(r"\b(hertz|avis|enterprise|budget rent|national car rental|alamo)\b"), "car_rental"),
    (
        re.compile(
            r"\b(airbnb|vrbo|homeaway|booking\.com|expedia|hotels\.com|marriott|hilton|"
            r"hyatt|holiday inn|best western|ihg|wyndham|choice hotels|motel 6)\b"
        ),
        "lodging",
    ),
]


def detect_booking(description: str, raw_mcc: Optional[str] = None) -> Optional[str]:
    """Returns "flight" | "train" | "car_rental" | "lodging" | None."""
    if raw_mcc:
        try:
            mcc_num = int(raw_mcc)
        except ValueError:
            mcc_num = None
        if mcc_num is not None:
            if _MCC_FLIGHT_RANGE[0] <= mcc_num <= _MCC_FLIGHT_RANGE[1]:
                return "flight"
            if _MCC_CAR_RENTAL_RANGE[0] <= mcc_num <= _MCC_CAR_RENTAL_RANGE[1]:
                return "car_rental"
            if _MCC_LODGING_RANGE[0] <= mcc_num <= _MCC_LODGING_RANGE[1]:
                return "lodging"
        if raw_mcc in _MCC_TRAIN:
            return "train"
        if raw_mcc in _MCC_LODGING_GENERIC:
            return "lodging"

    merchant = normalize_merchant(description)
    for pattern, booking_type in _MERCHANT_PATTERNS:
        if pattern.search(merchant):
            return booking_type
    return None
