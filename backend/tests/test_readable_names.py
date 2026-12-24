"""Readable transaction names (v0.13.0): `core.readable_name` (pure), the Plaid and import wiring, and "tidy existing names".

The bank's wording is never lost (it is kept as `original_description`), classification keeps reading it, and recurring-charge
grouping (`merchant_normalized`) keeps being made from it, so turning this on never splits an existing group."""
from datetime import date

import pytest
from cryptography.fernet import Fernet

from core import config, plaid_crypto
from core.readable_name import plaid_display, tidy
from models.account import AccountModel
from models.description_rule import DescriptionRuleModel
from models.plaid_item import PlaidItemModel
from models.transaction import TransactionModel
from services import expense_import_service as imp, name_tidy_service, plaid_sync_service
from ledger_helpers import ledger_of, user_in_new_ledger


# ── tidy(): the local clean-up ───────────────────────────────────────────────

@pytest.mark.parametrize("raw,expected", [
    # bank boilerplate and processor prefixes
    ("SQ *BLUE BOTTLE COFFEE 8005551234", "Blue Bottle Coffee"),
    ("TST* JOES DINER", "Joes Diner"),
    ("PAYPAL *SPOTIFY", "Spotify"),
    ("PURCHASE AUTHORIZED ON 11/27 SQ *CAFE ROMA", "Cafe Roma"),
    ("CHECKCARD 1127 SHELL OIL 57444", "Shell Oil"),
    ("PURCHASE AUTHORIZED ON 11/12 SHELL OIL 57444 SEATTLE WA", "Shell Oil Seattle WA"),   # a store number before "CITY ST"
    ("MAIN ST 12345 APARTMENTS", "Main St 12345 Apartments"),                              # not before a state code: kept
    # store numbers, reference numbers, phone numbers
    ("WM SUPERCENTER #1234", "Walmart"),
    ("SOME HARDWARE #88 ", "Some Hardware"),
    ("NETFLIX.COM 866-579-7172", "Netflix"),
    ("7-ELEVEN 34567", "7-Eleven"),
    # a few unambiguous aliases
    ("WHOLEFDS MKT #10289 SEATTLE WA", "Whole Foods"),
    ("AMZN Mktp US*2K4AB9", "Amazon"),
    ("UBER *EATS PENDING", "Uber Eats"),
    ("UBER *TRIP HELP.UBER.COM", "Uber"),
    ("MCDONALD'S F12345", "McDonald's"),
    ("COSTCO GAS #123", "Costco Gas"),
    # SHOUTING becomes Title Case, keeping acronyms, small words and a trailing state code
    ("BED BATH AND BEYOND #123", "Bed Bath and Beyond"),
    ("ATM WITHDRAWAL 123 MAIN ST", "ATM Withdrawal 123 Main St"),
    ("AT&T BILL PAYMENT", "AT&T Bill Payment"),
    ("CAFE ROMA SEATTLE WA", "Cafe Roma Seattle WA"),
    ("ZELLE PAYMENT TO JOHN SMITH 12345678901", "Zelle Payment to John Smith"),
    # things that must NOT change
    ("Rent", "Rent"),
    ("Whole Foods Market", "Whole Foods Market"),   # already readable: an alias never shortens it
    ("Amazon Web Services", "Amazon Web Services"),
    ("already Nicely Named", "already Nicely Named"),
    ("CHECK 1234", "Check 1234"),                    # the check number is the point
    ("Check #1234", "Check #1234"),
    ("", ""),
    ("   ", ""),
])
def test_tidy(raw, expected):
    assert tidy(raw) == expected


def test_tidy_never_returns_less_than_something_readable():
    assert tidy("#12345") == "#12345"           # cleaning would leave nothing, so the text comes back
    assert tidy("SQ *") == "SQ *"
    assert len(tidy("A" * 500)) == 200           # capped


def test_tidy_uses_the_known_city_and_state_to_cut_a_trailing_location():
    assert tidy("SOME LOCAL SHOP BELLEVUE WA", city="Bellevue", region="WA") == "Some Local Shop"
    assert tidy("SOME LOCAL SHOP BELLEVUE WA") == "Some Local Shop Bellevue WA"   # no city known: nothing is guessed


def test_tidy_is_idempotent():
    for raw in ("SQ *BLUE BOTTLE COFFEE 8005551234", "WHOLEFDS MKT #10289", "BED BATH AND BEYOND #123", "Rent"):
        once = tidy(raw)
        assert tidy(once) == once


# ── plaid_display(): Plaid's own name ────────────────────────────────────────

def test_plaid_display_prefers_merchant_name():
    assert plaid_display({"merchant_name": " Blue Bottle Coffee ", "counterparties": []}) == "Blue Bottle Coffee"


def test_plaid_display_falls_back_to_a_confident_merchant_counterparty():
    t = {"merchant_name": None, "counterparties": [
        {"name": "Zelle", "type": "payment_app", "confidence_level": "VERY_HIGH"},      # who was paid? not Zelle
        {"name": "Acme", "type": "merchant", "confidence_level": "LOW"},                  # not sure enough
        {"name": "Employer Inc", "type": "income_source", "confidence_level": "HIGH"},
    ]}
    assert plaid_display(t) == "Employer Inc"


def test_plaid_display_has_nothing_when_nothing_is_trustworthy():
    assert plaid_display({"merchant_name": None, "counterparties": [{"name": "Acme", "type": "merchant", "confidence_level": "MEDIUM"}]}) is None
    assert plaid_display({"merchant_name": None, "counterparties": None}) is None
    assert plaid_display({}) is None


# ── Plaid sync ───────────────────────────────────────────────────────────────

@pytest.fixture(autouse=True)
def _encryption_key(monkeypatch):
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())


@pytest.fixture(autouse=True)
def _mock_balance_refresh(fake_plaid_client):
    fake_plaid_client.accounts_get = lambda req: {"accounts": []}


def _item_account(db, user_id):
    item = PlaidItemModel(user_id=user_id, ledger_id=ledger_of(user_id), item_id="item-r",
                          access_token_encrypted=plaid_crypto.encrypt_token("tok"), institution_name="Platypus Bank",
                          status="active", cursor=None)
    db.add(item)
    db.commit()
    db.refresh(item)
    account = AccountModel(user_id=user_id, ledger_id=ledger_of(user_id), name="Plaid Checking", type="checking", balance=0.0,
                           is_plaid_linked=True, plaid_item_id=item.id, plaid_account_id="acc-r")
    db.add(account)
    db.commit()
    db.refresh(account)
    return item, account


def _t(account, tid, amount, name, **extra):
    base = {"account_id": account.plaid_account_id, "transaction_id": tid, "amount": amount, "name": name, "merchant_name": None,
            "date": date(2026, 11, 3), "personal_finance_category": None, "counterparties": [], "location": {}}
    base.update(extra)
    return base


def _sync(fake_plaid_client, item, db, added=None, modified=None):
    fake_plaid_client.transactions_sync = lambda req: {"added": added or [], "modified": modified or [], "removed": [],
                                                      "has_more": False, "next_cursor": "c"}
    plaid_sync_service.sync_item(db, item)


def test_a_synced_line_shows_plaids_merchant_name_and_keeps_the_bank_wording(db, fake_plaid_client, test_user_id):
    item, acct = _item_account(db, test_user_id)
    _sync(fake_plaid_client, item, db, added=[_t(acct, "p1", 6.5, "SQ *BLUE BOTTLE COFFEE 8005551234", merchant_name="Blue Bottle Coffee")])
    row = db.query(TransactionModel).filter_by(external_id="p1").one()
    assert row.description == "Blue Bottle Coffee"
    assert row.original_description == "SQ *BLUE BOTTLE COFFEE 8005551234"
    # grouping is still made from the bank's wording, so an existing recurring group does not split
    assert row.merchant_normalized == "sq *blue bottle coffee 8005551234"


def test_a_synced_line_without_a_merchant_is_tidied_locally_using_plaids_city(db, fake_plaid_client, test_user_id):
    item, acct = _item_account(db, test_user_id)
    _sync(fake_plaid_client, item, db, added=[_t(acct, "p2", 20.0, "CORNER HARDWARE #88 BELLEVUE WA",
                                                  location={"city": "Bellevue", "region": "WA"})])
    row = db.query(TransactionModel).filter_by(external_id="p2").one()
    assert row.description == "Corner Hardware"
    assert row.original_description == "CORNER HARDWARE #88 BELLEVUE WA"


def test_an_already_readable_line_is_left_alone_and_has_no_original(db, fake_plaid_client, test_user_id):
    item, acct = _item_account(db, test_user_id)
    _sync(fake_plaid_client, item, db, added=[_t(acct, "p3", 9.0, "Corner Cafe", merchant_name="Corner Cafe")])
    row = db.query(TransactionModel).filter_by(external_id="p3").one()
    assert (row.description, row.original_description) == ("Corner Cafe", None)


def test_classification_still_reads_the_banks_wording(db, fake_plaid_client, test_user_id):
    """Zelle detection is on the bank's own text; a readable name must not hide it."""
    item, acct = _item_account(db, test_user_id)
    _sync(fake_plaid_client, item, db, added=[_t(acct, "p4", 40.0, "ZELLE PAYMENT TO JOHN SMITH 12345678901")])
    row = db.query(TransactionModel).filter_by(external_id="p4").one()
    assert row.description == "Zelle Payment to John Smith"
    assert row.kind == "expense"          # paying someone by Zelle is spending, found from the raw wording


def test_a_rename_rule_beats_plaids_name(db, fake_plaid_client, test_user_id):
    item, acct = _item_account(db, test_user_id)
    db.add(DescriptionRuleModel(user_id=test_user_id, ledger_id=ledger_of(test_user_id), match_text="BLUE BOTTLE",
                                new_name="Morning coffee"))
    db.commit()
    _sync(fake_plaid_client, item, db, added=[_t(acct, "p5", 6.5, "SQ *BLUE BOTTLE COFFEE", merchant_name="Blue Bottle Coffee")])
    row = db.query(TransactionModel).filter_by(external_id="p5").one()
    assert (row.description, row.original_description) == ("Morning coffee", "SQ *BLUE BOTTLE COFFEE")
    assert row.merchant_normalized == "morning coffee"   # a rule renames the group too, as before


def test_a_modified_line_is_renamed_the_same_way(db, fake_plaid_client, test_user_id):
    item, acct = _item_account(db, test_user_id)
    _sync(fake_plaid_client, item, db, added=[_t(acct, "p6", 6.5, "SQ *BLUE BOTTLE")])
    _sync(fake_plaid_client, item, db, modified=[_t(acct, "p6", 6.75, "SQ *BLUE BOTTLE COFFEE 800", merchant_name="Blue Bottle Coffee")])
    row = db.query(TransactionModel).filter_by(external_id="p6").one()
    assert (row.description, row.original_description, row.amount) == ("Blue Bottle Coffee", "SQ *BLUE BOTTLE COFFEE 800", -6.75)


def test_a_bank_update_does_not_undo_a_name_the_member_typed(db, fake_plaid_client, test_user_id):
    """Found while testing v0.13.0: a `modified` event (pending -> posted) overwrote a hand-edited description."""
    item, acct = _item_account(db, test_user_id)
    _sync(fake_plaid_client, item, db, added=[_t(acct, "p7", 6.5, "SQ *BLUE BOTTLE COFFEE")])
    row = db.query(TransactionModel).filter_by(external_id="p7").one()
    row.original_description, row.description = row.original_description or row.description, "My morning coffee"   # as the app's edit does
    db.commit()
    _sync(fake_plaid_client, item, db, modified=[_t(acct, "p7", 6.75, "SQ *BLUE BOTTLE COFFEE 800555")])
    db.expire_all()
    row = db.query(TransactionModel).filter_by(external_id="p7").one()
    assert row.description == "My morning coffee"
    assert row.original_description == "SQ *BLUE BOTTLE COFFEE 800555"    # the bank's newest wording, so rules still match
    assert row.amount == -6.75                                              # everything else still updates


def test_a_bank_update_still_renames_a_line_the_system_named(db, fake_plaid_client, test_user_id):
    item, acct = _item_account(db, test_user_id)
    _sync(fake_plaid_client, item, db, added=[_t(acct, "p8", 6.5, "SQ *BLUE BOTTLE COFFEE")])
    _sync(fake_plaid_client, item, db, modified=[_t(acct, "p8", 6.5, "SQ *BLUE BOTTLE COFFEE 800555", merchant_name="Blue Bottle Coffee Co")])
    row = db.query(TransactionModel).filter_by(external_id="p8").one()
    assert row.description == "Blue Bottle Coffee Co"


# ── imports ──────────────────────────────────────────────────────────────────

def _checking(db, user_id, name="Everyday"):
    a = AccountModel(user_id=user_id, ledger_id=ledger_of(user_id), name=name, type="Checking Acc", balance=0.0)
    db.add(a)
    db.commit()
    db.refresh(a)
    return a


CSV = (b"Date,Description,Amount,Balance\n"
       b"01/15/2026,SQ *BLUE BOTTLE COFFEE 8005551234,-6.50,100.00\n"
       b"01/16/2026,Rent,-1300.00,50.00\n")


def test_an_imported_line_is_tidied_and_the_preview_shows_the_saved_name(db, test_user_id, test_scope):
    acct = _checking(db, test_user_id)
    preview = imp.import_expenses(db, acct.id, "s.csv", CSV, apply=False, scope=test_scope)
    assert sorted(r["description"] for r in preview["transactions"]) == ["Blue Bottle Coffee", "Rent"]
    imp.import_expenses(db, acct.id, "s.csv", CSV, apply=True, scope=test_scope)
    rows = {r.description: r for r in db.query(TransactionModel).filter_by(account_id=acct.id)}
    assert rows["Blue Bottle Coffee"].original_description == "SQ *BLUE BOTTLE COFFEE 8005551234"
    assert rows["Rent"].original_description is None


def test_importing_the_same_file_again_does_not_duplicate_after_tidying(db, test_user_id, test_scope):
    acct = _checking(db, test_user_id)
    imp.import_expenses(db, acct.id, "s.csv", CSV, apply=True, scope=test_scope)
    imp.import_expenses(db, acct.id, "s.csv", CSV, apply=True, scope=test_scope)
    assert db.query(TransactionModel).filter_by(account_id=acct.id).count() == 2


# ── tidy existing names ──────────────────────────────────────────────────────

def _stored(db, user_id, acct_id, desc, amount=-5.0, source="csv", day=date(2026, 10, 3), **extra):
    t = TransactionModel(user_id=user_id, account_id=acct_id, date=day, description=desc, amount=amount, kind="expense",
                         source=source, external_id=f"{desc}-{amount}-{source}", merchant_normalized=desc.lower(), **extra)
    db.add(t)
    db.commit()
    db.refresh(t)
    return t


def _account_via_api(client, name="Card"):
    r = client.post("/api/accounts", json={"name": name, "type": "Checking", "balance": 0})
    assert r.status_code == 201, r.text
    return r.json()["id"]


def test_preview_then_apply_renames_untouched_lines_only(client, db, test_user_id):
    acct = _account_via_api(client)
    plain = _stored(db, test_user_id, acct, "SQ *BLUE BOTTLE COFFEE 8005551234", amount=-6.5)
    again = _stored(db, test_user_id, acct, "SQ *BLUE BOTTLE COFFEE 8005551234", amount=-7.5)
    typed = _stored(db, test_user_id, acct, "MY OWN WORDS #1", amount=-8.0, source="manual")      # hand-typed: never touched
    edited = _stored(db, test_user_id, acct, "ALL CAPS EDITED", amount=-9.0, original_description="BANK TEXT")  # already renamed
    fine = _stored(db, test_user_id, acct, "Rent", amount=-1300.0)
    db.add(DescriptionRuleModel(user_id=test_user_id, ledger_id=ledger_of(test_user_id), match_text="HARDWARE", new_name="Hardware"))
    db.commit()
    ruled = _stored(db, test_user_id, acct, "CORNER HARDWARE #88", amount=-10.0)                  # a rule matches: left to the rule

    p = client.get("/api/expenses/tidy-names/preview")
    assert p.status_code == 200
    assert p.json()["count"] == 2
    assert p.json()["examples"] == [{"from": "SQ *BLUE BOTTLE COFFEE 8005551234", "to": "Blue Bottle Coffee", "count": 2}]
    db.expire_all()
    assert db.get(TransactionModel, plain.id).description == "SQ *BLUE BOTTLE COFFEE 8005551234"   # preview wrote nothing

    done = client.post("/api/expenses/tidy-names")
    assert done.status_code == 200 and done.json() == {"renamed": 2}
    db.expire_all()
    for t in (plain, again):
        row = db.get(TransactionModel, t.id)
        assert (row.description, row.original_description) == ("Blue Bottle Coffee", "SQ *BLUE BOTTLE COFFEE 8005551234")
        assert row.merchant_normalized == "sq *blue bottle coffee 8005551234"      # grouping untouched
    for t in (typed, edited, fine, ruled):
        row = db.get(TransactionModel, t.id)
        assert row.description == t.description and row.original_description == t.original_description

    assert client.post("/api/expenses/tidy-names").json() == {"renamed": 0}          # idempotent


def test_a_tidied_line_is_still_found_by_searching_the_banks_wording(client, db, test_user_id):
    acct = _account_via_api(client)
    _stored(db, test_user_id, acct, "SQ *BLUE BOTTLE COFFEE 8005551234", amount=-6.5)
    client.post("/api/expenses/tidy-names")
    for term in ("blue bottle", "8005551234", "sq *blue"):
        found = client.get("/api/expenses/transactions", params={"search": term}).json()
        assert [t["description"] for t in found] == ["Blue Bottle Coffee"], term


def test_tidy_names_never_touches_another_ledger(client, db, test_user_id):
    acct = _account_via_api(client)
    _stored(db, test_user_id, acct, "SQ *MINE 8005551234")
    other, other_uid, _ = user_in_new_ledger("tidy-other")
    other_acct = _account_via_api(other, "Theirs")
    theirs = _stored(db, other_uid, other_acct, "SQ *THEIRS 8005551234", amount=-6.0)
    assert client.get("/api/expenses/tidy-names/preview").json()["count"] == 1
    assert client.post("/api/expenses/tidy-names").json() == {"renamed": 1}
    db.expire_all()
    assert db.get(TransactionModel, theirs.id).description == "SQ *THEIRS 8005551234"
    assert other.get("/api/expenses/tidy-names/preview").json()["count"] == 1


def test_tidy_names_needs_a_login(unauthenticated_client):
    assert unauthenticated_client.get("/api/expenses/tidy-names/preview").status_code in (401, 403)
    assert unauthenticated_client.post("/api/expenses/tidy-names").status_code in (401, 403)


def test_plaid_display_handles_the_real_sdk_counterparty_objects():
    """Regression (v0.13.5): plaid-python hands `type` back as a `CounterpartyType` object, which is unhashable, so the
    `in {...}` check raised TypeError and the whole bank sync failed with "UNKNOWN: unhashable type: 'CounterpartyType'".
    Every other test passes plain dicts, which is why it was missed."""
    from plaid.model.counterparty import Counterparty
    from plaid.model.counterparty_type import CounterpartyType

    def cp(name, kind, confidence):
        return Counterparty(name=name, type=CounterpartyType(kind), confidence_level=confidence,
                            entity_id=None, website=None, logo_url=None, phone_number=None)

    t = {"merchant_name": None, "counterparties": [cp("Zelle", "payment_app", "VERY_HIGH"), cp("Employer Inc", "income_source", "HIGH")]}
    assert plaid_display(t) == "Employer Inc"
    assert plaid_display({"merchant_name": None, "counterparties": [cp("Acme", "merchant", "LOW")]}) is None
