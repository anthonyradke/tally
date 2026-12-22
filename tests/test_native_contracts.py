from datetime import date

from app import logos
from tests import test_bank
from tests.conftest import txn

fake, linked = test_bank.fake, test_bank.linked


def test_native_bank_rows(client, linked, fake, world):
    fake.push(added=[test_bank.row("new", "acc-chk", 12.35, "2026-09-10", "Shop"),
                     test_bank.row("hold", "acc-chk", 8, "2026-09-10", pending=True)])
    assert client.post("/api/bank/sync").is_success
    reviews = client.get("/api/checkin")
    assert reviews.is_success and reviews.json() == client.get("/api/bank/inbox").json()
    posted, hold = reviews.json()
    assert posted["amount"] == 1235 and posted["guess"]["amount"] == 1235
    assert hold["pending"] and hold["guess"] is None
    card = client.get("/api/cards").json()[str(world["chk"])]
    assert {"bank_current": 90000, "ledger_balance": 100000, "unreviewed_count": 1,
            "unreviewed_total": 1235, "pending_total": 800}.items() <= card.items()
    assert set(("balance_at", "art", "mask", "subtype", "institution", "color")) <= card.keys()


def test_native_read_aliases(client, world, monkeypatch, tmp_path):
    assert client.get("/api/checkin").status_code == 404
    cleanup = client.get("/api/cleanup")
    assert cleanup.is_success and cleanup.json() == client.get("/api/names/cleanup").json()
    path = tmp_path / "logo.png"
    path.write_bytes(b"sample")
    monkeypatch.setattr(logos, "resolve", lambda *args: path)
    monkeypatch.setattr(logos, "color_of", lambda *args: "#10AF83")
    assert client.get("/api/logo/Coffee%20Bar").content == client.get("/api/logo?name=Coffee+Bar").content == b"sample"
    assert client.get("/api/logo/color?name=Coffee+Bar").json() == {"color": "#10AF83", "wash": True}


def test_split_preserves_source_and_rejects_replay(client, world):
    people = [client.post("/api/accounts", json={"name": name + " (owes me)", "kind": "cash"}).json()["id"]
              for name in ("One", "Two")]
    row = client.post("/api/transactions", json=txn(world, date=date.today().isoformat(), note="original")).json()
    url = f"/api/transactions/{row['id']}/split"
    body = {"people": people, "category_id": world["move"], "expected_cents": 1234}
    assert client.post(url, json={**body, "people": people + [world["sav"]]}).status_code == 422
    assert client.post(url, json={**body, "expected_cents": 1233}).status_code == 409
    result = client.post(url, json=body).json()
    assert [r["amount"] for r in result] == [412, 411, 411]
    assert result[0]["id"] == row["id"] and result[0]["note"] == "original"
    assert len({r["split_group"] for r in result}) == 1
    assert client.post(url, json=body).status_code == 409
    highlights = client.get("/api/insights/highlights").json()
    assert set(highlights) == {"recurring", "notable", "owes"}
    assert {r["account_id"]: r["balance"] for r in highlights["owes"]} == dict.fromkeys(people, 411)
