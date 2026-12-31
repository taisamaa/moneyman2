# Card payments tallied against the card

A card payment leaves a bank account and arrives on the card. Both sides are hidden from spending; this checks they match (issue #11).

| # | Requirement | Test |
|---|---|---|
| R1 | A payment's two sides are paired by amount within 5 days | `test_card_payments.py` |
| R2 | A bank side still counted as spending is said, with one tap to hide it; a hidden line wins over a counted one | `test_card_payments.py`, `card_payments_test.dart` |
| R3 | A missing side is reported once it is 5 days old, over the last 90 days | `test_card_payments.py` |
| R4 | Each card shows what is owed and the day the bank reported it | `card_payments_test.dart` |
| R5 | No card, no section | `test_card_payments.py`, `card_payments_test.dart` |

Limits: one payment split across two lines, or two payments posted as one, is reported as unmatched. A hidden bank line that was never a
card payment shows under "not seen on any card". The balance is the bank's figure; it is not rebuilt from transactions.
