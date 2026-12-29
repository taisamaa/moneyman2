"""Room left to contribute, per IRS limit (#10): features/contribution_limits.md."""
from datetime import date

import pytest

from core import clock
from ledger_helpers import user_in_new_ledger
from test_invest import _acct, _itxn, db  # noqa: F401  (db is a fixture)


@pytest.fixture(autouse=True)
def _today(monkeypatch):
    monkeypatch.setattr(clock, "today", lambda: date(2026, 12, 29))


def _limits(client, year=None):
    r = client.get("/api/invest/limits", params={"year": year} if year else {})
    assert r.status_code == 200, r.text
    return r.json()


def _paid_in(db, client, name, type_, amount, day=date(2026, 3, 6)):
    a = _acct(db, client, name, type_, investment=True)
    _itxn(db, a, day, "cash", "contribution", -amount)
    return a


def _card(data, group):
    return next(c for c in data["cards"] if c["group"] == group)


def test_no_accounts_means_no_cards(client):
    data = _limits(client)
    assert (data["cards"], data["idle"], data["figures"]) == ([], [], [])


def test_only_limits_for_accounts_the_ledger_has(client, db):
    _paid_in(db, client, "Work plan", "401k", 9600)
    data = _limits(client)
    assert [c["group"] for c in data["cards"]] == ["workplace"]
    card = data["cards"][0]
    assert (card["limit"], card["contributed"], card["left"]) == (24500, 9600, 14900)
    assert {f["key"] for f in data["figures"]} == {"workplace", "workplace_50", "workplace_60"}


def test_accounts_that_share_a_limit_share_a_card(client, db):
    _paid_in(db, client, "Trad", "IRA", 1500)
    _paid_in(db, client, "Roth", "Roth IRA", 2500)
    _paid_in(db, client, "Plan A", "403b", 1000)
    _paid_in(db, client, "Plan B", "Roth 401k", 2000)
    _paid_in(db, client, "Deferred", "457(b)", 700)
    data = _limits(client)
    assert _card(data, "ira")["left"] == 3500
    assert _card(data, "workplace")["contributed"] == 3000
    assert _card(data, "457b")["left"] == 23800  # its own limit, not shared with the 401(k)


@pytest.mark.parametrize("type_,group,limit", [("SEP IRA", "sep", 72000), ("SIMPLE IRA", "simple", 17000), ("HSA", "hsa", 4400),
                                               ("TSP", "workplace", 24500)])
def test_each_account_type_gets_its_own_limit(client, db, type_, group, limit):
    _paid_in(db, client, "A", type_, 100)
    assert [(c["group"], c["limit"]) for c in _limits(client)["cards"]] == [(group, limit)]


@pytest.mark.parametrize("band,workplace,ira,hsa", [
    ("under50", 24500, 7500, 4400), ("50-54", 32500, 8600, 4400), ("55-59", 32500, 8600, 5400),
    ("60-63", 35750, 8600, 5400), ("64plus", 32500, 8600, 5400),
])
def test_age_band_changes_the_limits(client, db, band, workplace, ira, hsa):
    for name, type_ in (("W", "401k"), ("I", "IRA"), ("H", "HSA")):
        _paid_in(db, client, name, type_, 100)
    assert client.put("/api/invest/limits/profile", json={"age_band": band}).status_code == 200
    data = _limits(client)
    assert [_card(data, g)["limit"] for g in ("workplace", "ira", "hsa")] == [workplace, ira, hsa]


def test_family_hsa_cover(client, db):
    _paid_in(db, client, "H", "HSA", 100)
    client.put("/api/invest/limits/profile", json={"hsa_family": True})
    assert _card(_limits(client), "hsa")["limit"] == 8750


def test_an_account_with_nothing_going_in_has_no_card_until_asked(client, db):
    old = _paid_in(db, client, "Old job", "401k", 500, day=date(2024, 5, 1))
    data = _limits(client)
    assert data["cards"] == [] and [a["account_id"] for a in data["idle"]] == [old.id]
    assert client.put("/api/invest/limits/accounts", json={"account_id": old.id, "year": 2026, "show": True}).status_code == 200
    assert _card(_limits(client), "workplace")["left"] == 24500


def test_next_year_starts_empty_for_an_account_paid_into_this_year(client, db):
    _paid_in(db, client, "Work plan", "401k", 9600)
    data = _limits(client, 2027)
    assert data["years"] == [2026, 2027]
    assert (_card(data, "workplace")["contributed"], _card(data, "workplace")["left"]) == (0, 25500)


def test_a_typed_figure_replaces_the_banks_and_can_be_removed(client, db):
    a = _paid_in(db, client, "Work plan", "401k", 9600)
    body = {"account_id": a.id, "year": 2026, "contributed": 11000}
    client.put("/api/invest/limits/accounts", json=body)
    card = _card(_limits(client), "workplace")
    assert (card["left"], card["accounts"][0]["source"]) == (13500, "typed")
    client.put("/api/invest/limits/accounts", json={**body, "contributed": None})
    assert _card(_limits(client), "workplace")["left"] == 14900


def test_an_account_the_bank_says_nothing_about_is_unknown_not_zero(client, db):
    a = _acct(db, client, "Typed by hand", "Roth IRA", balance=100, investment=True, plaid=False)
    assert [x["account_id"] for x in _limits(client)["idle"]] == [a.id]
    client.put("/api/invest/limits/accounts", json={"account_id": a.id, "year": 2026, "show": True})
    card = _card(_limits(client), "ira")
    assert (card["contributed"], card["left"], card["incomplete"]) == (None, None, True)


def test_a_limit_can_be_corrected(client, db):
    _paid_in(db, client, "Work plan", "401k", 500)
    client.put("/api/invest/limits/figures", json={"year": 2026, "key": "workplace", "amount": 25000})
    data = _limits(client)
    assert _card(data, "workplace")["limit"] == 25000
    assert next(f for f in data["figures"] if f["key"] == "workplace")["edited"] is True
    client.put("/api/invest/limits/figures", json={"year": 2026, "key": "workplace", "amount": None})
    assert _card(_limits(client), "workplace")["limit"] == 24500


@pytest.mark.parametrize("path,body", [
    ("profile", {"age_band": "young"}),
    ("figures", {"year": 2026, "key": "nope", "amount": 1}),
    ("figures", {"year": 2026, "key": "ira", "amount": 0}),
])
def test_bad_input_is_refused(client, path, body):
    assert client.put(f"/api/invest/limits/{path}", json=body).status_code == 400


def test_another_ledger_cannot_type_into_this_account(client, db):
    a = _paid_in(db, client, "Work plan", "401k", 500)
    other, _, _ = user_in_new_ledger("outsider")
    r = other.put("/api/invest/limits/accounts", json={"account_id": a.id, "year": 2026, "contributed": 1})
    assert r.status_code == 404
