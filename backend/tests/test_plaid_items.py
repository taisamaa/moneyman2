"""Plaid item/account management endpoints. Every Plaid SDK call is
monkeypatched — this must never hit Plaid's real API from a test."""
from datetime import date

import pytest
from cryptography.fernet import Fernet

from core import config
from models.account import AccountModel
from models.plaid_item import PlaidItemModel
from models.transaction import TransactionModel


@pytest.fixture(autouse=True)
def _encryption_key(monkeypatch):
    monkeypatch.setattr(config, "PLAID_TOKEN_ENCRYPTION_KEY", Fernet.generate_key().decode())


def _mock_exchange(fake, item_id="item-sandbox-1", access_token="access-sandbox-token-1"):
    fake.item_public_token_exchange = lambda req: {"access_token": access_token, "item_id": item_id}


def _mock_accounts_get(fake, accounts):
    fake.accounts_get = lambda req: {"accounts": accounts}


def _sandbox_account(account_id="acc-1", name="Plaid Checking", mask="1111", type_="depository", subtype="checking", current=1234.56):
    return {
        "account_id": account_id,
        "name": name,
        "mask": mask,
        "type": type_,
        "subtype": subtype,
        "balances": {"current": current},
    }


def test_create_link_token(client, fake_plaid_client):
    fake_plaid_client.link_token_create = lambda req: {"link_token": "link-sandbox-abc"}
    resp = client.post("/api/plaid/create_link_token")
    assert resp.status_code == 200, resp.text
    assert resp.json()["link_token"] == "link-sandbox-abc"


def test_exchange_public_token_persists_item_with_encrypted_access_token(client, fake_plaid_client, db):
    _mock_exchange(fake_plaid_client)
    resp = client.post("/api/plaid/exchange_public_token", json={
        "public_token": "public-sandbox-xyz",
        "institution_id": "ins_1",
        "institution_name": "Platypus Bank",
    })
    assert resp.status_code == 200, resp.text
    body = resp.json()["item"]
    assert body["institution_name"] == "Platypus Bank"
    assert body["status"] == "active"

    row = db.query(PlaidItemModel).filter(PlaidItemModel.item_id == "item-sandbox-1").first()
    assert row is not None
    assert row.access_token_encrypted != "access-sandbox-token-1"  # never stored raw
    from core import plaid_crypto
    assert plaid_crypto.decrypt_token(row.access_token_encrypted) == "access-sandbox-token-1"


def test_list_items(client, fake_plaid_client):
    _mock_exchange(fake_plaid_client)
    client.post("/api/plaid/exchange_public_token", json={"public_token": "pt", "institution_name": "Platypus Bank"})

    resp = client.get("/api/plaid/items")
    assert resp.status_code == 200
    items = resp.json()
    assert len(items) == 1
    assert items[0]["institution_name"] == "Platypus Bank"


def test_list_available_accounts_excludes_already_committed(client, fake_plaid_client):
    _mock_exchange(fake_plaid_client)
    item_id = client.post("/api/plaid/exchange_public_token", json={"public_token": "pt"}).json()["item"]["id"]

    _mock_accounts_get(fake_plaid_client, [_sandbox_account("acc-1", "Checking"), _sandbox_account("acc-2", "Savings")])
    resp = client.get(f"/api/plaid/items/{item_id}/accounts")
    assert resp.status_code == 200
    names = {a["name"] for a in resp.json()}
    assert names == {"Checking", "Savings"}

    commit = client.post(f"/api/plaid/items/{item_id}/accounts", json={"plaid_account_ids": ["acc-1"]})
    assert commit.status_code == 201, commit.text

    resp2 = client.get(f"/api/plaid/items/{item_id}/accounts")
    names2 = {a["name"] for a in resp2.json()}
    assert names2 == {"Savings"}  # acc-1 no longer offered, already linked


def test_commit_accounts_creates_local_accounts_excluded_from_ledger(client, fake_plaid_client, db):
    _mock_exchange(fake_plaid_client)
    item_id = client.post("/api/plaid/exchange_public_token", json={"public_token": "pt"}).json()["item"]["id"]

    _mock_accounts_get(fake_plaid_client, [_sandbox_account("acc-1", "Chase Sapphire", mask="4242", subtype="credit card", current=500.0)])
    resp = client.post(f"/api/plaid/items/{item_id}/accounts", json={"plaid_account_ids": ["acc-1"]})
    assert resp.status_code == 201, resp.text
    created = resp.json()[0]
    assert created["is_plaid_linked"] is True
    assert created["name"] == "Chase Sapphire ••4242"
    assert created["balance"] == 500.0

    row = db.query(AccountModel).filter(AccountModel.id == created["id"]).first()
    assert row.plaid_item_id == item_id
    assert row.plaid_account_id == "acc-1"

    # Excluded from the plain accounts list used by net worth / Ledger — the
    # account still exists (it's returned by GET /api/accounts with the flag
    # set so the frontend can filter it), this asserts the flag survives the
    # round trip end to end.
    all_accounts = client.get("/api/accounts").json()
    plaid_accounts = [a for a in all_accounts if a["id"] == created["id"]]
    assert len(plaid_accounts) == 1
    assert plaid_accounts[0]["is_plaid_linked"] is True


def test_commit_rejects_unavailable_account(client, fake_plaid_client):
    _mock_exchange(fake_plaid_client)
    item_id = client.post("/api/plaid/exchange_public_token", json={"public_token": "pt"}).json()["item"]["id"]

    _mock_accounts_get(fake_plaid_client, [_sandbox_account("acc-1")])
    resp = client.post(f"/api/plaid/items/{item_id}/accounts", json={"plaid_account_ids": ["not-a-real-account"]})
    assert resp.status_code == 400


def test_expense_mode_defaults_manual(client):
    resp = client.get("/api/plaid/expense-mode")
    assert resp.status_code == 200
    assert resp.json() == {"mode": "manual"}


def test_expense_mode_can_no_longer_be_set(client, monkeypatch):
    """Retired in v0.13.0: each linked account is Synced or By hand on its own (see test_account_sync.py)."""
    monkeypatch.setattr(config, "PLAID_CLIENT_ID", "instance-client-id")
    monkeypatch.setattr(config, "PLAID_SECRET", "instance-secret")
    resp = client.put("/api/plaid/expense-mode", json={"mode": "plaid"})
    assert resp.status_code == 400 and "Accounts & syncing" in resp.json()["detail"]
    assert client.get("/api/plaid/expense-mode").json() == {"mode": "manual"}


def test_expense_mode_rejects_invalid_value(client):
    resp = client.put("/api/plaid/expense-mode", json={"mode": "automated"})
    assert resp.status_code == 400


def test_expense_mode_rejects_plaid_when_not_configured(client, monkeypatch):
    monkeypatch.setattr(config, "PLAID_CLIENT_ID", "")
    monkeypatch.setattr(config, "PLAID_SECRET", "")
    resp = client.put("/api/plaid/expense-mode", json={"mode": "plaid"})
    assert resp.status_code == 400
    assert client.get("/api/plaid/expense-mode").json() == {"mode": "manual"}


def test_expense_mode_stays_retired_even_with_a_ledger_credential_set(client, monkeypatch):
    """No env keys: the admin gives the ledger its own credential set. That never brings the global mode back."""
    monkeypatch.setattr(config, "PLAID_CLIENT_ID", "")
    monkeypatch.setattr(config, "PLAID_SECRET", "")
    cred = client.post("/api/admin/plaid-credentials", json={
        "name": "Household keys", "client_id": "ledger-client-id", "secret": "ledger-secret", "env": "sandbox"})
    assert cred.status_code == 201, cred.text
    ledger_id = client.get("/api/ledgers").json()["active_ledger_id"]
    assert client.put(f"/api/admin/ledgers/{ledger_id}/plaid-credential", json={"credential_id": cred.json()["id"]}).status_code == 200
    assert client.put("/api/plaid/expense-mode", json={"mode": "plaid"}).status_code == 400


def test_connection_status_not_configured(client, monkeypatch):
    monkeypatch.setattr(config, "PLAID_CLIENT_ID", "")
    monkeypatch.setattr(config, "PLAID_SECRET", "")
    resp = client.get("/api/plaid/connection-status")
    assert resp.status_code == 200
    body = resp.json()
    assert body["connected"] is False
    assert "isn't set up for this ledger" in body["error"].lower()


def test_connection_status_connected(client, fake_plaid_client):
    fake_plaid_client.link_token_create = lambda req: {"link_token": "link-sandbox-abc"}
    resp = client.get("/api/plaid/connection-status")
    assert resp.status_code == 200
    assert resp.json() == {"connected": True, "error": None}


def test_connection_status_configured_but_plaid_rejects(client, fake_plaid_client):
    import plaid

    def _raise(req):
        raise plaid.ApiException(status=401, reason="invalid client_id or secret")

    fake_plaid_client.link_token_create = _raise
    resp = client.get("/api/plaid/connection-status")
    assert resp.status_code == 200
    body = resp.json()
    assert body["connected"] is False
    assert body["error"]


def test_disconnect_keeps_account_and_transactions_read_only(client, fake_plaid_client, db, test_user_id):
    _mock_exchange(fake_plaid_client)
    item_id = client.post("/api/plaid/exchange_public_token", json={"public_token": "pt"}).json()["item"]["id"]

    _mock_accounts_get(fake_plaid_client, [_sandbox_account("acc-1", "Checking")])
    account = client.post(f"/api/plaid/items/{item_id}/accounts", json={"plaid_account_ids": ["acc-1"]}).json()[0]

    # A manual entry against a Plaid-linked account is rejected (see
    # test_plaid_lockdown.py) — simulate a synced transaction directly,
    # the way sync_item() would actually create one.
    db.add(TransactionModel(
        user_id=test_user_id,
        account_id=account["id"], date=date(2026, 8, 1), amount=-12.5,
        description="Coffee", kind="expense", source="plaid", external_id="synced-1",
    ))
    db.commit()

    fake_plaid_client.item_remove = lambda req: {}
    resp = client.delete(f"/api/plaid/items/{item_id}")
    assert resp.status_code == 200, resp.text
    assert resp.json()["status"] == "disconnected"

    item_row = db.query(PlaidItemModel).filter(PlaidItemModel.id == item_id).first()
    assert item_row.access_token_encrypted is None
    assert item_row.status == "disconnected"

    # account + its transaction are still there, untouched
    account_row = db.query(AccountModel).filter(AccountModel.id == account["id"]).first()
    assert account_row is not None
    txns = client.get("/api/expenses/transactions", params={"account_id": account["id"]}).json()
    assert len(txns) == 1
