"""The ledger boundary, probed exhaustively: build one of every kind of resource in ledger A, then call
EVERY id-addressed route (all 45 of them, plus the routes that take ids in a body or query) as a user
who belongs only to ledger B, with a valid request body, and require each to be refused with a 404/403 —
never a 2xx (a leak or a write), never a 500, and never a 422 that merely hides the check.

This is the safety net for the v0.10.2 refactor that moved ownership from users to ledgers: a route that
forgot to scope itself would show up here as a success.
"""
import pytest

from core import plaid_crypto
from core.database import SessionLocal
from ledger_helpers import user_in_new_ledger
from models.plaid_item import PlaidItemModel


def _cat(client, name):
    return next(c["id"] for c in client.get("/api/expenses/categories", params={"kind": "expense"}).json() if c["name"] == name)


@pytest.fixture
def world(client):
    """Ledger A (the default, owned by the test client) with one of everything; plus the outsider in B."""
    ids = {}
    acct = client.post("/api/accounts", json={"name": "A Checking", "type": "Checking", "balance": 1000}).json()
    ids["account_id"] = acct["id"]
    entry = client.post(f"/api/accounts/{acct['id']}/history", json={"balance": 900, "recorded_at": "2026-08-01T00:00:00"})
    ids["entry_id"] = entry.json()["id"]
    inv = client.post("/api/accounts", json={"name": "A Brokerage", "type": "Stocks", "balance": 0, "is_investment": True}).json()
    ids["inv_id"] = inv["id"]
    lot = client.post(f"/api/investments/{inv['id']}/lots", json={"ticker": "VTI", "shares": 1, "price_per_share": 10, "acquired_on": "2026-01-01"})
    ids["lot_id"] = lot.json()["lots"][0]["id"] if isinstance(lot.json().get("lots"), list) else lot.json()["id"]
    detail = client.get(f"/api/investments/{inv['id']}").json()
    ids["holding_id"] = detail["holdings"][0]["id"]
    ids["bucket_id"] = client.post("/api/buckets", json={
        "name": "A Bucket", "is_split_routing": False, "global_weight": 0,
        "allocations": [{"account_name": "A Checking", "percentage": 10}]}).json()["id"]
    ids["source_id"] = client.post("/api/income-sources", json={"name": "A Paycheck", "account_id": acct["id"]}).json()["id"]
    ids["scenario_id"] = client.post("/api/home/scenarios", json={"name": "A Home", "data": {"price": 300000}}).json()["id"]
    ids["trip_id"] = client.post("/api/trips", json={"name": "A Trip", "start_date": "2026-08-01", "end_date": "2026-08-09",
                                                     "account_ids": [acct["id"]]}).json()["id"]
    ids["carefree_id"] = client.post("/api/carefree/funds", json={"name": "A Fund", "monthly_amount": 50}).json()["id"]
    from core import clock
    client.post("/api/expenses/transactions", json={"account_id": acct["id"], "date": clock.today().isoformat(), "description": "A pay", "amount": 1000, "kind": "income"})
    ids["carefree_addition_id"] = client.post(f"/api/carefree/funds/{ids['carefree_id']}/additions", json={"income_source_id": ids["source_id"], "amount": 10}).json()["id"]
    ids["transaction_id"] = client.post("/api/expenses/transactions", json={
        "account_id": acct["id"], "date": "2026-08-02", "description": "A secret", "amount": 5, "kind": "expense"}).json()["id"]
    ids["expense_id"] = ids["transaction_id"]
    credit = client.post("/api/expenses/transactions", json={
        "account_id": acct["id"], "date": "2026-08-03", "description": "A zelle", "amount": 4, "kind": "income"}).json()["id"]
    client.patch(f"/api/expenses/transactions/{credit}", json={"kind": "credit"})
    ids["credit_id"] = credit
    ids["repayment_id"] = client.post("/api/repayments", json={"expense_id": ids["expense_id"], "credit_id": credit, "amount": 2}).json()["repayments"][0]["id"]
    hysa = client.post("/api/accounts", json={"name": "A HYSA", "type": "HYSA", "balance": 0}).json()["id"]
    t_out = client.post("/api/expenses/transactions", json={"account_id": acct["id"], "date": "2026-08-04", "description": "A move", "amount": -300, "kind": "expense"}).json()["id"]
    t_in = client.post("/api/expenses/transactions", json={"account_id": hysa, "date": "2026-08-04", "description": "A move in", "amount": 300, "kind": "income"}).json()["id"]
    ids["link_id"] = client.post("/api/invest/transfers/links", json={"out_txn_id": t_out, "in_txn_id": t_in}).json()["id"]
    ids["rule_id"] = client.post("/api/expenses/category-rules", json={"pattern": "secret", "category_id": _cat(client, "Gas")}).json()["id"]
    ids["desc_rule_id"] = client.post("/api/expenses/description-rules", json={"match_text": "secret", "new_name": "A rename"}).json()["id"]
    ids["budget_category_id"] = client.post("/api/expenses/budgets", json={"name": "A Budget", "category_ids": [_cat(client, "Groceries")]}).json()["id"]
    db = SessionLocal()
    try:
        lid = client.get("/api/ledgers").json()["active_ledger_id"]
        item = PlaidItemModel(user_id=1, ledger_id=lid, item_id="a-item", status="active",
                              access_token_encrypted=plaid_crypto.encrypt_token("a-token"))
        db.add(item)
        db.commit()
        ids["item_id"] = item.id
    finally:
        db.close()
    ids["category_id"] = _cat(client, "Gas")
    ids["a_ledger_id"] = lid
    outsider, _uid, b_lid = user_in_new_ledger("matrix_outsider")
    ids["b_ledger_id"] = b_lid
    return ids, outsider


# (method, path template, json body or None). {x} is filled from the resources above.
ROUTES = [
    ("DELETE", "/api/accounts/{account_id}", None),
    ("DELETE", "/api/accounts/{account_id}/history/{entry_id}", None),
    ("GET", "/api/accounts/{account_id}/activity", None),
    ("GET", "/api/accounts/{account_id}/analysis", None),
    ("GET", "/api/accounts/{account_id}/history", None),
    ("PUT", "/api/accounts/{account_id}", {"name": "hijacked"}),
    ("PUT", "/api/accounts/{account_id}/history/{entry_id}", {"balance": 1}),
    ("POST", "/api/accounts/{account_id}/deposit", {"amount": 10}),
    ("POST", "/api/accounts/{account_id}/history", {"balance": 1, "recorded_at": "2026-08-01T00:00:00"}),
    ("POST", "/api/accounts/{account_id}/sync/pause", None),
    ("GET", "/api/accounts/{account_id}/sync/resume-preview", None),
    ("POST", "/api/accounts/{account_id}/sync/resume", {"decisions": {}}),
    ("DELETE", "/api/buckets/{bucket_id}", None),
    ("PUT", "/api/buckets/{bucket_id}", {"allocations": [{"account_name": "A Checking", "percentage": 5}]}),
    ("POST", "/api/buckets/{bucket_id}/payments", {"amount": 5}),
    ("GET", "/api/buckets/{bucket_id}/history", None),
    ("PUT", "/api/income-sources/{source_id}", {"name": "hijacked"}),
    ("DELETE", "/api/income-sources/{source_id}", None),
    ("DELETE", "/api/home/scenarios/{scenario_id}", None),
    ("DELETE", "/api/expenses/budgets/{budget_category_id}", None),
    ("PUT", "/api/expenses/budgets/{budget_category_id}", {"name": "hijacked"}),
    ("PUT", "/api/expenses/budgets/{budget_category_id}/amounts", {"entries": [{"month": "2026-09", "amount": 1}]}),
    ("DELETE", "/api/expenses/description-rules/{desc_rule_id}", None),
    ("PUT", "/api/expenses/description-rules/{desc_rule_id}", {"new_name": "hijacked"}),
    ("GET", "/api/expenses/transactions/{transaction_id}/rules", None),
    ("DELETE", "/api/expenses/category-rules/{rule_id}", None),
    ("PUT", "/api/expenses/category-rules/{rule_id}", {"pattern": "hijacked"}),
    ("PATCH", "/api/expenses/transactions/{transaction_id}", {"description": "hijacked"}),
    ("DELETE", "/api/investments/lots/{lot_id}", None),
    ("PUT", "/api/investments/lots/{lot_id}", {"shares": 5}),
    ("GET", "/api/investments/{inv_id}", None),
    ("GET", "/api/investments/{inv_id}/by-year", None),
    ("GET", "/api/investments/{inv_id}/history", None),
    ("POST", "/api/investments/holdings/{holding_id}/manual-price", {"price": 1}),
    ("POST", "/api/investments/holdings/{holding_id}/ticker", {"ticker": "HIJ"}),
    ("POST", "/api/investments/{inv_id}/contributions", {"amount": 10, "on": "2026-08-01", "splits": [{"ticker": "VTI", "pct": 100}]}),
    ("POST", "/api/investments/{inv_id}/lot-driven", {"lot_driven": True}),
    ("POST", "/api/investments/{inv_id}/lots", {"ticker": "VTI", "shares": 1, "price_per_share": 1, "acquired_on": "2026-01-01"}),
    ("POST", "/api/investments/{inv_id}/tracking", {"is_investment": True}),
    ("GET", "/api/carefree/funds/{carefree_id}", None),
    ("PUT", "/api/carefree/funds/{carefree_id}", {"name": "hijacked"}),
    ("DELETE", "/api/carefree/funds/{carefree_id}", None),
    ("GET", "/api/carefree/funds/{carefree_id}/transactions", None),
    ("GET", "/api/carefree/funds/{carefree_id}/additions", None),
    ("POST", "/api/carefree/funds/{carefree_id}/additions", {"income_source_id": "{source_id}", "amount": 1}),
    ("PUT", "/api/carefree/funds/{carefree_id}/additions/{carefree_addition_id}", {"amount": 1}),
    ("DELETE", "/api/carefree/funds/{carefree_id}/additions/{carefree_addition_id}", None),
    ("PATCH", "/api/expenses/transactions/{transaction_id}", {"carefree_fund_id": "{carefree_id}"}),
    ("DELETE", "/api/trips/{trip_id}", None),
    ("GET", "/api/trips/{trip_id}", None),
    ("GET", "/api/trips/{trip_id}/candidate-transactions", None),
    ("PUT", "/api/trips/{trip_id}", {"name": "hijacked"}),
    ("DELETE", "/api/plaid/items/{item_id}", None),
    ("GET", "/api/plaid/items/{item_id}/accounts", None),
    ("POST", "/api/plaid/items/{item_id}/accounts", {"plaid_account_ids": ["x"]}),
    ("POST", "/api/plaid/items/{item_id}/rescan-categories", None),
    ("POST", "/api/plaid/items/{item_id}/recheck", None),
    ("POST", "/api/plaid/items/{item_id}/sync", None),
    ("POST", "/api/plaid/items/{item_id}/check", None),
    ("POST", "/api/plaid/items/{item_id}/repair-link-token", None),
    ("POST", "/api/plaid/items/{item_id}/repaired", None),
    ("GET", "/api/plaid/items/{item_id}/events", None),
    # ids carried in a body or query instead of the path
    ("POST", "/api/expenses/transactions", {"account_id": "{account_id}", "date": "2026-08-02", "description": "x", "amount": 1, "kind": "expense"}),
    ("POST", "/api/trips", {"name": "x", "start_date": "2026-08-01", "end_date": "2026-08-09", "account_ids": ["{account_id}"]}),
    ("POST", "/api/expenses/budgets", {"name": "Steal", "category_ids": ["{category_id}"]}),
    ("POST", "/api/expenses/category-rules", {"pattern": "x", "category_id": "{category_id}"}),
    ("PUT", "/api/expenses/ledger/trip-bucket", {"bucket_id": "{bucket_id}"}),
    ("GET", "/api/expenses/ledger/trip-bucket/preview?bucket_id={bucket_id}", None),
    ("POST", "/api/ledgers/{a_ledger_id}/activate", None),
    ("POST", "/api/routing/fix", {"bucket_id": "{bucket_id}"}),
    ("POST", "/api/income-sources", {"name": "x", "account_id": "{account_id}"}),
    ("POST", "/api/accounts/{account_id}/deposit", {"amount": 10, "income_source_id": "{source_id}"}),
    # shared expenses (v0.12.0)
    ("GET", "/api/repayments/expense/{expense_id}", None),
    ("GET", "/api/repayments/credit/{credit_id}", None),
    ("GET", "/api/repayments/credit/{credit_id}/suggestions", None),
    ("DELETE", "/api/repayments/{repayment_id}", None),
    ("POST", "/api/repayments", {"expense_id": "{expense_id}", "credit_id": "{credit_id}", "amount": 1}),
    # v0.14.0: spread
    ("GET", "/api/spreads/{transaction_id}", None),
    ("PUT", "/api/spreads/{transaction_id}", {"start_month": "2026-08", "months": 12}),
    ("DELETE", "/api/spreads/{transaction_id}", None),
    ("POST", "/api/spreads/{transaction_id}/refund", {"credit_id": "{credit_id}"}),
    ("GET", "/api/spreads/refund-suggestions/{credit_id}", None),
    # v0.14.0: Invest (transfers)
    ("DELETE", "/api/invest/transfers/links/{link_id}", None),
    # contribution limits (#10): the account id is in the body
    ("PUT", "/api/invest/limits/accounts", {"account_id": "{inv_id}", "year": 2026, "show": True}),
]


def _fill(value, ids):
    if isinstance(value, str):
        out = value
        for k, v in ids.items():
            out = out.replace("{" + k + "}", str(v))
        return int(out) if out.isdigit() else out
    if isinstance(value, list):
        return [_fill(v, ids) for v in value]
    if isinstance(value, dict):
        return {k: _fill(v, ids) for k, v in value.items()}
    return value


@pytest.mark.parametrize("method,template,body", ROUTES, ids=[f"{m} {t}" for m, t, _ in ROUTES])
def test_every_id_route_refuses_a_user_from_another_ledger(world, method, template, body):
    ids, outsider = world
    url = _fill(template, ids)
    kwargs = {} if body is None else {"json": _fill(body, ids)}
    resp = outsider.request(method, url, **kwargs)
    assert resp.status_code in (403, 404), f"{method} {url} -> {resp.status_code}: {resp.text[:200]}"


def test_the_matrix_covers_every_id_route_the_app_exposes(world):
    """If someone adds an id-addressed route, they must add it above — otherwise it ships unprobed."""
    import main
    paths = main.app.openapi()["paths"]
    exposed = {
        (m.upper(), p) for p, ops in paths.items() for m in ops
        if "{" in p and p.startswith("/api") and not p.startswith(("/api/admin", "/api/auth"))
    }
    probed = {(m, t.split("?")[0]) for m, t, _ in ROUTES}
    # routes that take an upload (can't be probed with JSON) or are about the caller's own ledgers
    exempt = {("POST", "/api/investments/{account_id}/import"), ("POST", "/api/ledgers/{ledger_id}/join-requests")}
    normalized = set(exposed)
    # the matrix names some placeholders differently from the route (investment accounts, the ledger id)
    probed_norm = {(m, t.replace("{inv_id}", "{account_id}").replace("{a_ledger_id}", "{ledger_id}").replace("{desc_rule_id}", "{rule_id}").replace("{carefree_id}", "{fund_id}").replace("{carefree_addition_id}", "{addition_id}")) for m, t in probed}
    missing = {(m, p) for m, p in normalized if (m, p) not in probed_norm and (m, p) not in exempt}
    assert not missing, f"id routes not probed by the isolation matrix: {sorted(missing)}"


def test_bulk_delete_by_id_ignores_another_ledgers_transactions(world, client):
    """The one id route that answers 200 for a stranger — but it must delete NOTHING of another ledger's."""
    ids, outsider = world
    resp = outsider.request("DELETE", "/api/expenses/transactions", json={"ids": [ids["transaction_id"]]})
    assert resp.status_code == 200 and resp.json() == {"deleted": 0}
    assert ids["transaction_id"] in [t["id"] for t in client.get("/api/expenses/transactions", params={"account_id": [ids["account_id"]]}).json()]


def test_the_owner_can_still_use_every_resource_the_outsider_was_refused(world, client):
    """Control: the refusals above are about the LEDGER, not broken fixtures."""
    ids, _outsider = world
    assert client.get(f"/api/accounts/{ids['account_id']}/history").status_code == 200
    assert client.get(f"/api/trips/{ids['trip_id']}").status_code == 200
    assert client.get(f"/api/investments/{ids['inv_id']}").status_code == 200
    assert client.patch(f"/api/expenses/transactions/{ids['transaction_id']}", json={"description": "mine"}).status_code == 200
    assert client.get(f"/api/plaid/items/{ids['item_id']}/accounts").status_code != 404
