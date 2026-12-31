"""Card payments paired across the bank and the card (#11)."""
from datetime import date

import pytest

from core import clock
from core.database import SessionLocal
from ledger_helpers import user_in_new_ledger
from models.account import AccountModel

_TODAY = date(2026, 12, 20)


@pytest.fixture(autouse=True)
def _today(monkeypatch):
    monkeypatch.setattr(clock, "today", lambda: _TODAY)


def _ledger(name, card_balance=250.0):
    client, uid, lid = user_in_new_ledger(name)
    db = SessionLocal()
    bank = AccountModel(user_id=uid, ledger_id=lid, name="Everyday", type="checking", balance=1000)
    card = AccountModel(user_id=uid, ledger_id=lid, name="Card", type="credit card", balance=card_balance, is_plaid_linked=True)
    db.add_all([bank, card])
    db.commit()
    ids = bank.id, card.id
    db.close()
    return client, *ids


def _txn(client, account, day, amount, kind):
    r = client.post("/api/expenses/transactions", json={"account_id": account, "date": day, "amount": amount, "description": "x",
                                                       "kind": "expense" if amount < 0 else "income"})
    assert r.status_code == 201, r.text
    if kind == "billpay":  # only an edit (or a bank) makes a line a hidden payment
        r2 = client.patch(f"/api/expenses/transactions/{r.json()['id']}", json={"kind": kind})
        assert r2.status_code == 200, r2.text
    return r.json()["id"]


def _get(client):
    r = client.get("/api/expenses/card-payments")
    assert r.status_code == 200, r.text
    return r.json()


def test_both_sides_of_a_payment_are_paired():
    client, bank, card = _ledger("pay-pair")
    _txn(client, bank, "2026-12-01", -100, "billpay")
    _txn(client, card, "2026-12-03", 100, "billpay")
    data = _get(client)
    [c] = data["cards"]
    assert c["owed"] == 250.0 and c["unmatched"] == [] and data["not_arrived"] == []
    assert [p["counted_as_spending"] for p in c["paired"]] == [False]


def test_a_bank_side_still_counted_as_spending_is_said_and_a_hidden_one_wins():
    client, bank, card = _ledger("pay-counted")
    counted = _txn(client, bank, "2026-12-03", -80, "expense")
    _txn(client, card, "2026-12-03", 80, "billpay")
    [p] = _get(client)["cards"][0]["paired"]
    assert p["bank"]["id"] == counted and p["counted_as_spending"]
    _txn(client, bank, "2026-12-01", -80, "billpay")
    [p] = _get(client)["cards"][0]["paired"]
    assert not p["counted_as_spending"]


def test_a_missing_side_is_reported_once_it_has_had_time_to_arrive():
    client, bank, card = _ledger("pay-missing")
    _txn(client, bank, "2026-12-01", -40, "billpay")   # never arrived
    _txn(client, card, "2026-12-02", 55, "billpay")    # nobody sent it
    _txn(client, bank, "2026-12-19", -70, "billpay")   # yesterday: may still arrive
    data = _get(client)
    assert [t["amount"] for t in data["not_arrived"]] == [40]
    assert [t["amount"] for t in data["cards"][0]["unmatched"]] == [55]


def test_no_cards_means_nothing_to_show():
    client, _, _ = user_in_new_ledger("pay-none")
    assert _get(client)["cards"] == []
