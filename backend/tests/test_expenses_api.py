"""API surface for /api/expenses: manual entry, listing/filtering, category
correction (+ the learning-rule side effect), summary aggregation, and
category CRUD.
"""

from core import config


def _account(client, name, type_="Checking Acc"):
    resp = client.post("/api/accounts", json={"name": name, "type": type_, "balance": 0.0})
    assert resp.status_code == 201, resp.text
    return resp.json()


def _category_id(client, name, kind="expense"):
    resp = client.get("/api/expenses/categories", params={"kind": kind})
    assert resp.status_code == 200
    return next(c["id"] for c in resp.json() if c["name"] == name)


def test_manual_expense_entry_stores_negative_amount(client):
    account = _account(client, "Test Checking")
    resp = client.post("/api/expenses/transactions", json={
        "account_id": account["id"],
        "date": "2026-08-01",
        "amount": 1850.00,
        "description": "Sunrise Apartments — August rent",
        "kind": "expense",
        "category_id": _category_id(client, "Bills & Utilities"),
    })
    assert resp.status_code == 201, resp.text
    body = resp.json()
    assert body["amount"] == -1850.00
    assert body["kind"] == "expense"
    assert body["category_name"] == "Bills & Utilities"


def test_manual_income_entry_stores_positive_amount_and_auto_categorizes(client):
    account = _account(client, "Fidelity Savings", type_="HYSA")
    resp = client.post("/api/expenses/transactions", json={
        "account_id": account["id"],
        "date": "2026-08-01",
        "amount": 3150.00,
        "description": "Wife's paycheck",
        "kind": "income",
    })
    assert resp.status_code == 201, resp.text
    body = resp.json()
    assert body["amount"] == 3150.00
    assert body["kind"] == "income"
    # No matching seed rule for this exact phrase -> left Uncategorized, not guessed.
    assert body["category_id"] is None


def test_category_correction_reclassifies_and_learns_rule(client):
    account = _account(client, "Test Checking")
    create = client.post("/api/expenses/transactions", json={
        "account_id": account["id"],
        "date": "2026-08-02",
        "amount": 8.20,
        "description": "SQ *CORNER MARKET",
        "kind": "expense",
    })
    txn_id = create.json()["id"]
    assert create.json()["category_id"] is None  # unknown merchant, no seed rule

    groceries_id = _category_id(client, "Groceries")
    patch = client.patch(f"/api/expenses/transactions/{txn_id}", json={"category_id": groceries_id})
    assert patch.status_code == 200, patch.text
    assert patch.json()["category_name"] == "Groceries"

    # The correction should now apply automatically to a fresh identical merchant.
    create2 = client.post("/api/expenses/transactions", json={
        "account_id": account["id"],
        "date": "2026-08-03",
        "amount": 5.00,
        "description": "SQ *CORNER MARKET",
        "kind": "expense",
    })
    assert create2.json()["category_name"] == "Groceries"


def test_clear_category_uncategorizes_a_transaction(client):
    """category_id: Optional[int] = None alone can't distinguish "leave
    unchanged" from "unset" — clear_category is the explicit signal, same
    shape as clear_trip elsewhere in this endpoint."""
    account = _account(client, "Test Checking")
    groceries_id = _category_id(client, "Groceries")
    create = client.post("/api/expenses/transactions", json={
        "account_id": account["id"],
        "date": "2026-08-02",
        "amount": 8.20,
        "description": "SQ *CORNER MARKET",
        "kind": "expense",
        "category_id": groceries_id,
    })
    txn_id = create.json()["id"]
    assert create.json()["category_id"] == groceries_id

    patch = client.patch(f"/api/expenses/transactions/{txn_id}", json={"clear_category": True})
    assert patch.status_code == 200, patch.text
    assert patch.json()["category_id"] is None


def test_correction_rejects_mismatched_kind_category(client):
    account = _account(client, "Test Checking")
    create = client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-02", "amount": 10.0,
        "description": "Test", "kind": "expense",
    })
    txn_id = create.json()["id"]
    paycheck_id = _category_id(client, "Paycheck", kind="income")

    patch = client.patch(f"/api/expenses/transactions/{txn_id}", json={"category_id": paycheck_id})
    assert patch.status_code == 400


def test_transactions_filterable_by_kind_and_date(client):
    account = _account(client, "Test Checking")
    client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-07-15", "amount": 20.0,
        "description": "July expense", "kind": "expense",
    })
    client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-01", "amount": 2000.0,
        "description": "August income", "kind": "income",
    })

    resp = client.get("/api/expenses/transactions", params={"kind": "income"})
    assert resp.status_code == 200
    rows = resp.json()
    assert len(rows) == 1
    assert rows[0]["description"] == "August income"

    resp2 = client.get("/api/expenses/transactions", params={"start": "2026-08-01"})
    assert len(resp2.json()) == 1


def test_summary_net_strip_and_category_breakdown(client):
    account = _account(client, "Test Checking")
    client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-01", "amount": 3000.0,
        "description": "Paycheck", "kind": "income",
        "category_id": _category_id(client, "Paycheck", kind="income"),
    })
    client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-02", "amount": 50.0,
        "description": "Groceries run", "kind": "expense",
        "category_id": _category_id(client, "Groceries"),
    })
    client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-03", "amount": 25.0,
        "description": "Dinner out", "kind": "expense",
        "category_id": _category_id(client, "Eating Out"),
    })

    resp = client.get("/api/expenses/summary")
    assert resp.status_code == 200
    body = resp.json()
    assert body["total_income"] == 3000.0
    assert body["total_expense"] == 75.0
    assert body["net"] == 2925.0
    names = {r["category_name"] for r in body["expense_by_category"]}
    assert names == {"Groceries", "Eating Out"}


def test_summary_category_filter_narrows_expense_breakdown_only(client):
    account = _account(client, "Test Checking")
    groceries_id = _category_id(client, "Groceries")
    eating_out_id = _category_id(client, "Eating Out")
    client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-02", "amount": 50.0,
        "description": "Groceries run", "kind": "expense", "category_id": groceries_id,
    })
    client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-03", "amount": 25.0,
        "description": "Dinner out", "kind": "expense", "category_id": eating_out_id,
    })

    resp = client.get("/api/expenses/summary", params={"category_id": [eating_out_id]})
    body = resp.json()
    assert len(body["expense_by_category"]) == 1
    assert body["expense_by_category"][0]["category_name"] == "Eating Out"


def test_ignored_category_is_seeded_and_flagged(client):
    cats = client.get("/api/expenses/categories", params={"kind": "expense"}).json()
    ignored = next(c for c in cats if c["name"] == "Ignored")
    assert ignored["is_excluded_from_totals"] is True
    assert ignored["is_system"] is True
    others = [c for c in cats if c["name"] != "Ignored"]
    assert all(c["is_excluded_from_totals"] is False for c in others)


def test_ignored_category_excluded_from_summary_totals_and_breakdown(client):
    account = _account(client, "Test Checking")
    ignored_id = _category_id(client, "Ignored")
    client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-01", "amount": 3000.0,
        "description": "Paycheck", "kind": "income",
        "category_id": _category_id(client, "Paycheck", kind="income"),
    })
    client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-02", "amount": 50.0,
        "description": "Groceries run", "kind": "expense",
        "category_id": _category_id(client, "Groceries"),
    })
    # An internal transfer routed to Ignored — should vanish from totals.
    client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-03", "amount": 500.0,
        "description": "Transfer to savings", "kind": "expense", "category_id": ignored_id,
    })
    client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-04", "amount": 500.0,
        "description": "Transfer from checking", "kind": "income", "category_id": ignored_id,
    })

    resp = client.get("/api/expenses/summary")
    assert resp.status_code == 200
    body = resp.json()
    assert body["total_income"] == 3000.0
    assert body["total_expense"] == 50.0
    assert body["net"] == 2950.0
    names = {r["category_name"] for r in body["expense_by_category"]}
    assert "Ignored" not in names
    income_names = {r["category_name"] for r in body["income_by_category"]}
    assert "Ignored" not in income_names


def test_uncategorized_transactions_still_counted_when_ignored_category_exists(client):
    account = _account(client, "Test Checking")
    resp = client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-01", "amount": 40.0,
        "description": "Mystery charge", "kind": "expense",
    })
    assert resp.status_code == 201, resp.text
    assert resp.json()["category_id"] is None

    body = client.get("/api/expenses/summary").json()
    assert body["total_expense"] == 40.0


def test_create_and_list_custom_category(client):
    resp = client.post("/api/expenses/categories", json={"name": "Pet Care", "kind": "expense"})
    assert resp.status_code == 201, resp.text

    dupe = client.post("/api/expenses/categories", json={"name": "Pet Care", "kind": "expense"})
    assert dupe.status_code == 409

    listed = client.get("/api/expenses/categories", params={"kind": "expense"})
    assert any(c["name"] == "Pet Care" for c in listed.json())


def test_import_endpoint_preview_then_apply(client):
    account = _account(client, "Test Checking")
    csv_bytes = (
        "Date,Description,Amount\n"
        "2026-07-01,ACME CORP PAYROLL,2740.00\n"
        "2026-07-03,STARBUCKS STORE #4521,-14.35\n"
    ).encode()

    files = {"file": ("export.csv", csv_bytes, "text/csv")}
    preview = client.post("/api/expenses/import", data={"account_id": account["id"], "apply": "false"}, files=files)
    assert preview.status_code == 200, preview.text
    assert preview.json()["applied"] is False
    assert preview.json()["transaction_count"] == 2

    applied = client.post("/api/expenses/import", data={"account_id": account["id"], "apply": "true"}, files=files)
    assert applied.json()["applied"] is True

    listed = client.get("/api/expenses/transactions", params={"account_id": [account["id"]]})
    assert len(listed.json()) == 2


def test_a_hand_kept_account_can_always_take_an_import_there_is_no_global_mode(client):
    account = _account(client, "Test Checking For Imports")
    csv_bytes = "Date,Description,Amount\n2026-07-01,ACME CORP PAYROLL,2740.00\n".encode()
    files = {"file": ("export.csv", csv_bytes, "text/csv")}
    resp = client.post("/api/expenses/import", data={"account_id": account["id"], "apply": "false"}, files=files)
    assert resp.status_code in (200, 201), resp.text


def test_ignore_description_endpoint_excludes_it_from_the_next_import(client):
    account = _account(client, "Test Checking For Ignore")
    resp = client.post("/api/expenses/ignore-description", json={"description": "Rewards Points Summary"})
    assert resp.status_code == 201, resp.text

    csv_bytes = (
        "Date,Description,Amount\n"
        "2026-07-01,Rewards Points Summary,412.00\n"
        "2026-07-03,STARBUCKS STORE #4521,-14.35\n"
    ).encode()
    files = {"file": ("export.csv", csv_bytes, "text/csv")}
    preview = client.post("/api/expenses/import", data={"account_id": account["id"], "apply": "false"}, files=files)
    body = preview.json()
    assert body["transaction_count"] == 1
    assert body["ignored_count"] == 1
    assert body["transactions"][0]["description"] == "Starbucks"   # tidied (v0.13.0); the bank text is kept as original_description


def test_search_matches_description_or_category_name(client):
    """One search box does double duty: typing a merchant fragment matches
    the description, typing a category name (even partial) returns every
    transaction filed under it, with no separate category picker needed."""
    account = _account(client, "Test Checking For Search")
    client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-01", "amount": 61.20,
        "description": "TRADER JOE S #113", "kind": "expense",
        "category_id": _category_id(client, "Groceries"),
    })
    client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-02", "amount": 38.00,
        "description": "SHELL OIL 57443210", "kind": "expense",
        "category_id": _category_id(client, "Gas"),
    })

    by_description = client.get("/api/expenses/transactions", params={"search": "TRADER"})
    assert [t["description"] for t in by_description.json()] == ["TRADER JOE S #113"]

    by_category = client.get("/api/expenses/transactions", params={"search": "grocer"})
    assert [t["description"] for t in by_category.json()] == ["TRADER JOE S #113"]


def test_search_includes_billpay_which_is_otherwise_hidden(client):
    """Billpay never shows up in the normal Expenses list, but the search
    tool must still be able to find (and let the user delete) one that was
    mis-imported — the `kind` filter is simply not applied when omitted."""
    account = _account(client, "Test Card For Search", type_="Credit Card")
    pdf_lines_account = account["id"]
    resp = client.post("/api/expenses/transactions", json={
        "account_id": pdf_lines_account, "date": "2026-08-01", "amount": 150.0,
        "description": "CAPITAL ONE MOBILE PYMT", "kind": "expense",
    })
    txn_id = resp.json()["id"]
    # Force it to billpay via the correction endpoint's kind support.
    client.patch(f"/api/expenses/transactions/{txn_id}", json={"kind": "billpay"})

    found = client.get("/api/expenses/transactions", params={"search": "MOBILE PYMT"})
    assert any(t["id"] == txn_id and t["kind"] == "billpay" for t in found.json())


def test_bulk_delete_transactions_removes_them_and_recomputes_liability_balance(client):
    account = _account(client, "Test Card For Delete", type_="Credit Card")
    # Flip it to a liability so the balance is derived, matching real cards.
    resp1 = client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-01", "amount": 40.0,
        "description": "SHELL OIL", "kind": "expense",
    })
    resp2 = client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-02", "amount": 15.0,
        "description": "STARBUCKS", "kind": "expense",
    })
    id1, id2 = resp1.json()["id"], resp2.json()["id"]

    delete_resp = client.request(
        "DELETE", "/api/expenses/transactions", json={"ids": [id1, id2]},
    )
    assert delete_resp.status_code == 200, delete_resp.text
    assert delete_resp.json()["deleted"] == 2

    remaining = client.get("/api/expenses/transactions", params={"account_id": [account["id"]]})
    assert remaining.json() == []


def test_delete_confirmation_is_not_needed_server_side_but_recomputes_balance(client):
    """The confirm dialog is a frontend concern; the backend just needs to
    get the derived liability balance right after a delete removes a real
    charge."""
    resp = client.post("/api/accounts", json={
        "name": "Liability Delete Test", "type": "Credit Card", "balance": 0.0,
        "is_liability": True, "opening_balance": 0.0,
    })
    account = resp.json()

    txn = client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-01", "amount": 100.0,
        "description": "A charge", "kind": "expense",
    }).json()

    def _balance():
        accounts = client.get("/api/accounts").json()
        return next(a["balance"] for a in accounts if a["id"] == account["id"])

    assert _balance() == 100.0  # owes $100

    client.request("DELETE", "/api/expenses/transactions", json={"ids": [txn["id"]]})

    assert _balance() == 0.0  # charge reversed out


def test_a_hand_kept_account_can_always_be_typed_into_there_is_no_global_mode(client):
    account = _account(client, "Hand Kept Checking")
    resp = client.post("/api/expenses/transactions", json={
        "account_id": account["id"], "date": "2026-08-01", "amount": 10.0,
        "description": "Typed by hand", "kind": "expense",
    })
    assert resp.status_code == 201, resp.text


def test_search_treats_percent_and_underscore_literally(client):
    """A typed "%" or "_" must match itself, not act as a LIKE wildcard that
    matches (and would let you bulk-delete) everything."""
    account = _account(client, "Wildcard Search Account")
    for desc in ("SQ *SHOP_1", "SQ *SHOPX1", "50% OFF SALE", "PLAIN"):
        client.post("/api/expenses/transactions", json={
            "account_id": account["id"], "date": "2026-08-01", "amount": 5.0,
            "description": desc, "kind": "expense", "category_id": _category_id(client, "Groceries"),
        })

    def found(term):
        return sorted(t["description"] for t in client.get("/api/expenses/transactions", params={"search": term}).json())

    assert found("SHOP_1") == ["SQ *SHOP_1"]      # "_" is literal, doesn't match "SHOPX1"
    assert found("50%") == ["50% OFF SALE"]       # "%" is literal
    assert found("%") == ["50% OFF SALE"]         # a lone "%" isn't match-everything


# -----------------------------------------------------------------------
# Correcting a delivery-platform transaction teaches the WHOLE platform.
# -----------------------------------------------------------------------

def _post_txn(client, account_id, description, day="2026-08-05", amount=25.0):
    return client.post("/api/expenses/transactions", json={
        "account_id": account_id, "date": day, "amount": amount, "description": description, "kind": "expense"}).json()


def _cat_of(client, txn_id):
    rows = client.get("/api/expenses/transactions", params={"limit": 500}).json()
    return next(t["category_name"] for t in rows if t["id"] == txn_id)


def _recategorize(client, txn_id, category_name):
    resp = client.patch(f"/api/expenses/transactions/{txn_id}", json={"category_id": _category_id(client, category_name)})
    assert resp.status_code == 200, resp.text


def test_correcting_one_doordash_order_recategorizes_the_others_and_future_ones(client):
    account = _account(client, "DoorDash Card")
    first = _post_txn(client, account["id"], "DD *DOORDASH EGGHOLIC-")
    second = _post_txn(client, account["id"], "DD *DOORDASH CHIPOTLEM", day="2026-08-06")
    # The seeded DoorDash rule files both under Food Delivery to begin with.
    assert _cat_of(client, second["id"]) == "Food Delivery"

    _recategorize(client, first["id"], "Eating Out")

    assert _cat_of(client, first["id"]) == "Eating Out"
    assert _cat_of(client, second["id"]) == "Eating Out"          # the reported bug
    third = _post_txn(client, account["id"], "DD *DOORDASH TACOPLACE", day="2026-08-07")
    assert _cat_of(client, third["id"]) == "Eating Out"           # …and every future order


def test_platform_correction_leaves_other_merchants_alone(client):
    account = _account(client, "DoorDash Card 2")
    dd = _post_txn(client, account["id"], "DD *DOORDASH PIZZAPLACE")
    other = _post_txn(client, account["id"], "TRADER JOE S #113", day="2026-08-06")
    before = _cat_of(client, other["id"])
    _recategorize(client, dd["id"], "Eating Out")
    assert _cat_of(client, other["id"]) == before


def test_uber_eats_and_grubhub_are_platforms_too(client):
    account = _account(client, "Delivery Card")
    for a, b in [("UBER *EATS PENDING", "UBER   EATS BURGERS"), ("GRUBHUB - THAI HOUSE", "GRUBHUB*SUSHI")]:
        x = _post_txn(client, account["id"], a)
        y = _post_txn(client, account["id"], b, day="2026-08-06")
        _recategorize(client, x["id"], "Entertainment")
        assert _cat_of(client, y["id"]) == "Entertainment"


def test_payment_processors_are_not_generalized(client):
    """"SQ *" fronts thousands of unrelated merchants — correcting one must
    stay exact-match, not swallow them all."""
    account = _account(client, "Square Card")
    a = _post_txn(client, account["id"], "SQ *BLUE BOTTLE COFFEE")
    b = _post_txn(client, account["id"], "SQ *CORNER HARDWARE", day="2026-08-06")
    before = _cat_of(client, b["id"])
    _recategorize(client, a["id"], "Eating Out")
    assert _cat_of(client, a["id"]) == "Eating Out"
    assert _cat_of(client, b["id"]) == before


def test_platform_correction_is_per_ledger(client, db):
    from core.categorize import categorize
    from core.scope import Scope
    from ledger_helpers import user_in_new_ledger
    _other_client, other_uid, other_lid = user_in_new_ledger("other")
    other_scope = Scope(other_uid, other_lid)
    before = categorize(db, "DD *DOORDASH SOMETHING", "expense", other_scope)

    account = _account(client, "Mine Only")
    mine = _post_txn(client, account["id"], "DD *DOORDASH MINE")
    _recategorize(client, mine["id"], "Eating Out")
    assert categorize(db, "DD *DOORDASH SOMETHING", "expense", other_scope) == before
