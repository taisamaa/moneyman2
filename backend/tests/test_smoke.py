def test_version_endpoint(client):
    resp = client.get("/api/version")
    assert resp.status_code == 200
    assert resp.json()["api_version"]


def test_new_user_starts_with_no_accounts(client):
    # Accounts are no longer seeded for a new user (that hardcoded a
    # particular person's real accounts) — a fresh user starts empty.
    resp = client.get("/api/accounts")
    assert resp.status_code == 200
    assert resp.json() == []


def test_clean_db_isolation_a(client):
    # Create an extra account in this test...
    resp = client.post("/api/accounts", json={"name": "Isolation Probe", "type": "Checking"})
    assert resp.status_code == 201


def test_clean_db_isolation_b(client):
    # ...and confirm it's gone in this one (autouse clean_db reset it).
    resp = client.get("/api/accounts")
    names = {a["name"] for a in resp.json()}
    assert "Isolation Probe" not in names
    assert len(resp.json()) == 0
