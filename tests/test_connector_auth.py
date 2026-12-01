"""The connector's credential (app/connector_auth.py): only on /api/connector/*, only from loopback, never through
Tailscale Serve, never the app's token, and 404 when it isn't configured. All values are made up."""
from __future__ import annotations
import pytest
from fastapi.testclient import TestClient

CT = "c" * 40
MAIN = "m" * 40
GOOD = {"Authorization": f"Bearer {CT}"}
PATHS = ("/api/connector/checkin", "/api/connector/balances", "/api/connector/categories", "/api/connector/month")


@pytest.fixture
def local(client):
    """A client on 127.0.0.1 (the connector service's view), on the same app and database as `client`."""
    from app.main import app
    return TestClient(app, raise_server_exceptions=False, client=("127.0.0.1", 50000),
                      base_url="http://127.0.0.1:8000")


def test_404_when_the_token_is_not_set(local, monkeypatch):
    monkeypatch.delenv("TALLY_CONNECTOR_TOKEN", raising=False)
    for p in PATHS:
        assert local.get(p, headers=GOOD).status_code == 404
    assert local.post("/api/connector/undo", json={}, headers=GOOD).status_code == 404


def test_404_when_the_token_is_short_or_the_app_token(local, monkeypatch):
    monkeypatch.setenv("TALLY_CONNECTOR_TOKEN", "short")
    assert local.get("/api/connector/balances", headers={"Authorization": "Bearer short"}).status_code == 404
    monkeypatch.setenv("TALLY_TOKEN", MAIN)
    monkeypatch.setenv("TALLY_CONNECTOR_TOKEN", MAIN)
    assert local.get("/api/connector/balances", headers={"Authorization": f"Bearer {MAIN}"}).status_code == 404


def test_token_required_and_compared(local, world, monkeypatch):
    monkeypatch.setenv("TALLY_CONNECTOR_TOKEN", CT)
    assert local.get("/api/connector/balances").status_code == 401
    assert local.get("/api/connector/balances", headers={"Authorization": "Bearer " + "d" * 40}).status_code == 401
    assert local.get("/api/connector/balances", headers={"Authorization": CT}).status_code == 401  # no "Bearer"
    r = local.get("/api/connector/balances", headers=GOOD)
    assert r.status_code == 200 and "accounts" in r.json()


def test_the_app_token_is_refused_on_connector_routes(local, world, monkeypatch):
    monkeypatch.setenv("TALLY_TOKEN", MAIN)
    monkeypatch.setenv("TALLY_CONNECTOR_TOKEN", CT)
    assert local.get("/api/connector/balances", headers={"Authorization": f"Bearer {MAIN}"}).status_code == 401
    assert local.get("/api/connector/balances", headers=GOOD).status_code == 200


def test_the_connector_token_is_refused_everywhere_else(local, client, world, monkeypatch):
    monkeypatch.setenv("TALLY_CONNECTOR_TOKEN", CT)
    # Even on a server with no app token (open), the connector's credential opens nothing else.
    for path in ("/api/bootstrap", "/export/log.csv", "/api/bank", "/api/names/cleanup", "/api/health"):
        assert local.get(path, headers=GOOD).status_code == 403, path
    assert local.post("/api/accounts", json={"name": "X", "kind": "cash"}, headers=GOOD).status_code == 403
    assert local.delete("/api/transactions/1", headers=GOOD).status_code == 403
    monkeypatch.setenv("TALLY_TOKEN", MAIN)
    assert local.get("/api/bootstrap", headers=GOOD).status_code == 403
    assert local.get("/api/bootstrap", headers={"Authorization": f"Bearer {MAIN}"}).status_code == 200


def test_only_from_loopback(client, world, monkeypatch):
    monkeypatch.setenv("TALLY_CONNECTOR_TOKEN", CT)
    from app.main import app
    remote = TestClient(app, raise_server_exceptions=False, client=("100.64.0.9", 50000),
                        base_url="http://127.0.0.1:8000")
    assert remote.get("/api/connector/balances", headers=GOOD).status_code == 403
    # The default test client isn't on loopback either ("testclient", Host "testserver").
    assert client.get("/api/connector/balances", headers=GOOD).status_code == 403


def test_only_with_a_loopback_host_header(local, world, monkeypatch):
    monkeypatch.setenv("TALLY_CONNECTOR_TOKEN", CT)
    for host in ("host.example.ts.net:8443", "example.com", "127.0.0.1.example.com", "localhost.evil:80"):
        assert local.get("/api/connector/balances", headers={**GOOD, "Host": host}).status_code == 403, host
    for host in ("127.0.0.1:8000", "localhost:8000", "[::1]:8000", "localhost"):
        assert local.get("/api/connector/balances", headers={**GOOD, "Host": host}).status_code == 200, host


@pytest.mark.parametrize("header", ["Tailscale-User-Login", "Tailscale-User-Name", "Tailscale-Headers-Info",
                                    "X-Forwarded-For", "X-Forwarded-Host", "X-Forwarded-Proto", "Forwarded",
                                    "X-Real-IP", "Via"])
def test_refused_through_a_proxy(local, world, monkeypatch, header):
    """Tailscale Serve proxies the tailnet to the same loopback port and adds identity and forwarding headers."""
    monkeypatch.setenv("TALLY_CONNECTOR_TOKEN", CT)
    assert local.get("/api/connector/balances", headers={**GOOD, header: "x"}).status_code == 403


def test_connector_paths_never_fall_back_to_the_app_login(local, world, monkeypatch):
    """With the app's token and owner, a connector path still wants the connector's own credential."""
    monkeypatch.setenv("TALLY_TOKEN", MAIN)
    monkeypatch.setenv("TALLY_OWNER", "owner@example")
    monkeypatch.setenv("TALLY_CONNECTOR_TOKEN", CT)
    app_login = {"Authorization": f"Bearer {MAIN}", "Tailscale-User-Login": "owner@example"}
    assert local.get("/api/connector/balances", headers=app_login).status_code == 403  # proxied
    assert local.get("/api/connector/nothing-here", headers=GOOD).status_code == 404
    assert local.get("/api/connector", headers=GOOD).status_code == 404


def test_is_connector_matches_whole_segments():
    from starlette.requests import Request
    from app.connector_auth import is_connector
    req = lambda p: Request({"type": "http", "path": p, "headers": []})
    assert is_connector(req("/api/connector/checkin")) and is_connector(req("/api/connector"))
    assert not is_connector(req("/api/connectors")) and not is_connector(req("/api/connectorx/checkin"))
    assert not is_connector(req("/API/connector/checkin"))
