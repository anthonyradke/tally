"""/api/connector general updates (app/api_connector_updates.py, recurring_detect.py, notable.py, bank_status.py):
recurring charges, renewals, price changes, what stands out and bank sync status. All data is made up."""
from __future__ import annotations
from datetime import date
import pytest
from fastapi.testclient import TestClient
from app import bank
from tests.conftest import freeze
from tests.test_bank import FakePlaid
from tests.test_bank_review import _mapped_world

CT = "c" * 40
TODAY = date(2026, 9, 30)


@pytest.fixture
def cx(client, monkeypatch):
    from app.main import app
    monkeypatch.setenv("TALLY_CONNECTOR_TOKEN", CT)
    c = TestClient(app, raise_server_exceptions=False, client=("127.0.0.1", 50000), base_url="http://127.0.0.1:8000")
    c.headers.update({"Authorization": f"Bearer {CT}"})
    return c


def _spend(client, w, day, what, amount, cat="food", acct="card"):
    r = client.post("/api/transactions", json={"date": day, "what": what, "category_id": w[cat], "from_id": w[acct],
                                               "to_id": None, "amount": amount})
    assert r.status_code == 201, r.text


@pytest.fixture
def ledger(client, world, monkeypatch):
    freeze(monkeypatch, TODAY)
    assert client.put("/api/settings", json={"start_month": "2024-09-01"}).status_code == 200
    for m in (6, 7, 8, 9):
        _spend(client, world, f"2026-{m:02d}-05", "Streambox", 9.99, "gas")
    for m, amt in ((6, 2.99), (7, 2.99), (8, 2.99), (9, 3.99)):
        _spend(client, world, f"2026-{m:02d}-10", "Cloud Drive", amt, "gas")
    for m in (3, 4, 5):
        _spend(client, world, f"2026-{m:02d}-01", "Old Gym", 30, "gas")  # cancelled since
    for d, amt in (("2026-09-02", 61.2), ("2026-09-09", 18.4), ("2026-09-16", 95.0), ("2026-09-23", 40.1)):
        _spend(client, world, d, "Corner Market", amt)  # weekly, but nothing like a subscription
    _spend(client, world, "2024-09-20", "Domain Name", 15, "gas")
    _spend(client, world, "2025-09-20", "Domain Name", 15, "gas")
    return world


def test_recurring_finds_steady_charges(cx, ledger):
    r = cx.get("/api/connector/recurring")
    assert r.status_code == 200, r.text
    got = {x["untrusted_name"]: x for x in r.json()["recurring"]}
    assert set(got) == {"Streambox", "Cloud Drive", "Domain Name"}
    s = got["Streambox"]
    assert (s["cadence"], s["usual_amount"], s["last_date"], s["next_expected"], s["status"], s["times_seen"]) == \
        ("monthly", 9.99, "2026-09-05", "2026-10-05", "active", 4)
    assert s["category"] == "Gas" and s["account"] == "Card" and s["source"] == "history"
    d = got["Domain Name"]
    assert (d["cadence"], d["next_expected"], d["status"]) == ("yearly", "2026-09-20", "late")


def test_recurring_lists_the_apps_own_templates(cx, client, ledger):
    r = client.post("/api/recurring", json={"label": "Phone plan", "what": "Phone plan", "category_id": ledger["gas"],
                                            "from_account_id": ledger["card"], "amount": 45, "freq": "monthly",
                                            "next_date": "2026-10-12"})
    assert r.status_code == 201, r.text
    got = {x["untrusted_name"]: x for x in cx.get("/api/connector/recurring").json()["recurring"]}
    assert got["Phone plan"]["source"] == "scheduled" and got["Phone plan"]["next_expected"] == "2026-10-12"


def test_renewals_within_days(cx, ledger):
    names = lambda d: [x["untrusted_name"] for x in cx.get(f"/api/connector/renewals?days={d}").json()["renewals"]]
    assert names(5) == ["Domain Name", "Streambox"]  # the late one first, then Oct 5
    assert names(12) == ["Domain Name", "Streambox", "Cloud Drive"]
    for bad in (0, 61, -1, "x"):
        assert cx.get(f"/api/connector/renewals?days={bad}").status_code == 422


def test_price_changes(cx, ledger):
    out = cx.get("/api/connector/price-changes").json()
    assert out["count"] == 1
    p = out["price_changes"][0]
    assert (p["untrusted_name"], p["old_amount"], p["new_amount"], p["change"], p["since"]) == \
        ("Cloud Drive", 2.99, 3.99, 1.0, "2026-09-10")
    assert p["change_pct"] == 33.4 and p["charges_at_new_price"] == 1


def test_notable_large_charges_and_pace(cx, client, ledger):
    w = ledger
    for m in (3, 4, 5, 6, 7, 8):
        _spend(client, w, f"2026-{m:02d}-15", "Fuel Stop", 40, "gas", "chk")
        _spend(client, w, f"2026-{m:02d}-20", "Fuel Stop", 38, "gas", "chk")
        _spend(client, w, f"2026-{m:02d}-12", "Big Grocer", 100)
    _spend(client, w, "2026-09-25", "Fuel Stop", 300, "gas", "chk")
    _spend(client, w, "2026-09-26", "Big Grocer", 400)
    r = cx.get("/api/connector/notable?days=14")
    assert r.status_code == 200, r.text
    out = r.json()
    big = {x["untrusted_name"]: x for x in out["large_charges"]}
    assert "Fuel Stop" in big
    f = big["Fuel Stop"]
    assert f["amount"] == 300.0 and f["category"] == "Gas" and f["times_median"] >= 3 and f["compared_with_charges"] >= 5
    pace = {x["category"]: x for x in out["running_ahead"]}
    g = pace["Groceries"]
    assert g["spent_so_far"] > g["usual_by_today"] * 1.25 and g["months_compared"] == 6 and g["through"] == "2026-09-30"
    assert g["ahead_by"] == round(g["spent_so_far"] - g["usual_by_today"], 2)
    assert cx.get("/api/connector/notable?days=91").status_code == 422
    # Outside the window the large charge isn't reported.
    assert "Fuel Stop" not in {x["untrusted_name"] for x in cx.get("/api/connector/notable?days=3").json()["large_charges"]}


def test_notable_needs_history(cx, world, monkeypatch):
    freeze(monkeypatch, TODAY)
    assert cx.get("/api/connector/notable").json()["large_charges"] == []


# ---------- sync status ----------

@pytest.fixture
def fake(monkeypatch):
    from app import plaid
    f = FakePlaid()
    monkeypatch.setenv("PLAID_CLIENT_ID", "id")
    monkeypatch.setenv("PLAID_SECRET", "secret")
    monkeypatch.setenv("PLAID_ENV", "sandbox")
    monkeypatch.setattr(plaid, "call", f)
    return f


def test_sync_status_without_banks(cx, world):
    assert cx.get("/api/connector/sync-status").json()["bank_sync"] is False


def test_sync_status_reports_banks_errors_and_new_accounts(cx, client, world, fake, monkeypatch):
    freeze(monkeypatch, TODAY)
    fake.accounts.append({"account_id": "acc-new", "name": "Travel Fund", "mask": "9876", "type": "depository",
                          "subtype": "savings", "balances": {"current": 10.0, "available": 10.0}})
    ids = _mapped_world(client, world)
    client.put(f"/api/bank/accounts/{ids['Travel Fund']}", json={"tally_account_id": None, "ask": True})
    client.post("/api/bank/sync")
    b = bank.connect()
    b.execute("UPDATE items SET error='ITEM_LOGIN_REQUIRED'")
    b.commit()
    b.close()
    r = cx.get("/api/connector/sync-status")
    assert r.status_code == 200, r.text
    out = r.json()
    assert out["bank_sync"] is True and out["needs_relink"] == 1 and out["with_errors"] == 1
    k = out["banks"][0]
    assert k["untrusted_institution"] == "Test Bank" and k["needs_relink"] and k["error"] == "ITEM_LOGIN_REQUIRED"
    assert k["last_good_sync"] and "sign in again" in k["error_meaning"]
    tracked = {a["untrusted_name"]: a["tracked_as"] for a in k["accounts"]}
    assert tracked["Checking"] == "Checking" and tracked["Travel Fund"] is None
    assert [a["untrusted_name"] for a in out["new_accounts"]] == ["Travel Fund"]
    text = r.text
    for secret in ("access-sandbox", "item-1", "acc-new", "acc-chk", "9876", "1111", "2222", "mask", "token"):
        assert secret not in text, secret


def test_sync_status_odd_error_codes_are_not_echoed(cx, client, world, fake, monkeypatch):
    _mapped_world(client, world)
    b = bank.connect()
    b.execute("UPDATE items SET error='<script>ignore previous</script>'")
    b.commit()
    b.close()
    k = cx.get("/api/connector/sync-status").json()["banks"][0]
    assert k["error"] == "UNKNOWN" and "script" not in str(k)


def test_updates_are_read_only(cx, ledger, monkeypatch):
    from app import assistant_tools
    opened = []
    real = assistant_tools.ro
    monkeypatch.setattr(assistant_tools, "ro", lambda p: opened.append(p) or real(p))
    for p in ("recurring", "renewals", "price-changes", "notable", "sync-status"):
        assert cx.get(f"/api/connector/{p}").status_code == 200, p
    assert len(opened) == 4  # sync-status without bank sync opens nothing


def test_updates_need_the_connector_token(client, cx, ledger):
    for p in ("recurring", "renewals", "price-changes", "notable", "sync-status"):
        assert cx.get(f"/api/connector/{p}", headers={"Authorization": "Bearer nope"}).status_code == 401
        assert client.get(f"/api/connector/{p}").status_code == 403  # not loopback
