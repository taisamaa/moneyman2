"""Plaid transaction sync (services/plaid_sync_service.py). Every Plaid SDK
call is monkeypatched with plain dicts (Transaction/TransactionsSyncResponse
support dict-style access, and so does a plain dict) — this must never hit
Plaid's real API from a test.
"""
from datetime import date

import pytest
from cryptography.fernet import Fernet

from core import config, plaid_crypto
from models.account import AccountModel
from models.plaid_item import PlaidExcludedTransactionModel, PlaidItemModel
from models.transaction import TransactionModel
from services import plaid_sync_service
from ledger_helpers import ledger_of


@pytest.fixture(autouse=True)
def _encryption_key(monkeypatch):
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())


@pytest.fixture(autouse=True)
def _mock_balance_refresh(fake_plaid_client):
    """sync_item() calls accounts_get() for the post-sync balance refresh —
    every test must mock this too (not just transactions_sync), or it falls
    through to a REAL Plaid API call. Default: no accounts reported, a
    harmless no-op. Tests that care about the refresh itself override this
    within their own body (direct reassignment — last-set-wins)."""
    fake_plaid_client.accounts_get = lambda req: {"accounts": []}


def _make_item(db, user_id, item_id="item-1", access_token="access-sandbox-token"):
    item = PlaidItemModel(
        user_id=user_id, ledger_id=ledger_of(user_id),
        item_id=item_id,
        access_token_encrypted=plaid_crypto.encrypt_token(access_token),
        institution_name="Platypus Bank",
        status="active",
        cursor=None,
    )
    db.add(item)
    db.commit()
    db.refresh(item)
    return item


def _make_account(db, item, plaid_account_id="acc-1", type_="checking", name="Plaid Checking"):
    account = AccountModel(
        user_id=item.user_id, ledger_id=ledger_of(item.user_id), name=name, type=type_, balance=0.0, is_plaid_linked=True,
        plaid_item_id=item.id, plaid_account_id=plaid_account_id,
    )
    db.add(account)
    db.flush()
    db.commit()
    db.refresh(account)
    return account


def _sync_response(added=None, modified=None, removed=None, has_more=False, next_cursor="cursor-1"):
    return {
        "added": added or [],
        "modified": modified or [],
        "removed": removed or [],
        "has_more": has_more,
        "next_cursor": next_cursor,
    }


def _txn(account_id, transaction_id, amount, name, date_=date(2026, 8, 1), pfc_primary=None):
    return {
        "account_id": account_id,
        "transaction_id": transaction_id,
        "amount": amount,
        "name": name,
        "merchant_name": None,
        "date": date_,
        "personal_finance_category": {"primary": pfc_primary} if pfc_primary else None,
    }


def test_sign_flip_purchase_is_negative_expense(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    # Plaid: positive amount = money left the account (a purchase).
    fake_plaid_client.transactions_sync = (
        lambda req: _sync_response(added=[_txn(account.plaid_account_id, "t1", 42.50, "Starbucks")])
    )

    result = plaid_sync_service.sync_item(db, item)
    assert result == {"added": 1, "modified": 0, "removed": 0}

    row = db.query(TransactionModel).filter(TransactionModel.external_id == "t1").first()
    assert row.amount == -42.50  # app convention: negative = money out
    assert row.kind == "expense"
    assert row.source == "plaid"


def test_sign_flip_deposit_is_positive_income(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    # Plaid: negative amount = money came into the account (a deposit).
    fake_plaid_client.transactions_sync = (
        lambda req: _sync_response(added=[_txn(account.plaid_account_id, "t2", -1500.0, "Payroll")])
    )

    plaid_sync_service.sync_item(db, item)
    row = db.query(TransactionModel).filter(TransactionModel.external_id == "t2").first()
    assert row.amount == 1500.0
    assert row.kind == "income"


def test_plaid_category_drives_billpay_classification(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item, type_="credit card")
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[
        _txn(account.plaid_account_id, "t3", 200.0, "ONLINE PAYMENT THANK YOU", pfc_primary="LOAN_PAYMENTS")
    ])
    plaid_sync_service.sync_item(db, item)
    row = db.query(TransactionModel).filter(TransactionModel.external_id == "t3").first()
    assert row.kind == "billpay"


def test_falls_back_to_infer_kind_when_no_plaid_category(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item, type_="credit card")
    # A credit-card payment reduces what's owed, so Plaid reports it with a
    # NEGATIVE amount (money entering the account) — app_amount after the
    # sign flip is positive, which is what _infer_kind's is_credit_card +
    # amount > 0 branch expects.
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[
        _txn(account.plaid_account_id, "t4", -100.0, "CAPITAL ONE MOBILE PYMT")
    ])
    plaid_sync_service.sync_item(db, item)
    row = db.query(TransactionModel).filter(TransactionModel.external_id == "t4").first()
    assert row.kind == "billpay"  # via _CREDIT_CARD_PAYMENT_RE fallback, not Plaid category


def test_dedup_on_repeated_sync(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = (
        lambda req: _sync_response(added=[_txn(account.plaid_account_id, "t5", 10.0, "Coffee")])
    )
    plaid_sync_service.sync_item(db, item)
    plaid_sync_service.sync_item(db, item)  # same "added" txn again (e.g. a stale cursor replay)

    rows = db.query(TransactionModel).filter(TransactionModel.external_id == "t5").all()
    assert len(rows) == 1


def test_modified_updates_existing_row(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = (
        lambda req: _sync_response(added=[_txn(account.plaid_account_id, "t6", 10.0, "Pending Coffee")])
    )
    plaid_sync_service.sync_item(db, item)

    fake_plaid_client.transactions_sync = (
        lambda req: _sync_response(modified=[_txn(account.plaid_account_id, "t6", 12.5, "Coffee Shop")])
    )
    plaid_sync_service.sync_item(db, item)

    row = db.query(TransactionModel).filter(TransactionModel.external_id == "t6").first()
    assert row.amount == -12.5
    assert row.description == "Coffee Shop"


def test_removed_deletes_row(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = (
        lambda req: _sync_response(added=[_txn(account.plaid_account_id, "t7", 10.0, "Coffee")])
    )
    plaid_sync_service.sync_item(db, item)
    assert db.query(TransactionModel).filter(TransactionModel.external_id == "t7").first() is not None

    fake_plaid_client.transactions_sync = (
        lambda req: _sync_response(removed=[{"transaction_id": "t7", "account_id": account.plaid_account_id}])
    )
    plaid_sync_service.sync_item(db, item)
    assert db.query(TransactionModel).filter(TransactionModel.external_id == "t7").first() is None


def test_deleted_and_excluded_transaction_never_resynced(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = (
        lambda req: _sync_response(added=[_txn(account.plaid_account_id, "t8", 10.0, "Coffee")])
    )
    plaid_sync_service.sync_item(db, item)

    # user deletes it — simulate what expense_service.delete_transactions does
    db.add(PlaidExcludedTransactionModel(user_id=test_user_id, account_id=account.id, plaid_transaction_id="t8"))
    db.query(TransactionModel).filter(TransactionModel.external_id == "t8").delete()
    db.commit()

    # Plaid re-reports the same transaction as "added" again on a later sync
    # (e.g. after a cursor reset) — must stay excluded, not reappear.
    plaid_sync_service.sync_item(db, item)
    assert db.query(TransactionModel).filter(TransactionModel.external_id == "t8").first() is None


def test_cursor_persisted_only_after_full_pagination(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)

    calls = []

    def fake_sync(req):
        calls.append(req)
        if len(calls) == 1:
            return _sync_response(added=[_txn(account.plaid_account_id, "p1", 1.0, "Page1")],
                                    has_more=True, next_cursor="cursor-page-1")
        return _sync_response(added=[_txn(account.plaid_account_id, "p2", 2.0, "Page2")],
                               has_more=False, next_cursor="cursor-page-2")

    fake_plaid_client.transactions_sync = fake_sync
    result = plaid_sync_service.sync_item(db, item)
    assert result == {"added": 2, "modified": 0, "removed": 0}

    db.refresh(item)
    assert item.cursor == "cursor-page-2"
    assert len(calls) == 2
    assert calls[1].cursor == "cursor-page-1"  # second call resumed from first page's cursor


def test_account_not_tracked_locally_is_ignored(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    _make_account(db, item, plaid_account_id="acc-tracked")
    fake_plaid_client.transactions_sync = (
        lambda req: _sync_response(added=[_txn("acc-not-tracked", "t9", 5.0, "Some other account")])
    )
    result = plaid_sync_service.sync_item(db, item)
    assert result == {"added": 0, "modified": 0, "removed": 0}
    assert db.query(TransactionModel).filter(TransactionModel.external_id == "t9").first() is None


def test_manual_sync_endpoint(client, fake_plaid_client, db, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = (
        lambda req: _sync_response(added=[_txn(account.plaid_account_id, "t10", 5.0, "Coffee")])
    )
    resp = client.post(f"/api/plaid/items/{item.id}/sync")
    assert resp.status_code == 200, resp.text
    assert resp.json() == {"added": 1, "modified": 0, "removed": 0, "holdings": 0, "investment_transactions": 0}


def test_sync_refreshes_account_balance_from_plaid(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    assert account.balance == 0.0

    fake_plaid_client.transactions_sync = lambda req: _sync_response()  # nothing to sync, just exercise the balance refresh
    fake_plaid_client.accounts_get = lambda req: {"accounts": [{
        "account_id": account.plaid_account_id,
        "balances": {"current": 842.17},
    }]}
    plaid_sync_service.sync_item(db, item)

    db.refresh(account)
    assert account.balance == 842.17


def test_balance_refresh_failure_does_not_fail_the_sync(db, fake_plaid_client, test_user_id):
    """The transaction sync already committed successfully above this point
    — a balance-refresh API error must be swallowed (logged), not raised,
    or it would incorrectly mark an otherwise-successful sync as failed."""
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = (
        lambda req: _sync_response(added=[_txn(account.plaid_account_id, "tb1", 3.0, "Coffee")])
    )

    def boom(req):
        raise plaid_sync_service.plaid.ApiException(status=500, reason="boom")

    fake_plaid_client.accounts_get = boom

    result = plaid_sync_service.sync_item(db, item)  # must not raise
    assert result == {"added": 1, "modified": 0, "removed": 0}
    db.refresh(item)
    assert item.status == "active"  # the sync itself still succeeded


def test_bulk_delete_of_plaid_transaction_excludes_it_from_future_syncs(client, fake_plaid_client, db, test_user_id):
    """End-to-end via the real DELETE /api/expenses/transactions endpoint
    (not a direct model manipulation like the sync-only test above) —
    confirms expense_service.delete_transactions actually wires up the
    exclusion for a Plaid-sourced row."""
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = (
        lambda req: _sync_response(added=[_txn(account.plaid_account_id, "t11", 8.0, "Coffee")])
    )
    plaid_sync_service.sync_item(db, item)
    row = db.query(TransactionModel).filter(TransactionModel.external_id == "t11").first()
    assert row is not None

    delete_resp = client.request("DELETE", "/api/expenses/transactions", json={"ids": [row.id]})
    assert delete_resp.status_code == 200, delete_resp.text
    assert delete_resp.json()["deleted"] == 1

    exclusion = db.query(PlaidExcludedTransactionModel).filter(
        PlaidExcludedTransactionModel.account_id == account.id,
        PlaidExcludedTransactionModel.plaid_transaction_id == "t11",
    ).first()
    assert exclusion is not None

    # Next sync re-reports the same transaction — must stay gone.
    plaid_sync_service.sync_item(db, item)
    assert db.query(TransactionModel).filter(TransactionModel.external_id == "t11").first() is None


def test_run_plaid_sync_all_isolates_per_item_failures(db, fake_plaid_client, test_user_id):
    """One item's failure (revoked token, transient outage) must not stop
    other items from syncing, and must not raise past run_plaid_sync_all —
    a raised exception would silently kill all future scheduled runs."""
    good_item = _make_item(db, test_user_id, item_id="item-good", access_token="access-good-token")
    good_account = _make_account(db, good_item, plaid_account_id="acc-good", name="Good Bank Checking")

    bad_item = _make_item(db, test_user_id, item_id="item-bad", access_token="access-bad-token")
    _make_account(db, bad_item, plaid_account_id="acc-bad", name="Bad Bank Checking")

    def flaky_sync(req):
        # Key off which item's (decrypted) access_token is being used rather
        # than call order — robust against query ordering changes.
        if req.access_token == "access-bad-token":
            raise RuntimeError("simulated revoked token")
        return _sync_response(added=[_txn(good_account.plaid_account_id, "tg1", 5.0, "Coffee")])

    fake_plaid_client.transactions_sync = flaky_sync

    plaid_sync_service.run_plaid_sync_all()  # opens its own session — assert via `db`

    db.refresh(good_item)
    db.refresh(bad_item)
    assert good_item.status == "active"
    assert bad_item.status == "error"
    assert "simulated revoked token" in bad_item.last_error

    good_row = db.query(TransactionModel).filter(TransactionModel.external_id == "tg1").first()
    assert good_row is not None


def test_manual_sync_records_error_and_status(client, fake_plaid_client, db, test_user_id):
    item = _make_item(db, test_user_id)
    _make_account(db, item)

    def boom(req):
        raise RuntimeError("simulated Plaid outage")

    fake_plaid_client.transactions_sync = boom
    resp = client.post(f"/api/plaid/items/{item.id}/sync")
    assert resp.status_code == 400

    db.refresh(item)
    assert item.status == "error"
    assert "simulated Plaid outage" in item.last_error


def test_deleted_pending_transaction_keeps_its_posted_twin_excluded(db, fake_plaid_client, test_user_id):
    """A pending charge settles as a NEW transaction_id that points back at
    the pending one. Deleting the pending row must keep the posted one gone
    too — and that must survive a later cursor reset (Plaid re-reporting it).
    """
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = (
        lambda req: _sync_response(added=[_txn(account.plaid_account_id, "pend-1", 12.0, "BOGUS CHARGE")])
    )
    plaid_sync_service.sync_item(db, item)
    db.add(PlaidExcludedTransactionModel(user_id=test_user_id, account_id=account.id, plaid_transaction_id="pend-1"))
    db.query(TransactionModel).filter(TransactionModel.external_id == "pend-1").delete()
    db.commit()

    posted = _txn(account.plaid_account_id, "post-1", 12.0, "BOGUS CHARGE")
    posted["pending_transaction_id"] = "pend-1"
    fake_plaid_client.transactions_sync = lambda req: _sync_response(
        added=[posted], removed=[{"account_id": account.plaid_account_id, "transaction_id": "pend-1"}],
    )
    plaid_sync_service.sync_item(db, item)
    assert db.query(TransactionModel).filter(TransactionModel.external_id == "post-1").first() is None

    # Cursor reset: Plaid replays the posted transaction (now without needing the pending link to match).
    item.cursor = None
    db.commit()
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[_txn(account.plaid_account_id, "post-1", 12.0, "BOGUS CHARGE")])
    plaid_sync_service.sync_item(db, item)
    assert db.query(TransactionModel).filter(TransactionModel.external_id == "post-1").first() is None


def test_unrelated_posted_transaction_is_not_excluded_by_pending_logic(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    posted = _txn(account.plaid_account_id, "post-2", 5.0, "REAL COFFEE")
    posted["pending_transaction_id"] = "pend-never-deleted"
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[posted])
    plaid_sync_service.sync_item(db, item)
    assert db.query(TransactionModel).filter(TransactionModel.external_id == "post-2").first() is not None


def test_search_select_delete_then_resync_flow(client, fake_plaid_client, db, test_user_id):
    """The exact workflow: search for bogus transactions, delete several at
    once, sync again — none come back, unrelated ones are untouched."""
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[
        _txn(account.plaid_account_id, "b1", 1.0, "BOGUS MERCHANT A"),
        _txn(account.plaid_account_id, "b2", 2.0, "BOGUS MERCHANT B"),
        _txn(account.plaid_account_id, "g1", 3.0, "Legit Grocery"),
    ])
    plaid_sync_service.sync_item(db, item)

    found = client.get("/api/expenses/transactions", params={"search": "bogus"}).json()
    assert sorted(t["description"] for t in found) == ["Bogus Merchant A", "Bogus Merchant B"]

    resp = client.request("DELETE", "/api/expenses/transactions", json={"ids": [t["id"] for t in found]})
    assert resp.json()["deleted"] == 2
    assert client.get("/api/expenses/transactions", params={"search": "bogus"}).json() == []

    plaid_sync_service.sync_item(db, item)  # Plaid re-reports everything
    remaining = [r.external_id for r in db.query(TransactionModel).all()]
    assert remaining == ["g1"]


# --------------------------------------------------------------------------
# Plaid's own categories -> the app's categories
# --------------------------------------------------------------------------

def _cat_txn(account_id, tid, amount, name, primary=None, detailed=None):
    t = _txn(account_id, tid, amount, name)
    t["personal_finance_category"] = {"primary": primary, "detailed": detailed} if primary else None
    return t


def _category_name(db, category_id):
    from models.category import CategoryModel
    return db.query(CategoryModel).filter_by(id=category_id).one().name if category_id else None


def test_plaid_category_assigns_the_matching_app_category(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[
        _cat_txn(account.plaid_account_id, "g", 30.0, "Some Local Market", "FOOD_AND_DRINK", "FOOD_AND_DRINK_GROCERIES"),
        _cat_txn(account.plaid_account_id, "r", 20.0, "Bistro 44", "FOOD_AND_DRINK", "FOOD_AND_DRINK_RESTAURANT"),
        _cat_txn(account.plaid_account_id, "f", 90.0, "Airline X", "TRAVEL", "TRAVEL_FLIGHTS"),
        _cat_txn(account.plaid_account_id, "s", 55.0, "Gadget Store", "GENERAL_MERCHANDISE", "GENERAL_MERCHANDISE_ELECTRONICS"),
        _cat_txn(account.plaid_account_id, "u", 60.0, "City Power", "RENT_AND_UTILITIES", "RENT_AND_UTILITIES_GAS_AND_ELECTRICITY"),
        _cat_txn(account.plaid_account_id, "p", -2000.0, "ACME PAYROLL", "INCOME", "INCOME_WAGES"),
    ])
    plaid_sync_service.sync_item(db, item)
    got = {r.external_id: _category_name(db, r.category_id) for r in db.query(TransactionModel)}
    assert got == {"g": "Groceries", "r": "Eating Out", "f": "Travel", "s": "Shopping",
                   "u": "Bills & Utilities", "p": "Paycheck"}


def test_plaid_category_without_a_confident_match_stays_uncategorized(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[
        _cat_txn(account.plaid_account_id, "t", 18.0, "Rideshare", "TRANSPORTATION", "TRANSPORTATION_TAXIS_AND_RIDE_SHARES"),
        _cat_txn(account.plaid_account_id, "n", 7.0, "Mystery", None),
    ])
    plaid_sync_service.sync_item(db, item)
    assert [r.category_id for r in db.query(TransactionModel)] == [None, None]


def test_merchant_rules_still_beat_the_plaid_category(db, fake_plaid_client, test_user_id):
    """Netflix has a seeded rule (Subscriptions); Plaid calls it
    entertainment. The rule — i.e. the user's own corrections — wins."""
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[
        _cat_txn(account.plaid_account_id, "n", 15.0, "NETFLIX.COM", "ENTERTAINMENT", "ENTERTAINMENT_TV_AND_MOVIES"),
    ])
    plaid_sync_service.sync_item(db, item)
    assert _category_name(db, db.query(TransactionModel).one().category_id) == "Subscriptions"


def test_a_freshly_created_category_rule_applies_to_the_very_next_sync(client, db, fake_plaid_client, test_user_id):
    """The exact scenario behind 'every new transaction follows the
    categorization rules as soon as it's synced': a user adds a rule by hand
    on the Category Rules screen (not a seeded rule, not a learned
    correction), then a brand-new Plaid-synced transaction matching it must
    be categorized correctly the very first time it's ever seen — no
    caching anywhere in categorize()'s rule lookup, no separate 'apply new
    rules' step required."""
    from models.category import CategoryModel

    category_id = db.query(CategoryModel).filter_by(user_id=test_user_id, name="Travel").one().id
    resp = client.post("/api/expenses/category-rules", json={"pattern": "acme rentals", "category_id": category_id})
    assert resp.status_code == 201, resp.text

    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[
        _txn(account.plaid_account_id, "r1", 145.0, "ACME RENTALS #4471"),
    ])
    plaid_sync_service.sync_item(db, item)

    assert _category_name(db, db.query(TransactionModel).one().category_id) == "Travel"


def test_deleted_or_renamed_category_is_not_assigned(db, fake_plaid_client, test_user_id):
    from models.category import CategoryModel
    db.query(CategoryModel).filter_by(user_id=test_user_id, name="Groceries").update({"name": "Food at Home"})
    db.commit()
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[
        _cat_txn(account.plaid_account_id, "g", 30.0, "Local Market", "FOOD_AND_DRINK", "FOOD_AND_DRINK_GROCERIES")])
    plaid_sync_service.sync_item(db, item)
    assert db.query(TransactionModel).one().category_id is None


def test_rescan_fills_only_uncategorized_rows_and_keeps_user_choices(client, db, fake_plaid_client, test_user_id):
    from models.category import CategoryModel
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    # First sync happened before Plaid categories were used: everything uncategorized.
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[
        _txn(account.plaid_account_id, "a", 30.0, "Local Market"),
        _txn(account.plaid_account_id, "b", 20.0, "Bistro 44"),
        _txn(account.plaid_account_id, "c", 10.0, "Deleted Thing"),
    ])
    plaid_sync_service.sync_item(db, item)
    # The user hand-categorized "b" as Gas, and deleted "c".
    gas = db.query(CategoryModel).filter_by(user_id=test_user_id, name="Gas").one()
    db.query(TransactionModel).filter_by(external_id="b").one().category_id = gas.id
    row_c = db.query(TransactionModel).filter_by(external_id="c").one()
    db.add(PlaidExcludedTransactionModel(user_id=test_user_id, account_id=account.id, plaid_transaction_id="c"))
    db.delete(row_c)
    db.commit()

    # Plaid now re-sends the whole history, with categories.
    calls = []

    def replay(req):
        calls.append(getattr(req, "cursor", None))
        return _sync_response(added=[
            _cat_txn(account.plaid_account_id, "a", 30.0, "Local Market", "FOOD_AND_DRINK", "FOOD_AND_DRINK_GROCERIES"),
            _cat_txn(account.plaid_account_id, "b", 20.0, "Bistro 44", "FOOD_AND_DRINK", "FOOD_AND_DRINK_RESTAURANT"),
            _cat_txn(account.plaid_account_id, "c", 10.0, "Deleted Thing", "FOOD_AND_DRINK", "FOOD_AND_DRINK_RESTAURANT"),
        ])

    fake_plaid_client.transactions_sync = replay
    resp = client.post(f"/api/plaid/items/{item.id}/rescan-categories")
    assert resp.status_code == 200, resp.text
    assert calls == [None]                                   # started from scratch
    got = {r.external_id: _category_name(db, r.category_id) for r in db.query(TransactionModel)}
    assert got == {"a": "Groceries", "b": "Gas"}             # a filled; b (user's) untouched; c stays deleted


def test_rescan_rejects_an_investments_item(client, db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    item.purpose = "investments"
    db.commit()
    assert client.post(f"/api/plaid/items/{item.id}/rescan-categories").status_code == 400


# ── "Ask the bank to re-check" (v0.13.6) ────────────────────────────────────────────────────────────────────────────────────────────

def test_recheck_asks_plaid_to_refresh_then_syncs(client, db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    asked = []
    fake_plaid_client.transactions_refresh = lambda req: asked.append(req.access_token) or {}
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[_txn(account.plaid_account_id, "t9", 12.0, "Coffee Bar")])

    resp = client.post(f"/api/plaid/items/{item.id}/recheck")

    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body["asked"] is True and body["note"] is None
    assert body["added"] == 1
    assert asked == ["access-sandbox-token"]
    assert db.query(TransactionModel).filter_by(external_id="t9").count() == 1


def test_recheck_still_syncs_when_plaid_refuses_the_ask(client, db, fake_plaid_client, test_user_id):
    import plaid

    item = _make_item(db, test_user_id)
    account = _make_account(db, item)

    def refuse(req):
        raise plaid.ApiException(status=400, reason="Bad Request", http_resp=None)

    fake_plaid_client.transactions_refresh = refuse
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[_txn(account.plaid_account_id, "t1", 5.0, "Kiosk")])

    resp = client.post(f"/api/plaid/items/{item.id}/recheck")

    assert resp.status_code == 200, resp.text
    body = resp.json()
    assert body["asked"] is False and body["note"]          # says why Plaid was not asked
    assert body["added"] == 1                                # the normal sync still ran
    assert body["follow_up_seconds"] == 0
    db.refresh(item)
    assert item.health == "healthy"                          # a refused ask is not a bank failure


def test_recheck_is_limited_to_one_ask_every_couple_of_minutes(client, db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    _make_account(db, item)
    calls = []
    fake_plaid_client.transactions_refresh = lambda req: calls.append(1) or {}
    fake_plaid_client.transactions_sync = lambda req: _sync_response()

    assert client.post(f"/api/plaid/items/{item.id}/recheck").status_code == 200
    again = client.post(f"/api/plaid/items/{item.id}/recheck")

    assert again.status_code == 429
    assert int(again.headers["Retry-After"]) > 0
    assert calls == [1]                                      # Plaid was asked once, not twice


def test_recheck_schedules_follow_up_syncs_only_when_plaid_accepted(client, db, fake_plaid_client, test_user_id, monkeypatch):
    from services import plaid_service

    item = _make_item(db, test_user_id)
    _make_account(db, item)
    monkeypatch.setattr(plaid_service, "RECHECK_FOLLOW_UPS", (60, 180))
    scheduled = []
    monkeypatch.setattr(plaid_service, "_run_later", lambda seconds, fn, *a: scheduled.append((seconds, fn, a)))
    fake_plaid_client.transactions_refresh = lambda req: {}
    fake_plaid_client.transactions_sync = lambda req: _sync_response()

    body = client.post(f"/api/plaid/items/{item.id}/recheck").json()

    assert body["follow_up_seconds"] == 60
    assert [(s, a) for s, _, a in scheduled] == [(60, (item.id,)), (180, (item.id,))]


def test_recheck_follow_up_syncs_the_bank_on_its_own(db, fake_plaid_client, test_user_id):
    from services import plaid_service

    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    fake_plaid_client.transactions_sync = lambda req: _sync_response(added=[_txn(account.plaid_account_id, "late", 20.0, "Late Charge")])

    plaid_service._follow_up_sync(item.id)

    assert db.query(TransactionModel).filter_by(external_id="late").count() == 1


def test_recheck_rejects_an_investments_bank_and_unknown_or_foreign_ids(client, db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    item.purpose = "investments"
    db.commit()
    assert client.post(f"/api/plaid/items/{item.id}/recheck").status_code == 400
    assert client.post("/api/plaid/items/99999/recheck").status_code == 404


def test_recheck_on_a_bank_that_needs_the_member_does_not_ask_plaid(client, db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    _make_account(db, item)
    item.health = "needs_login"
    item.error_code = "ITEM_LOGIN_REQUIRED"
    db.commit()
    fake_plaid_client.transactions_refresh = lambda req: pytest.fail("Plaid must not be asked for a bank that needs a re-login")
    fake_plaid_client.item_get = lambda req: {"item": {"error": {"error_code": "ITEM_LOGIN_REQUIRED", "error_message": "login"}}}

    resp = client.post(f"/api/plaid/items/{item.id}/recheck")

    assert resp.status_code == 400


# ── the member's choices survive bank updates; only card payments are hidden (#7, #8) ──

def _sync(db, fake_plaid_client, item, **changes):
    fake_plaid_client.transactions_sync = lambda req: _sync_response(**changes)
    return plaid_sync_service.sync_item(db, item)


def test_modified_keeps_the_kind_the_member_chose(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    txn = _txn("acc-1", "t1", 500.0, "ONLINE MOVE 7731")
    _sync(db, fake_plaid_client, item, added=[txn])
    row = db.query(TransactionModel).filter_by(account_id=account.id).one()
    row.kind = "hysa_to"
    db.commit()

    _sync(db, fake_plaid_client, item, modified=[txn], next_cursor="c2")

    db.refresh(row)
    assert row.kind == "hysa_to"


def test_modified_reclassifies_when_the_money_turns_around(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    _sync(db, fake_plaid_client, item, added=[_txn("acc-1", "t1", 20.0, "STORE")])
    _sync(db, fake_plaid_client, item, modified=[_txn("acc-1", "t1", -20.0, "STORE")], next_cursor="c2")
    assert db.query(TransactionModel).filter_by(account_id=account.id).one().kind == "income"


@pytest.mark.parametrize("removal_first", [False, True])
def test_posted_charge_keeps_the_pending_lines_edits(db, fake_plaid_client, test_user_id, removal_first):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    _sync(db, fake_plaid_client, item, added=[dict(_txn("acc-1", "pend", 40.0, "DINER"), pending=True)])
    row = db.query(TransactionModel).filter_by(account_id=account.id).one()
    row_id = row.id
    row.description, row.original_description = "Team lunch", "DINER"
    row.is_shared, row.others_share = True, 30.0
    db.commit()
    posted = dict(_txn("acc-1", "post", 46.0, "DINER"), pending_transaction_id="pend")
    gone = [{"account_id": "acc-1", "transaction_id": "pend"}]

    if removal_first:  # the removal can arrive on an earlier page than the posted charge
        pages = iter([
            _sync_response(removed=gone, has_more=True, next_cursor="p1"),
            _sync_response(added=[posted], next_cursor="p2"),
        ])
        fake_plaid_client.transactions_sync = lambda req: next(pages)
        plaid_sync_service.sync_item(db, item)
    else:
        _sync(db, fake_plaid_client, item, added=[posted], removed=gone, next_cursor="c2")

    db.expire_all()
    rows = db.query(TransactionModel).filter_by(account_id=account.id).all()
    assert [(r.id, r.external_id, r.description, r.amount, r.is_shared, r.others_share) for r in rows] == [
        (row_id, "post", "Team lunch", -46.0, True, 30.0)
    ]


@pytest.mark.parametrize("name,primary,kind", [
    ("CITY POWER AUTOPAY", None, "expense"),
    ("WIRELESS DES:PAYMENT ID:1", None, "expense"),
    # A loan payment the app cannot place is shown for the member to file (see test_income_credits_hysa), never hidden.
    ("HOME LENDER AUTOPAY", "LOAN_PAYMENTS", "uncategorized"),
])
def test_automatic_bills_from_a_bank_account_are_not_hidden(db, fake_plaid_client, test_user_id, name, primary, kind):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    _sync(db, fake_plaid_client, item, added=[_txn("acc-1", "t1", 80.0, name, pfc_primary=primary)])
    assert db.query(TransactionModel).filter_by(account_id=account.id).one().kind == kind


@pytest.mark.parametrize("name", [
    "CAPITAL ONE AUTOPAY PYMT", "CHASE CREDIT CRD DES:EPAY", "AMEX EPAYMENT DES:PAYMENT", "Payment to Chase card ending in 1234",
])
def test_card_payments_from_a_bank_account_stay_hidden(db, fake_plaid_client, test_user_id, name):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    _sync(db, fake_plaid_client, item, added=[_txn("acc-1", "t1", 80.0, name)])
    assert db.query(TransactionModel).filter_by(account_id=account.id).one().kind == "billpay"


def test_plaid_card_payment_category_hides_a_payment_with_no_card_wording(db, fake_plaid_client, test_user_id):
    item = _make_item(db, test_user_id)
    account = _make_account(db, item)
    txn = _cat_txn("acc-1", "t1", 80.0, "ONLINE PMT 991", "LOAN_PAYMENTS", "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT")
    _sync(db, fake_plaid_client, item, added=[txn])
    assert db.query(TransactionModel).filter_by(account_id=account.id).one().kind == "billpay"
