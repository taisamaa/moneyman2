# Trip location-based auto-tagging + lodging detection

## Description

Extends the existing Trip Tracker (date+account auto-association, manual tagging,
spend-by-category breakdown — see `.claude/context/decisions.md`'s 2026-08-28 entries) with the
two pieces of the original feature request it was missing:

1. **Location-based auto-tagging.** A trip's `location` field was previously cosmetic — display
   only. Once a trip has a location set, a matching expense on *any* of the user's accounts (not
   just the ones explicitly scoped to the trip) during the trip's date range now auto-tags to it,
   since the point is catching spend incurred while traveling regardless of which card was used.
   Matching is a text heuristic (`services/trip_service._location_matches`): the trip's free-text
   `location` is tokenized (split on commas/whitespace, tokens under 3 chars dropped) and checked
   against Plaid's `location_city`/`location_region` (new columns) or, for manual/imported
   transactions with no structured location, the transaction description. No geocoding — this is
   deliberately approximate, not exact.
2. **Lodging/Airbnb detection.** `core/trip_detection.detect_booking` (the separate "create a trip
   from this?" prompt classifier) previously only recognized flight/train/car-rental bookings and
   explicitly excluded lodging. Now also detects hotel MCC ranges (individual chains + the generic
   "Hotels/Motels/Resorts" MCC) and a merchant-name regex covering Airbnb, VRBO, Booking.com,
   Expedia, and major hotel chains.

## Requirements & Test Cases

| # | Requirement | Test Case |
|---|---|---|
| R1 | A transaction on an account NOT in a trip's account scope, matching the trip's location text, auto-tags to that trip on write | `backend/tests/test_trips_api.py::test_location_auto_tags_expense_on_a_different_account` |
| R2 | A transaction that doesn't match the trip's location text (wrong location, unrelated description) does NOT auto-tag | `backend/tests/test_trips_api.py::test_location_does_not_tag_unrelated_expense` |
| R3 | Setting/changing a trip's location retroactively sweeps existing untagged transactions for matches (backfill), not just future ones | `backend/tests/test_trips_api.py::test_setting_location_later_backfills_matching_transactions` |
| R4 | The account+date rule still takes priority over the location rule when both could match | Existing `test_new_transaction_auto_associates_to_active_trip` / `test_overlapping_trips_tie_break_by_most_recently_created` (unchanged, verifies no regression) |
| R5 | Booking-hint detection recognizes a lodging merchant by name (e.g. "MARRIOTT HOTELS") | `backend/tests/test_trips_api.py::test_booking_hint_detects_lodging_merchant` |
| R6 | Booking-hint detection recognizes Airbnb specifically | `backend/tests/test_trips_api.py::test_booking_hint_detects_airbnb` |
| R7 | Frontend shows "Hotel" (not a raw `lodging` string or generic "Booking" fallback) for the lodging booking hint, and the "create a trip?" prefill flow works for it | Manually verified on-device (physical Android, dev flavor, local backend): added a Marriott transaction, saw "Hotel booking detected on 2026-09-13 — create a trip?", tapped Create, form prefilled "Hotel — MARRIOTT HOTELS" with the transaction's date. No frontend widget test exists for this yet — `frontend/lib/screens/expenses_screen.dart`'s `_kBookingTypeLabels` map is the only code change (added `'lodging': 'Hotel'`), too small to warrant a dedicated widget test on its own. |

## Limitations

- **No geocoding.** Location matching is a text/token heuristic only. A common city name (e.g.
  "Paris") can false-positive against an unrelated transaction that happens to mention it. This is
  an accepted tradeoff — real geocoding would need a third-party API/key and lat-lon data this
  app doesn't collect anywhere, disproportionate for a self-hosted personal finance app.
- **Narrowing/clearing a trip's location does not auto-untag** previously-matched transactions —
  same widen-only asymmetry as the pre-existing account/date backfill (see
  `.claude/context/decisions.md`'s 2026-08-28 trip-tracking entry). Un-tag manually via
  `PATCH /api/expenses/transactions/{id}` (`clear_trip: true`).
- **Manual entries and statement imports have no structured location data** — Plaid is the only
  source with real `location_city`/`location_region`. Non-Plaid transactions rely entirely on the
  description-text fallback, which only works when the merchant string happens to contain the
  trip's location wording.
- The dev sandbox this was built in shipped Python 3.14 with no `pip`/`venv`/`ensurepip` and no
  Docker or root access. Worked around it by extracting `pip`'s wheel and `ensurepip`'s files
  directly out of Ubuntu's `.deb` packages (`apt-get download` doesn't need root) rather than
  installing them system-wide, then `pip install --target=` into a throwaway directory added to
  `PYTHONPATH`. `pydantic-core`'s pinned version (transitively via `pydantic[email]==2.7.4`) had no
  prebuilt wheel for cp314 and no compiler was available to build it from source; installed a
  newer `pydantic` (>=2.9) for this throwaway environment only — `requirements.txt` itself is
  untouched. All 302 backend tests pass with this setup (`14 passed` for
  `tests/test_trips_api.py` alone), not just the 6 new ones.
