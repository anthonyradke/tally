from contextlib import closing
from datetime import date

from app import api, api_insights, bank, plaid
from tests.conftest import freeze, txn


def ledger(client, world, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    monkeypatch.setattr(api_insights, "date", api.date)
    for body in (txn(world), txn(world, "move", date="2026-10-01"), txn(world, "move", date="2026-08-31")):
        assert client.post("/api/transactions", json=body).status_code == 201
    return client.post("/api/transactions", json=txn(world, "move", date="2026-09-29")).json()["id"]


def test_transfer_path_only_includes_linked_postings(client, world, monkeypatch):
    tid = ledger(client, world, monkeypatch)
    monkeypatch.setattr(plaid, "enabled", lambda: True)
    with closing(bank.connect()) as b, b:
        b.execute("INSERT INTO items(id,item_id,access_token) VALUES(1,'item','test')")
        for i, name in enumerate(("chk", "sav", "card"), 1):
            b.execute("INSERT INTO accounts(id,item_id,plaid_id,name,tally_account_id) VALUES(?,1,?,?,?)",
                      (i, name, name, world[name]))
        for i, (account, amount, posted, pending, status) in enumerate([
            (1, 1234, "2026-09-30", 0, "linked"), (2, -1200, "2026-10-01", 0, "linked"),
            (2, -1234, "2026-09-28", 1, "linked"), (2, -1234, "2026-09-29", 0, "ignored"),
            (1, -1234, "2026-09-29", 0, "linked"), (3, -1234, "2026-09-29", 0, "linked"),
        ]):
            b.execute("""INSERT INTO txns(plaid_id,account_id,date,authorized_date,amount,pending,status,txn_id)
                         VALUES(?,?,?,'2026-09-28',?,?,?,?)""", (str(i), account, posted, amount, pending, status, tid))
    data = client.get("/api/insights/transfers?ym=2026-09").json()
    assert data["bank_enabled"]
    path, = data["items"]
    assert path["entry"]["id"] == tid
    assert path["entry"]["amount"] == 1234
    assert path["sent"] == [{"amount": 1234, "date": "2026-09-30"}]
    assert path["received"] == [{"amount": 1200, "date": "2026-10-01"}]


def test_transfer_paths_without_bank_and_future_month(client, world, monkeypatch):
    ledger(client, world, monkeypatch)
    monkeypatch.setattr(plaid, "enabled", lambda: False)
    data = client.get("/api/insights/transfers?ym=2026-09").json()
    assert not data["bank_enabled"]
    path, = data["items"]
    assert path["sent"] == path["received"] == []
    assert client.get("/api/insights/transfers?ym=2026-10").json()["items"] == []
    assert client.get("/api/insights/transfers?ym=bogus").status_code == 422
