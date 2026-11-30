"""Bank rows Tally asks about instead of filing by itself (bank_unclear): payment rails, names that read like the
bank's text, catch-all categories and rows the bank isn't sure of. All data is made up; nothing reaches Plaid."""
from __future__ import annotations
from datetime import date
import pytest
from app import db, plaid
from tests.conftest import freeze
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


def _box(client) -> dict:
    return {b["raw"]: b for b in client.get("/api/bank/inbox").json()}


def _auto_on():
    con = db.connect()
    db.set_setting(con, "bank_auto", "1")
    con.commit()
    con.close()


def test_payment_rails_ask_and_are_never_added_by_themselves(client, world, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    _mapped_world(client, world)
    _auto_on()
    fake.push(added=[prow("v", "acc-chk", 12.0, "2026-09-12", "VENMO PAYMENT 7700123 WEB ID: 1100", None,
                          "GENERAL_SERVICES_OTHER", "VERY_HIGH"),
                     prow("z", "acc-chk", 50.0, "2026-09-13", "Zelle payment to PAT LEE 4400123", None,
                          "TRANSFER_OUT_ACCOUNT_TRANSFER", "HIGH"),
                     prow("p", "acc-chk", 20.0, "2026-09-14", "PAYMENT", None, "GENERAL_SERVICES_OTHER", "HIGH"),
                     prow("o", "acc-chk", 300.0, "2026-09-15", "Online Transfer to CHK ...0000 transaction#: 1")])
    r = client.post("/api/bank/sync").json()
    assert r["added"] == 0
    box = _box(client)
    v = box["VENMO PAYMENT 7700123 WEB ID: 1100"]["guess"]
    assert v["unclear"] == {"kind": "rail", "question": "Venmo · $12.00 — what was it for?",
                            "reason": "Venmo payments can be for anything."}
    assert v["what"] == "Venmo" and v["suggest"] is None  # not "Venmo Payment Web": how it moved, until answered
    z = box["Zelle payment to PAT LEE 4400123"]["guess"]
    assert z["unclear"]["question"].startswith("Zelle to Pat Lee · $50.00") and z["suggest"] == "Zelle to Pat Lee"
    assert box["PAYMENT"]["guess"]["unclear"]["reason"] == "The bank only says “Payment”."
    assert box["Online Transfer to CHK ...0000 transaction#: 1"]["guess"]["unclear"]["kind"] == "rail"
    assert client.post("/api/bank/inbox/accept-sure").json() == []


def test_paypal_with_a_merchant_behind_it_is_no_rail(client, world, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    _mapped_world(client, world)
    fake.push(added=[prow("s", "acc-card", 9.99, "2026-09-12", "PAYPAL INST XFER TUNEBOX*P40 WEB ID: PAYPALSI00",
                          "Tunebox", "ENTERTAINMENT_MUSIC", "VERY_HIGH")])
    client.post("/api/bank/sync")
    g = next(iter(_box(client).values()))["guess"]
    assert g["what"] == "Tunebox" and g["unclear"]["kind"] != "rail"  # asked only because no category fits


def test_a_name_that_reads_like_bank_text_asks_with_a_cleaner_one(client, world, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    _mapped_world(client, world)
    _auto_on()
    fake.push(added=[prow("w", "acc-card", 23.3, "2026-09-12", "WWW.GOLDENCANYON.COM", "Www.goldencanyon.com",
                          "FOOD_AND_DRINK_GROCERIES", "VERY_HIGH")])
    assert client.post("/api/bank/sync").json()["added"] == 0  # sure of its category, but not of its name
    g = _box(client)["WWW.GOLDENCANYON.COM"]["guess"]
    assert g["category_id"] == world["food"]
    assert g["unclear"]["kind"] == "name" and g["unclear"]["reason"] == "The name is a web address."
    assert g["unclear"]["question"] == "Www.goldencanyon.com · $23.30 — what should it be called?"
    assert g["suggest"] == "Golden Canyon"


def test_a_clear_sure_row_is_still_added(client, world, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    _mapped_world(client, world)
    _auto_on()
    fake.push(added=[prow("k", "acc-card", 41.0, "2026-09-12", "CORNER MARKET 0412", "Corner Market",
                          "FOOD_AND_DRINK_GROCERIES", "VERY_HIGH")])
    assert client.post("/api/bank/sync").json()["added"] == 1


def test_catch_all_and_unsure_guesses_ask(client, world, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    _mapped_world(client, world)
    shopping = client.post("/api/categories", json={"name": "Shopping", "type": "Spending"}).json()["id"]
    fake.push(added=[prow("m", "acc-card", 30.0, "2026-09-12", "PEBBLE GOODS", "Pebble Goods",
                          "GENERAL_MERCHANDISE_OTHER_GENERAL_MERCHANDISE", "MEDIUM"),
                     prow("h", "acc-card", 31.0, "2026-09-13", "HARBOR GOODS", "Harbor Goods",
                          "GENERAL_MERCHANDISE_OTHER_GENERAL_MERCHANDISE", "HIGH"),
                     prow("l", "acc-card", 12.0, "2026-09-14", "QUILL AND CO", "Quill And Co",
                          "FOOD_AND_DRINK_GROCERIES", "LOW"),
                     prow("n", "acc-card", 13.0, "2026-09-15", "ZEPHYR THINGS")])
    client.post("/api/bank/sync")
    box = _box(client)
    m = box["PEBBLE GOODS"]["guess"]
    assert m["category_id"] == shopping and m["unclear"]["kind"] == "category"
    assert m["unclear"]["reason"] == "New here, and Shopping is only a guess."
    assert box["HARBOR GOODS"]["guess"]["unclear"] is None  # the bank is sure it's shopping
    assert box["QUILL AND CO"]["guess"]["unclear"] == {
        "kind": "unsure", "question": "Quill And Co · $12.00 — what was it?", "reason": "The bank isn’t sure what this is."}
    assert box["ZEPHYR THINGS"]["guess"]["unclear"]["reason"] == "Nothing like it in your history yet."


def test_other_is_a_catch_all(client, world, fake, monkeypatch):
    """A new merchant filed under Other because your other entries of that kind are there: asked about."""
    freeze(monkeypatch, date(2026, 9, 30))
    _mapped_world(client, world)
    other = client.post("/api/categories", json={"name": "Other", "type": "Spending"}).json()["id"]
    fake.push(added=[prow("a", "acc-card", 8.0, "2026-09-10", "TRINKET HUT", "Trinket Hut", "GENERAL_SERVICES_OTHER", "HIGH")])
    client.post("/api/bank/sync")
    bid = _box(client)["TRINKET HUT"]["id"]
    assert client.post(f"/api/bank/inbox/{bid}/accept", json={"category_id": other}).status_code == 201
    fake.push(added=[prow("b", "acc-card", 9.0, "2026-09-12", "BAUBLE BARN", "Bauble Barn", "GENERAL_SERVICES_OTHER", "HIGH")])
    client.post("/api/bank/sync")
    g = _box(client)["BAUBLE BARN"]["guess"]
    assert (g["category_id"], g["source"], g["unclear"]["kind"]) == (other, "plaid", "category")


def test_history_offers_the_past_ones_and_bank_shorthand_becomes_the_transfer(client, world, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    _mapped_world(client, world)
    cc = client.post("/api/categories", json={"name": "Card payments", "type": "Transfer"}).json()["id"]
    fake.push(added=[prow("a", "acc-card", 5.0, "2026-09-02", "GOLDENCANYONSALOON 01", "Goldencanyonsaloon"),
                     prow("b", "acc-card", 6.0, "2026-09-04", "GOLDENCANYONSALOON 02", "Goldencanyonsaloon"),
                     prow("c", "acc-card", 7.0, "2026-09-09", "GOLDENCANYONSALOON 03", "Goldencanyonsaloon"),
                     prow("x", "acc-chk", 100.0, "2026-09-03", "ACH PMT")])
    client.post("/api/bank/sync")
    box = _box(client)
    for raw in ("GOLDENCANYONSALOON 01", "GOLDENCANYONSALOON 02"):
        client.post(f"/api/bank/inbox/{box[raw]['id']}/accept", json={"category_id": world["food"]})
    client.post(f"/api/bank/inbox/{box['ACH PMT']['id']}/accept",
                json={"what": "Ach Pmt", "category_id": cc, "from_id": world["chk"], "to_id": world["card"]})
    box = _box(client)
    item = box["GOLDENCANYONSALOON 03"]
    assert item["guess"]["source"] == "history" and item["guess"]["confidence"] == "sure"
    assert item["guess"]["unclear"]["kind"] == "name" and item["guess"]["suggest"] == "Golden Canyon Saloon"
    assert item["same"]["count"] == 2 and item["same"]["label"] == "Goldencanyonsaloon"
    fake.push(added=[prow("y", "acc-chk", 100.0, "2026-09-20", "ACH PMT")])
    client.post("/api/bank/sync")
    g = _box(client)["ACH PMT"]["guess"]
    assert g["what"] == "Ach Pmt" and g["unclear"]["reason"] == "The name is bank shorthand."
    assert g["suggest"] == "Credit Card Payment"


def test_a_paired_move_is_clear(client, world, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    _mapped_world(client, world)
    client.post("/api/categories", json={"name": "Credit Card Payment", "type": "Transfer"})
    fake.push(added=[prow("o", "acc-chk", 250.0, "2026-09-12", "ONLINE TRANSFER TO CARD"),
                     prow("i", "acc-card", -250.0, "2026-09-13", "AUTOPAY PAYMENT - THANK YOU")])
    client.post("/api/bank/sync")
    for item in _box(client).values():
        assert item["guess"]["source"] == "transfer" and item["guess"]["unclear"] is None
