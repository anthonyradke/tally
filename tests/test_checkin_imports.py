"""Import branches use bank rows, including both legs of a single ledger transfer."""
from contextlib import closing

from app import bank
from tests import test_bank
from tests.conftest import txn
from tests.test_bank_integrity import DAY, INBOX, push, start, undo
from tests.test_setup import prow

fake, linked, row = test_bank.fake, test_bank.linked, test_bank.row
IMPORTS = "/api/bank/imports"


def test_imports_partition_tracked_posted_history(client, linked, fake, world):
    entry = client.post("/api/transactions", json=txn(world, what="Market", amount=12.34, date=DAY)).json()
    push(client, fake, row("match", "acc-card", 12.34, DAY, "SUPERMARKET"),
         row("posted", "acc-chk", 42, DAY, "FARM"), row("skip", "acc-chk", -7, DAY, "GIFT"),
         row("new", "acc-card", 12, DAY, "STORE"), row("hold", "acc-card", 23, DAY, pending=True),
         row("old", "acc-card", 50, "2025-01-01"), row("zero", "acc-card", 0, DAY))
    with closing(bank.connect()) as b, b:
        b.execute("UPDATE accounts SET since='2026-09-01' WHERE id=?", (linked["Card"],))
    items = {r["raw"]: r for r in client.get(INBOX).json()}
    added = client.post(f"{INBOX}/{items['FARM']['id']}/accept", json={"category_id": world["food"]}).json()
    skipped = client.post(f"{INBOX}/{items['GIFT']['id']}/ignore").json()
    response = client.get(IMPORTS)
    assert "plaid_id" not in response.text and "access_token" not in response.text
    branches = response.json()
    assert {k: [r["raw"] for r in rows] for k, rows in branches.items()} == {
        "matched": ["SUPERMARKET"], "auto": [], "added": ["FARM"], "waiting": ["STORE"], "skipped": ["GIFT"]}
    assert branches["matched"][0]["txn_id"] == entry["id"]
    assert branches["added"][0]["txn_id"] == added["id"]
    assert branches["waiting"] == [r for r in client.get(INBOX).json() if not r["pending"]]
    [gift] = branches["skipped"]
    assert gift["amount"] == -700 and "txn_id" not in gift
    path = f"{IMPORTS}/{gift['id']}/reopen"
    assert client.post(path, json={}).status_code == 409
    assert client.post(path, json={"version": gift["version"]}).is_success
    assert client.post(path, json={"version": gift["version"]}).status_code == 409
    assert undo(client, skipped).status_code == 409
    assert {x["raw"] for x in client.get(IMPORTS).json()["waiting"]} == {"STORE", "GIFT"}


def test_imports_transfer_and_rule_outside_recent_window(client, fake, monkeypatch):
    start(client, fake, monkeypatch, prow("out", "acc-chk", 100, DAY, "PAYMENT TO CARD"),
          prow("in", "acc-card", -100, DAY, "PAYMENT THANK YOU"),
          prow("pay", "acc-chk", -88, DAY, "SUN PAYROLL", "Sun", "INCOME_WAGES", "HIGH"))
    with closing(bank.connect()) as b, b:
        b.execute("UPDATE txns SET decided_at='2000-01-01'")
        b.execute("UPDATE txns SET how='rule' WHERE plaid_id='pay'")
    assert not client.get("/api/bank/recent").json()
    branches = client.get(IMPORTS).json()
    [match] = branches["matched"]
    assert len(branches["auto"]) == 2
    assert match["txn_id"] in {r["txn_id"] for r in branches["auto"]}
    assert sum(len(rows) for rows in branches.values()) == 3
    push(client, fake, removed=["pay"])
    assert len(client.get(IMPORTS).json()["auto"]) == 1


def test_imports_recheck_mapping_and_amount_before_reopen(client, fake, linked):
    push(client, fake, row("x", "acc-card", 41, DAY, "STORE"))
    [item] = client.get(INBOX).json()
    assert client.post(f"{INBOX}/{item['id']}/ignore").is_success
    [prior] = client.get(IMPORTS).json()["skipped"]
    path = f"{IMPORTS}/{item['id']}/reopen"
    fake.push(modified=[row("x", "acc-card", 42, DAY, "STORE")])
    push(client, fake)
    assert client.post(path, json={"version": prior["version"]}).status_code == 409
    [updated] = client.get(IMPORTS).json()["skipped"]
    with closing(bank.connect()) as b, b:
        b.execute("UPDATE accounts SET tally_account_id=NULL WHERE id=?", (linked["Card"],))
    assert client.post(path, json={"version": updated["version"]}).status_code == 409
    assert not any(client.get(IMPORTS).json().values())


def test_stale_reopen_cannot_unlink_new_decision(client, fake, linked, world):
    push(client, fake, row("x", "acc-card", 41, DAY, "STORE"))
    [item] = client.get(INBOX).json()
    skipped = client.post(f"{INBOX}/{item['id']}/ignore").json()
    [prior] = client.get(IMPORTS).json()["skipped"]
    assert undo(client, skipped).is_success
    added = client.post(f"{INBOX}/{item['id']}/accept", json={"category_id": world["food"]}).json()
    assert client.post(f"{IMPORTS}/{item['id']}/reopen", json={"version": prior["version"]}).status_code == 409
    [current] = client.get(IMPORTS).json()["added"]
    assert current["txn_id"] == added["id"]
    assert undo(client, added).is_success
    [restored] = client.get(IMPORTS).json()["waiting"]
    assert restored["id"] == item["id"] and restored["version"] != item["version"]
