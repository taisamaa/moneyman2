"""Plaid-linked accounts are locked down: no manual transactions, no
statement import, no balance/name edits — but delete IS allowed (a
deliberate escape hatch, separate from disconnect which keeps history).
Individual transactions stay editable (recategorize/rename/delete) via the
existing generic endpoints, unaffected by any of this.
"""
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


def _plaid_account(client, fake_plaid_client, db, name="Chase Checking", item_id="item-1", access_token="access-1"):
    fake_plaid_client.item_public_token_exchange = (
        lambda req: {"access_token": access_token, "item_id": item_id}
    )
    item = client.post("/api/plaid/exchange_public_token", json={"public_token": "pt"}).json()["item"]
    fake_plaid_client.accounts_get = lambda req: {"accounts": [{
        "account_id": f"acc-{name}", "name": name, "mask": "1111",
        "type": "depository", "subtype": "checking", "balances": {"current": 100.0},
    }]}
    account = client.post(f"/api/plaid/items/{item['id']}/accounts",
                           json={"plaid_account_ids": [f"acc-{name}"]}).json()[0]
    return item, account


def test_manual_transaction_rejected_for_plaid_account(client, fake_plaid_client, db):
    _, account = _plaid_account(client, fake_plaid_client, db)
    resp = client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-01", "amount": 10.0,
        "description": "Coffee", "kind": "expense",
    })
    assert resp.status_code == 400
    assert "Switch it to By hand" in resp.json()["detail"]      # and says how to change that (v0.13.0)


def test_statement_import_rejected_for_plaid_account(client, fake_plaid_client, db):
    _, account = _plaid_account(client, fake_plaid_client, db)
    resp = client.post("/api/expenses/import", data={"account_id": account["id"], "apply": "false"},
                        files={"file": ("statement.csv", b"date,amount,description\n", "text/csv")})
    assert resp.status_code == 400
    assert "Switch it to By hand" in resp.json()["detail"]


def test_balance_and_name_edit_rejected_for_plaid_account(client, fake_plaid_client, db):
    _, account = _plaid_account(client, fake_plaid_client, db)
    resp = client.put(f"/api/accounts/{account['id']}", json={"balance": 500.0})
    assert resp.status_code == 400
    assert "By hand" in resp.json()["detail"]

    resp2 = client.put(f"/api/accounts/{account['id']}", json={"name": "Renamed"})
    assert resp2.status_code == 400


def test_transaction_recategorize_rename_delete_still_work_on_plaid_account(client, fake_plaid_client, db, test_user_id):
    _, account = _plaid_account(client, fake_plaid_client, db)
    db.add(TransactionModel(
        user_id=test_user_id,
        account_id=account["id"], date=date(2026, 8, 1), amount=-5.0,
        description="Strabucks Typo", kind="expense", source="plaid", external_id="t1",
    ))
    db.commit()
    txn = client.get("/api/expenses/transactions", params={"account_id": account["id"]}).json()[0]

    rename = client.patch(f"/api/expenses/transactions/{txn['id']}", json={"description": "Starbucks"})
    assert rename.status_code == 200, rename.text
    assert rename.json()["description"] == "Starbucks"

    categories = client.get("/api/expenses/categories", params={"kind": "expense"}).json()
    recat = client.patch(f"/api/expenses/transactions/{txn['id']}", json={"category_id": categories[0]["id"]})
    assert recat.status_code == 200
    assert recat.json()["category_id"] == categories[0]["id"]

    delete = client.request("DELETE", "/api/expenses/transactions", json={"ids": [txn["id"]]})
    assert delete.status_code == 200
    assert delete.json()["deleted"] == 1


def test_delete_account_allowed_and_last_account_disconnects_item(client, fake_plaid_client, db):
    item, account = _plaid_account(client, fake_plaid_client, db)

    fake_plaid_client.item_remove = lambda req: {}
    del_resp = client.delete(f"/api/accounts/{account['id']}")
    assert del_resp.status_code == 200, del_resp.text

    account_row = db.query(AccountModel).filter(AccountModel.id == account["id"]).first()
    assert account_row is None

    item_row = db.query(PlaidItemModel).filter(PlaidItemModel.id == item["id"]).first()
    assert item_row.status == "disconnected"
    assert item_row.access_token_encrypted is None


def test_delete_one_of_several_accounts_leaves_item_active(client, fake_plaid_client, db):
    fake_plaid_client.item_public_token_exchange = (
        lambda req: {"access_token": "access-multi", "item_id": "item-multi"}
    )
    item = client.post("/api/plaid/exchange_public_token", json={"public_token": "pt"}).json()["item"]
    fake_plaid_client.accounts_get = lambda req: {"accounts": [
        {"account_id": "acc-a", "name": "Checking", "mask": "1", "type": "depository",
         "subtype": "checking", "balances": {"current": 100.0}},
        {"account_id": "acc-b", "name": "Savings", "mask": "2", "type": "depository",
         "subtype": "savings", "balances": {"current": 200.0}},
    ]}
    accounts = client.post(f"/api/plaid/items/{item['id']}/accounts",
                            json={"plaid_account_ids": ["acc-a", "acc-b"]}).json()

    del_resp = client.delete(f"/api/accounts/{accounts[0]['id']}")
    assert del_resp.status_code == 200

    item_row = db.query(PlaidItemModel).filter(PlaidItemModel.id == item["id"]).first()
    assert item_row.status == "active"
    assert item_row.access_token_encrypted is not None

    remaining = db.query(AccountModel).filter(AccountModel.id == accounts[1]["id"]).first()
    assert remaining is not None
