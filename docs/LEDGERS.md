# Ledgers

A ledger is the basic ownership model in MoneyMan. Every other feature sits inside one.

## What a ledger is

A **ledger** is the unit of data ownership and access. One backend can host many ledgers that know nothing about each other, such as a household's, a parents' or a business's, and **a person sees a ledger only by being a member of it**.

A ledger owns everything financial:

| Owned by the ledger | Notes |
|---|---|
| Accounts, and through them transactions, balance history, holdings, lots and investment transactions | An account belongs to **exactly one** ledger |
| Categories, category rules, ignore rules, Plaid category mappings, recurring dismissals | Per ledger: "Groceries" in ledger 1 and in ledger 2 are different rows |
| Buckets (with their seeds and allocations), trips | |
| Budgets: budget categories, dated amounts and category membership, the budget-year start month, the trips-to-bucket link | |
| Income sources, the log of recorded deposits, Carefree funds | |
| Plaid links ("items") | Each remembers which keys created it; see [Plaid keys](#plaid-keys) |

A ledger does **not** own anything about the *person*: login, password, two-factor, the device PIN, invites, the market-price API key, and which ledger they used last. Dashboard layouts and saved Home planner scenarios live in a ledger but are private to the member who made them. Another member can't read or change them, and asking for someone else's scenario answers `404`, the same as a missing one.

## The rules

1. **Membership is the only access rule.** Everyone in a ledger sees and can edit everything in it, and nobody outside it sees anything. There's no per-account sharing.
2. **An account lives in exactly one ledger,** so a ledger's balances and net worth are never double counted.
3. **There is no combined view.** Net worth, the dashboard, budgets and every list show the *active* ledger only. A user in several ledgers switches between them.
4. **One instance admin.** Exactly one user is the admin, and the database enforces it. The role can be handed to another user, but not switched on or off for people.
5. **The admin manages ledgers, not their contents.** They create, rename and delete ledgers, decide who is in each, answer join requests and manage Plaid keys. They aren't automatically a member of a ledger they create, and they see no accounts or spending unless added as a member like anyone else. This is a privacy default, not a security boundary: the admin runs the server and can add themselves to any ledger.
6. **A fresh install is one admin and one ledger.** The ledger is named *Default* (`is_default`), and the admin is in it.
7. **Users land in the default ledger unless told otherwise.** When the admin creates a second ledger, nobody moves. It starts empty, apart from its own copy of the starter categories and rules, and the admin adds people. A new user, or an invite, can name the ledgers the person joins; with none named, they join the default one.
8. **A user can be in one ledger, several, or none.** With several, they switch between them. With none, they can sign in but see a "not part of any ledger" screen, and can ask to join one.
9. **Only the admin deletes a ledger,** by typing its exact name. Deleting removes the ledger and *everything in it*. The default ledger can't be deleted.

## How a request finds its ledger

The app sends the ledger it's working in on every data request, as the `X-Ledger-Id` header. The server never trusts it: it must be a ledger the caller belongs to, or the answer is `403 {"detail": {"code": "not_a_member"}}`.

Without the header, the server falls back to the ledger the user last switched to (`users.last_ledger_id`, set by `POST /api/ledgers/{id}/activate`), then to the default ledger if the user is in it, then to their first ledger. A user in no ledger gets `403 {"detail": {"code": "no_ledger"}}` from any data endpoint, which the app turns into the "contact your admin" screen.

Every request names its own ledger, so switching on one device never redirects what another device is doing.

In code, `core/auth_deps.get_scope` turns the header into a `Scope(user_id, ledger_id)`, and every service takes that `Scope` instead of a bare user id. `ledger_id` decides ownership and visibility; `user_id` is only the acting user. A function that forgets the ledger fails at the call site rather than quietly reading another ledger's data.

## Membership and joining

- The admin adds and removes members (`/api/admin/ledgers/{id}/members`). Removal takes effect on the person's next request, and clears their "last used" pointer if it pointed there. What they created stays in the ledger, because it belongs to the ledger, not the creator.
- A **join request** is how a user in *no* ledger asks for access. They pick a ledger by name (only names are ever shown to them, never contents) and the admin approves or denies. Adding the person directly also clears their pending request. A user already in a ledger can't file requests; the admin places them.
- Users are created by the admin, or by invite, and are never admins. `ledger_ids` on create or invite says where they land.

## Plaid keys

The admin manages Plaid developer keys as **credential sets**: a name, client ID, secret and sandbox or production. Secrets are encrypted at rest and never returned by the API.

- Each ledger points at **one set, or none**. Ledgers on the same set share keys; different sets are separate.
- The **default ledger, with no set, uses the environment keys** (`PLAID_CLIENT_ID`, `PLAID_SECRET`, `PLAID_ENV`). Any other ledger with no set has no Plaid.
- **A bank link only works with the keys that created it,** so each linked bank (`plaid_items.credential_id`) remembers its keys (`NULL` means the environment keys). A ledger's setting applies to *new* links, and changing it never breaks banks already linked. A set that a ledger or a linked bank still uses can't be deleted.
- Deleting a ledger first asks Plaid to drop its links (best effort), which frees the connections.

## Switching, in the app

A switcher in the menu (and the web top bar) shows the active ledger and, with more than one, lets the user change it. Changing ledgers rebuilds the whole app under the new one, so nothing from the old ledger lingers on screen. The choice is remembered between launches and cleared when the session ends, including when a token simply expires, so the next person to sign in on a device never inherits it.

## API

See [API.md](API.md#ledgers-apiledgers) for the user routes and [API.md](API.md#administration) for the admin ones. Everything else under `/api` that touches financial data is scoped by `X-Ledger-Id`.

## Edge cases

- **Removing the last member** leaves the ledger and its data in place, an orphan the admin can repopulate or delete. Removing the admin from a ledger changes nothing about their admin powers.
- **Moving an account** between ledgers isn't supported. A row has one `ledger_id`.
- **A user is never hard-deleted** by the app, only deactivated. The older `user_id` columns still carry `ON DELETE CASCADE`, so deleting a user row by hand in SQL would delete rows they *created* in ledgers other people share. Don't.
- **A deactivated user** keeps their memberships and simply can't sign in.
- **Settings that stay per user:** the market-price API key and Plaid's per-user `client_user_id`. A member without a price key sees cached prices, but their own refresh won't fetch new ones.

## Known limits

- No combined, cross-ledger net worth.
- No moving an account or its history between ledgers.
- No finer permissions inside a ledger: a member can do everything they can see, including deleting accounts.
- No owner or role per ledger; only the instance admin manages membership.
- Ledger **names** are visible to a user in no ledger, so they can ask to join. Contents never are.

The requirements and the tests that cover them are in `features/ledgers.md`.
