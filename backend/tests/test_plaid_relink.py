"""Connecting a bank again after its link is gone (removed, or revoked by the bank): the new connection takes over the existing accounts
and its first sync recognises the transactions already stored instead of importing 730 days a second time."""
from datetime import date

import pytest
from cryptography.fernet import Fernet

from core import config, plaid_crypto
from models.account import AccountModel
from models.category import CategoryModel
from models.plaid_item import PlaidItemEventModel, PlaidItemModel
from models.transaction import TransactionModel
from services import plaid_health_service as hs
from services import plaid_sync_service
from ledger_helpers import ledger_of


@pytest.fixture(autouse=True)
def _encryption_key(monkeypatch):
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())


def _old_item(db, user_id, item_id="old-item", status="disconnected", health="healthy", institution="ins_1", token=True):
    item = PlaidItemModel(user_id=user_id, ledger_id=ledger_of(user_id), item_id=item_id, institution_id=institution, institution_name="Platypus Bank",
                          status=status, health=health, purpose="expenses",
                          access_token_encrypted=plaid_crypto.encrypt_token("old-token") if token else None)
    db.add(item)
    db.commit()
    return item


def _old_account(db, item, name="Plaid Checking ••1111", acct="old-acc-1"):
    a = AccountModel(user_id=item.user_id, ledger_id=item.ledger_id, name=name, type="checking", balance=100.0, is_plaid_linked=True,
                     plaid_item_id=item.id, plaid_account_id=acct)
    db.add(a)
    db.commit()
    return a


def _txn_row(db, account, ext, when, amount, desc, **kw):
    r = TransactionModel(user_id=account.user_id, account_id=account.id, date=when, description=desc, amount=amount, kind="expense",
                         source="plaid", external_id=ext, **kw)
    db.add(r)
    db.commit()
    return r


def _plaid_txn(acct, tid, when, amount, name):
    return {"account_id": acct, "transaction_id": tid, "amount": -amount, "name": name, "merchant_name": None, "date": when, "pending": False,
            "pending_transaction_id": None, "location": {}, "personal_finance_category": None, "payment_channel": "in store"}


def _relink(client, fake, mask="1111", institution="ins_1", new_acct="new-acc-1"):
    fake.item_public_token_exchange = lambda req: {"access_token": "new-token", "item_id": "new-item"}
    fake.accounts_get = lambda req: {"accounts": [{"account_id": new_acct, "name": "Plaid Checking", "mask": mask, "type": "depository",
                                                   "subtype": "checking", "balances": {"current": 250.0}}]}
    item = client.post("/api/plaid/exchange_public_token", json={"public_token": "pt", "institution_id": institution,
                                                                  "institution_name": "Platypus Bank"}).json()["item"]
    return item["id"]


def test_a_new_link_is_offered_the_old_account_with_the_same_last_digits(client, db, fake_plaid_client, test_user_id):
    old = _old_item(db, test_user_id)
    acct = _old_account(db, old)
    new_id = _relink(client, fake_plaid_client)
    options = client.get(f"/api/plaid/items/{new_id}/accounts").json()
    assert options[0]["adopt_candidate"] == {"account_id": acct.id, "name": "Plaid Checking ••1111", "balance": 100.0}


def test_no_candidate_when_the_digits_differ_the_bank_differs_or_the_old_link_still_works(client, db, fake_plaid_client, test_user_id):
    old = _old_item(db, test_user_id)
    _old_account(db, old)
    new_id = _relink(client, fake_plaid_client, mask="9999")
    assert client.get(f"/api/plaid/items/{new_id}/accounts").json()[0]["adopt_candidate"] is None


def test_a_different_institution_is_never_a_candidate(client, db, fake_plaid_client, test_user_id):
    old = _old_item(db, test_user_id, institution="ins_OTHER")
    _old_account(db, old)
    new_id = _relink(client, fake_plaid_client, institution="ins_1")
    assert client.get(f"/api/plaid/items/{new_id}/accounts").json()[0]["adopt_candidate"] is None


def test_an_account_on_a_connection_that_still_works_cannot_be_taken_over(client, db, fake_plaid_client, test_user_id):
    live = _old_item(db, test_user_id, item_id="live", status="active")
    acct = _old_account(db, live)
    new_id = _relink(client, fake_plaid_client)
    assert client.get(f"/api/plaid/items/{new_id}/accounts").json()[0]["adopt_candidate"] is None
    resp = client.post(f"/api/plaid/items/{new_id}/accounts", json={"plaid_account_ids": ["new-acc-1"], "adopt": {"new-acc-1": acct.id}})
    assert resp.status_code == 400 and "still works" in resp.json()["detail"]


def test_committing_with_adopt_reattaches_the_existing_account_and_removes_the_empty_old_link(client, db, fake_plaid_client, test_user_id):
    old = _old_item(db, test_user_id)
    acct = _old_account(db, old)
    old_id = old.id
    new_id = _relink(client, fake_plaid_client)
    resp = client.post(f"/api/plaid/items/{new_id}/accounts", json={"plaid_account_ids": ["new-acc-1"], "adopt": {"new-acc-1": acct.id}})
    assert resp.status_code == 201, resp.text
    assert [a["id"] for a in resp.json()] == [acct.id]                       # the same account, not a second one
    db.expire_all()
    a = db.get(AccountModel, acct.id)
    assert (a.plaid_item_id, a.plaid_account_id, a.plaid_adopt_dedup) == (new_id, "new-acc-1", True)
    assert db.query(AccountModel).count() == 1
    assert db.get(PlaidItemModel, old_id) is None                            # nothing left on it
    assert [e.kind for e in db.query(PlaidItemEventModel).filter(PlaidItemEventModel.item_id == new_id)] == ["relinked"]


def test_declining_to_adopt_creates_a_new_account_and_leaves_the_old_one_alone(client, db, fake_plaid_client, test_user_id):
    old = _old_item(db, test_user_id)
    acct = _old_account(db, old)
    new_id = _relink(client, fake_plaid_client)
    client.post(f"/api/plaid/items/{new_id}/accounts", json={"plaid_account_ids": ["new-acc-1"]})
    db.expire_all()
    assert db.query(AccountModel).count() == 2
    assert sorted(a.name for a in db.query(AccountModel)) == ["Plaid Checking ••1111", "Plaid Checking ••1111 (new)"]   # no name clash
    assert db.get(AccountModel, acct.id).plaid_item_id == old.id and db.get(PlaidItemModel, old.id) is not None


def test_a_revoked_link_is_released_at_plaid_when_its_accounts_move_to_the_new_one(client, db, fake_plaid_client, test_user_id):
    old = _old_item(db, test_user_id, status="error", health="revoked")
    acct = _old_account(db, old)
    removed = []
    fake_plaid_client.item_remove = lambda req: removed.append(req.access_token) or {}
    new_id = _relink(client, fake_plaid_client)
    client.post(f"/api/plaid/items/{new_id}/accounts", json={"plaid_account_ids": ["new-acc-1"], "adopt": {"new-acc-1": acct.id}})
    assert removed == ["old-token"]


# ---------------------------------------------------------------- the first sync after a re-link --------------------------------------

def _adopt(client, db, fake, user_id, rows):
    old = _old_item(db, user_id)
    acct = _old_account(db, old)
    stored = [_txn_row(db, acct, *r[:4], **r[4]) if len(r) == 5 else _txn_row(db, acct, *r) for r in rows]
    new_id = _relink(client, fake)
    client.post(f"/api/plaid/items/{new_id}/accounts", json={"plaid_account_ids": ["new-acc-1"], "adopt": {"new-acc-1": acct.id}})
    db.expire_all()   # the API committed the takeover in its own session
    item = db.get(PlaidItemModel, new_id)
    return item, acct, stored


def _sync_with(fake, db, item, txns):
    fake.transactions_sync = lambda req: {"added": txns, "modified": [], "removed": [], "has_more": False, "next_cursor": "after-relink"}
    fake.accounts_get = lambda req: {"accounts": []}
    return plaid_sync_service.sync_item(db, item)


def test_transactions_already_stored_are_matched_not_imported_again_and_keep_the_members_edits(client, db, fake_plaid_client, test_user_id):
    cat = CategoryModel(name="Coffee", kind="expense", user_id=test_user_id, ledger_id=ledger_of(test_user_id))
    db.add(cat)
    db.commit()
    item, acct, stored = _adopt(client, db, fake_plaid_client, test_user_id, [
        ("old-1", date(2026, 8, 1), -4.5, "STARBUCKS #123", {"category_id": cat.id}),
        ("old-2", date(2026, 8, 2), -60.0, "SHELL OIL", {}),
    ])
    stored[0].description = "Starbucks"            # the member renamed it; the bank's wording is kept in original_description
    stored[0].original_description = "STARBUCKS #123"
    db.commit()
    result = _sync_with(fake_plaid_client, db, item, [
        _plaid_txn("new-acc-1", "new-1", date(2026, 8, 1), -4.5, "STARBUCKS #123"),
        _plaid_txn("new-acc-1", "new-2", date(2026, 8, 2), -60.0, "SHELL OIL"),
        _plaid_txn("new-acc-1", "new-3", date(2026, 8, 3), -12.0, "A GENUINELY NEW CHARGE"),
    ])
    assert result["added"] == 1                                                  # only the truly new one
    db.expire_all()
    rows = db.query(TransactionModel).filter(TransactionModel.account_id == acct.id).order_by(TransactionModel.date).all()
    assert [(r.external_id, r.description) for r in rows] == [("new-1", "Starbucks"), ("new-2", "SHELL OIL"), ("new-3", "A Genuinely New Charge")]
    assert rows[0].category_id == cat.id                                         # the member's work survived the re-link


def test_two_identical_charges_on_one_day_match_two_stored_rows_not_one_twice(client, db, fake_plaid_client, test_user_id):
    item, acct, _ = _adopt(client, db, fake_plaid_client, test_user_id, [
        ("old-1", date(2026, 8, 1), -3.0, "VENDING", {}),
        ("old-2", date(2026, 8, 1), -3.0, "VENDING", {}),
    ])
    result = _sync_with(fake_plaid_client, db, item, [
        _plaid_txn("new-acc-1", "new-1", date(2026, 8, 1), -3.0, "VENDING"),
        _plaid_txn("new-acc-1", "new-2", date(2026, 8, 1), -3.0, "VENDING"),
        _plaid_txn("new-acc-1", "new-3", date(2026, 8, 1), -3.0, "VENDING"),   # a third one the old link never had
    ])
    assert result["added"] == 1
    db.expire_all()
    assert db.query(TransactionModel).filter(TransactionModel.account_id == acct.id).count() == 3


def test_a_charge_that_moved_a_day_between_pending_and_posted_still_matches(client, db, fake_plaid_client, test_user_id):
    item, acct, _ = _adopt(client, db, fake_plaid_client, test_user_id, [("old-1", date(2026, 8, 1), -9.0, "DINER", {})])
    result = _sync_with(fake_plaid_client, db, item, [_plaid_txn("new-acc-1", "new-1", date(2026, 8, 2), -9.0, "DINER")])
    assert result["added"] == 0


def test_the_same_amount_with_different_wording_is_a_different_transaction(client, db, fake_plaid_client, test_user_id):
    item, acct, _ = _adopt(client, db, fake_plaid_client, test_user_id, [("old-1", date(2026, 8, 1), -9.0, "DINER", {})])
    result = _sync_with(fake_plaid_client, db, item, [_plaid_txn("new-acc-1", "new-1", date(2026, 8, 1), -9.0, "PHARMACY")])
    assert result["added"] == 1


def test_the_matching_runs_for_the_first_sync_only_and_a_second_sync_is_a_no_op(client, db, fake_plaid_client, test_user_id):
    item, acct, _ = _adopt(client, db, fake_plaid_client, test_user_id, [("old-1", date(2026, 8, 1), -9.0, "DINER", {})])
    first = [_plaid_txn("new-acc-1", "new-1", date(2026, 8, 1), -9.0, "DINER")]
    assert _sync_with(fake_plaid_client, db, item, first)["added"] == 0
    db.expire_all()
    assert db.get(AccountModel, acct.id).plaid_adopt_dedup is False
    assert _sync_with(fake_plaid_client, db, db.get(PlaidItemModel, item.id), first)["added"] == 0     # already known by its new id
    assert db.query(TransactionModel).filter(TransactionModel.account_id == acct.id).count() == 1


def test_an_ordinary_new_account_is_not_matched_against_anything(client, db, fake_plaid_client, test_user_id):
    fake_plaid_client.item_public_token_exchange = lambda req: {"access_token": "t", "item_id": "i"}
    fake_plaid_client.accounts_get = lambda req: {"accounts": [{"account_id": "a1", "name": "Checking", "mask": "1", "type": "depository", "subtype": "checking",
                                                                "balances": {"current": 1.0}}]}
    new_id = client.post("/api/plaid/exchange_public_token", json={"public_token": "p"}).json()["item"]["id"]
    client.post(f"/api/plaid/items/{new_id}/accounts", json={"plaid_account_ids": ["a1"]})
    item = db.get(PlaidItemModel, new_id)
    acct = db.query(AccountModel).filter(AccountModel.plaid_item_id == new_id).one()
    assert acct.plaid_adopt_dedup is False
    assert _sync_with(fake_plaid_client, db, item, [_plaid_txn("a1", "t1", date(2026, 8, 1), -1.0, "X")])["added"] == 1


# ── the same bank linked a second time while the first link still works ────────

def _second_link(client, fake, first_accounts, new_mask="1111"):
    """accounts_get answers per connection: the old one lists what it holds, the new one what Plaid now offers."""
    fake.item_public_token_exchange = lambda req: {"access_token": "new-token", "item_id": "new-item"}
    offered = [{"account_id": "new-acc-1", "name": "Plaid Checking", "mask": new_mask, "type": "depository", "subtype": "checking",
                "balances": {"current": 250.0}}]
    fake.accounts_get = lambda req: {"accounts": first_accounts if req.access_token == "old-token" else offered}
    return client.post("/api/plaid/exchange_public_token", json={"public_token": "pt", "institution_id": "ins_1",
                                                                  "institution_name": "Platypus Bank"}).json()["item"]["id"]


_HELD = [{"account_id": "old-acc-1", "name": "Plaid Checking", "mask": "1111", "type": "depository", "subtype": "checking",
          "balances": {"current": 100.0}}]


def test_an_account_another_working_link_already_added_is_flagged_even_after_a_rename(client, db, fake_plaid_client, test_user_id):
    old = _old_item(db, test_user_id, status="active")
    acct = _old_account(db, old, name="House money")
    new_id = _second_link(client, fake_plaid_client, _HELD)
    option = client.get(f"/api/plaid/items/{new_id}/accounts").json()[0]
    assert option["duplicate_of"] == {"account_id": acct.id, "name": "House money"}
    assert option["adopt_candidate"] is None


def test_a_different_account_at_the_same_bank_is_not_a_duplicate(client, db, fake_plaid_client, test_user_id):
    old = _old_item(db, test_user_id, status="active")
    _old_account(db, old)
    new_id = _second_link(client, fake_plaid_client, _HELD, new_mask="2222")
    assert client.get(f"/api/plaid/items/{new_id}/accounts").json()[0]["duplicate_of"] is None


def test_a_failing_link_is_not_asked_and_its_accounts_are_matched_by_name(client, db, fake_plaid_client, test_user_id):
    old = _old_item(db, test_user_id, status="error", health="needs_login")
    acct = _old_account(db, old)
    new_id = _second_link(client, fake_plaid_client, [])
    assert client.get(f"/api/plaid/items/{new_id}/accounts").json()[0]["duplicate_of"] == {"account_id": acct.id, "name": acct.name}


def test_duplicates_are_found_in_real_sdk_objects(client, db, fake_plaid_client, test_user_id):
    """Plaid's subtype is an SDK enum object, not a string (invariant 18): both sides must read it the same way."""
    from plaid.model.account_balance import AccountBalance
    from plaid.model.account_base import AccountBase
    from plaid.model.account_subtype import AccountSubtype
    from plaid.model.account_type import AccountType

    def sdk(account_id):
        return AccountBase(account_id=account_id, name="Plaid Checking", official_name=None, mask="1111",
                           type=AccountType("depository"), subtype=AccountSubtype("checking"),
                           balances=AccountBalance(available=None, current=100.0, limit=None, iso_currency_code="USD", unofficial_currency_code=None))

    old = _old_item(db, test_user_id, status="active")
    acct = _old_account(db, old, name="House money")
    new_id = _second_link(client, fake_plaid_client, [])
    fake_plaid_client.accounts_get = lambda req: {"accounts": [sdk("old-acc-1" if req.access_token == "old-token" else "new-acc-1")]}
    assert client.get(f"/api/plaid/items/{new_id}/accounts").json()[0]["duplicate_of"] == {"account_id": acct.id, "name": "House money"}
