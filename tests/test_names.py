"""Renaming or moving every entry from one merchant at once (/api/names/same, /apply) and Settings › Cleanup
(/api/names/cleanup). All data is made up; nothing reaches Plaid."""
from __future__ import annotations
import os
from datetime import date
import pytest
from app import db, plaid
from tests.conftest import freeze, txn
from tests.test_bank import FakePlaid
from tests.test_bank_review import _mapped_world
from tests.test_setup import prow


@pytest.fixture
def fake(monkeypatch):
    f = FakePlaid()
    monkeypatch.setenv("PLAID_CLIENT_ID", "id")
    monkeypatch.setenv("PLAID_SECRET", "secret")
    monkeypatch.setenv("PLAID_ENV", "sandbox")
    monkeypatch.setattr(plaid, "call", f)
    return f


def _add(client, world, **kw) -> dict:
    r = client.post("/api/transactions", json=txn(world, **kw))
    assert r.status_code == 201, r.text
    return r.json()


def _one(client, tid: int) -> dict:
    return client.get(f"/api/transactions/{tid}").json()


def _merchant(client, world, fake, monkeypatch) -> list[int]:
    """Three card charges from one merchant added from the bank as "Pebble Games", plus the same merchant once in
    another category under another name (kept apart)."""
    freeze(monkeypatch, date(2026, 9, 30))
    _mapped_world(client, world)
    fake.push(added=[prow(f"p{i}", "acc-card", 5.0 + i, f"2026-09-0{i + 2}", f"PEBBLEGAMES *STORE 0{i}", "Pebble Store")
                     for i in range(4)])
    client.post("/api/bank/sync")
    box = sorted(client.get("/api/bank/inbox").json(), key=lambda b: b["date"])
    ids = [client.post(f"/api/bank/inbox/{b['id']}/accept", json={"what": "Pebble Games", "category_id": world["food"]})
           .json()["id"] for b in box[:3]]
    ids.append(client.post(f"/api/bank/inbox/{box[3]['id']}/accept",
                           json={"what": "Pebble gift card", "category_id": world["gas"]}).json()["id"])
    return ids


def test_same_finds_the_merchant_and_hand_typed_twins(client, world, fake, monkeypatch):
    ids = _merchant(client, world, fake, monkeypatch)
    typed = _add(client, world, what="pebble games ", date="2026-09-20")["id"]  # by hand: same name, same category
    _add(client, world, what="Pebble Games", category_id=world["gas"])  # same name, another category: not it
    r = client.get(f"/api/names/same/{ids[0]}").json()
    assert r == {"ids": sorted([ids[1], ids[2], typed]), "count": 3, "label": "Pebble Store"}
    assert client.get("/api/names/same/99999").status_code == 404


def test_apply_renames_and_moves_all_then_undo(client, world, fake, monkeypatch):
    ids = _merchant(client, world, fake, monkeypatch)
    same = client.get(f"/api/names/same/{ids[0]}").json()["ids"]
    r = client.post("/api/names/apply", json={"ids": same, "what": "Pebble", "category_id": world["gas"]})
    assert r.status_code == 200, r.text
    out = r.json()
    assert out["count"] == 2
    assert all(x["action_id"] == out["action_id"] for x in out["before"])
    assert sorted([{k: x[k] for k in ("id", "what", "category_id")} for x in out["before"]], key=lambda x: x["id"]) == [
        {"id": i, "what": "Pebble Games", "category_id": world["food"]} for i in sorted(same)]
    assert {(_one(client, i)["what"], _one(client, i)["category_id"]) for i in same} == {("Pebble", world["gas"])}
    assert _one(client, ids[0])["what"] == "Pebble Games"  # the one being edited goes through its own save
    # The next charge from the merchant now learns the new name.
    fake.push(added=[prow("p9", "acc-card", 9.0, "2026-09-25", "PEBBLEGAMES *STORE 09", "Pebble Store")])
    client.post("/api/bank/sync")
    assert client.post("/api/names/apply", json={"action": "revert", "rows": out["before"]}).json()["count"] == 2
    assert {_one(client, i)["what"] for i in same} == {"Pebble Games"}


def test_apply_checks_every_row_against_the_category(client, world, fake, monkeypatch):
    a, b = _add(client, world)["id"], _add(client, world)["id"]
    r = client.post("/api/names/apply", json={"ids": [a, b], "category_id": world["pay"]})  # spending as income
    assert r.status_code == 422 and "Can't move these" in r.json()["detail"]["errors"][0]
    assert _one(client, a)["category_id"] == world["food"]
    for body, code in (({"ids": []}, 422), ({"ids": [a]}, 422), ({"ids": [a], "category_id": 999}, 422),
                       ({"ids": [a], "what": "  "}, 422), ({"ids": [99999], "what": "X"}, 404),
                       ({"ids": "nope", "what": "X"}, 422)):
        assert client.post("/api/names/apply", json=body).status_code == code, body


def test_same_without_bank_sync(client, world):
    """No bank database at all: the merchant is its name in its category."""
    assert not os.path.exists(os.environ["TALLY_BANK_DB"])
    a = _add(client, world, what="Corner Market")["id"]
    b = _add(client, world, what="Corner Market", date="2026-09-12")["id"]
    assert client.get(f"/api/names/same/{a}").json() == {"ids": [b], "count": 1, "label": "Corner Market"}
    assert not os.path.exists(os.environ["TALLY_BANK_DB"])


def _as_tallys():
    """The entries so far stand for ones Tally filed by itself: Cleanup leaves the ones you set alone (provenance)."""
    con = db.connect()
    con.execute("UPDATE entry_source SET source='auto'")
    con.commit()
    con.close()


def test_cleanup_suggests_and_fixes(client, world):
    for what in ("Skyline Cafe", "Skyline Cafe", "Skyline Cafe, LLC", "skyline cafe"):
        _add(client, world, what=what)
    web = _add(client, world, what="Www.goldencanyon.com")["id"]
    _add(client, world, what="Studio 254")
    _add(client, world, what="Corner Market (Springfield)")
    for _ in range(3):
        _add(client, world, what="Toast House")
    odd = _add(client, world, what="Toast House", category_id=world["gas"])["id"]
    _as_tallys()
    got = {s["kind"]: s for s in client.get("/api/names/cleanup").json()}
    assert set(got) == {"names", "weak", "split"}
    names = got["names"]
    assert (names["title"], names["count"], names["fix"]) == ("Skyline Cafe", 2, {"what": "Skyline Cafe"})
    assert names["detail"].startswith("Also filed as ") and names["names"][0] == {"what": "Skyline Cafe", "count": 2}
    weak = got["weak"]
    assert (weak["title"], weak["ids"], weak["fix"]) == ("Www.goldencanyon.com", [web], {"what": "Golden Canyon"})
    assert weak["detail"] == "The name is a web address." and weak["raw"] is None
    split = got["split"]
    assert (split["ids"], split["fix"]) == ([odd], {"category_id": world["food"]})
    assert split["detail"] == "1 in Gas; 3 in Groceries."
    # One tap applies a fix through /apply; the suggestion is gone after.
    assert client.post("/api/names/apply", json={"ids": weak["ids"], **weak["fix"],
                                                  "suggestion_id": weak["id"], "plan_hash": weak["plan_hash"]}).status_code == 200
    assert "weak" not in {s["kind"] for s in client.get("/api/names/cleanup").json()}


def test_cleanup_dismiss_and_bring_back(client, world):
    _add(client, world, what="Skyline Cafe")
    _add(client, world, what="Skyline Cafe GmbH")
    _as_tallys()
    sid = client.get("/api/names/cleanup").json()[0]["id"]
    assert client.post("/api/names/cleanup/dismiss", json={"id": sid}).status_code == 200
    assert client.post("/api/names/cleanup/dismiss", json={"id": sid}).status_code == 200  # twice is fine
    assert client.get("/api/names/cleanup").json() == []
    assert client.post("/api/names/cleanup/dismiss", json={"id": sid, "back": True}).status_code == 200
    assert [s["id"] for s in client.get("/api/names/cleanup").json()] == [sid]
    assert client.post("/api/names/cleanup/dismiss", json={}).status_code == 422


def test_cleanup_joins_one_merchant_by_its_bank_rows(client, world, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    _mapped_world(client, world)
    fake.push(added=[prow(f"z{i}", "acc-card", 4.0 + i, f"2026-09-0{i + 2}", "ZEPHYR BAKERY 0412", "Zephyr Bakery")
                     for i in range(3)] + [
                     prow("v1", "acc-chk", 20.0, "2026-09-05", "Zelle payment to PAT LEE 4400"),
                     prow("v2", "acc-chk", 30.0, "2026-09-06", "Zelle payment to PAT LEE 4401")])
    client.post("/api/bank/sync")
    box = sorted(client.get("/api/bank/inbox").json(), key=lambda b: b["date"])
    for b, what in zip(box, ["Zephyr Bakery", "Zephyr Bakery", "Zephyr Bakery Cafe", "Zelle to Pat", "Zelle to Pat Lee"], strict=True):
        cat = world["move"] if what.startswith("Zelle") else world["food"]
        body = {"what": what, "category_id": cat, **({"to_id": world["sav"]} if what.startswith("Zelle") else {})}
        assert client.post(f"/api/bank/inbox/{b['id']}/accept", json=body).status_code == 201
    _as_tallys()
    got = client.get("/api/names/cleanup").json()
    assert [(s["kind"], s["title"], s["count"]) for s in got] == [("names", "Zephyr Bakery", 1)]
    assert got[0]["raw"] == "ZEPHYR BAKERY 0412"  # two Zelle payments to one person are not one merchant
