# Feature Backlog

Feature ideas and known deferred work. These aren't commitments: an item has no ETA until a release is planned around it. See [MVP_CHECKLIST.md](MVP_CHECKLIST.md) for what gates the first release.

| Feature | Description | ETA | Status |
|---|---|---|---|
| 401k tracking | Full lot-driven tracking for 401k accounts. Today they're kept as a hand-typed total | TBD | Deferred on purpose ("keep as total for now") |
| RSU and ESPP proceeds | Record vest and sale proceeds as income, and a "Transfer to…" between any two of your accounts (say checking to Fidelity) that stays out of spending and budgets, with an optional link so a vest shows as kept or invested. Today a checking-to-Fidelity move lands in Uncategorized or counts as spending; only "To/From HYSA" is a real transfer | TBD | Not planned yet |
| Student loans and mortgages | Plaid links also bring in Student Loan, Mortgage, Auto Loan and HSA accounts, but MoneyMan has no model for them. They show up as chips on Expenses, and the dashboard's Debt figure ignores them. Needs loan accounts (balance, rate, payment), a place in net worth and Debt, and a rule for which Plaid account types become expense accounts and which become loans | TBD | Not supported yet |
| Discover statement parser | A dedicated `statement_parsers/discover.py`, tuned against a real Discover PDF. Discover statements go through the generic parser today, untested | TBD | Backlog |

## Notes

- Adding an item here doesn't schedule it. It just means it's been discussed and isn't forgotten.
- When an item is picked up for a release, replace its TBD with a real target and link the design doc, if there is one.
