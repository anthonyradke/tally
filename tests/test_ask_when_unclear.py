"""Tally files a bank row by itself only when it's obvious, and asks otherwise (4.13.0): text that names no shop or
person is never named after an earlier row, a payment app's money is never taken for a transfer between your own
accounts, a pair that only matches by size is asked about, and Cleanup leaves what you set yourself alone. All data
is made up; nothing reaches Plaid."""
from __future__ import annotations
from datetime import date
import pytest
from app import bank, bank_moves, db, plaid, provenance
from app.bank_names import keys
from app.bank_nameless import nameless, neutral, sender
from tests.conftest import freeze
from tests.test_bank import FakePlaid
from tests.test_setup import prow


def r(raw, merchant=None, amount=500, counterparty=None, entity=None, rid=1, account=1):
    return {"id": rid, "raw": raw, "merchant": merchant, "amount": amount, "counterparty": counterparty,
            "entity": entity, "account_id": account, "pfc": None, "pfc_detail": None, "pfc_conf": None}


# ---------- which text names nobody ----------

@pytest.mark.parametrize("raw, merchant, kind", [
    ("AplPay STORE LAKEVIEW CO", None, "wallet"),
    ("AplPay STORE NORTH FIELD CO", None, "wallet"),
    ("DEPOSIT ID NUMBER 41177", None, "deposit"),
    ("REMOTE ONLINE DEPOSIT # 2", None, "deposit"),
    ("CHECK 1042", None, "deposit"),
    ("WITHDRAWAL 11/02", None, "deposit"),
    ("REAL TIME PAYMENT CREDIT RECD FROM ABA/CONTR BNK-0001 FROM: BNF-Trustly, Inc REF: Zx81 INFO: x", None,
     "processor"),
    ("Trustly, Inc", None, "processor"),
    ("VENMO PAYMENT 7700123 WEB ID: 1100", None, "p2p"),
    ("PAYPAL TRANSFER PPD ID: PAYPALSD11", None, "p2p"),
    ("AplPay ZEPHYR BAKERY LAKEVIEW CO", None, None),
    ("AplPay STORE LAKEVIEW CO", "Zephyr Bakery", None),  # Plaid knows the shop
    ("Zelle payment from PAT LEE 4400123", None, None),  # a person is a name
    ("REAL TIME PAYMENT CREDIT RECD FROM ABA/CONTR BNK-0001 FROM: Quill/Quill Credit via Trustly REF: a1", None,
     None),
    ("Online Transfer to CHK ...0000 transaction#: 1", None, None),
    ("PAYPAL INST XFER SPOTIFY WEB ID: PAYPALSI77", None, None),
    ("KING SOOPERS #12 BOULDER CO", "King Soopers", None),
])
def test_nameless_kinds(raw, merchant, kind):
    assert nameless(r(raw, merchant)) == kind


def test_nameless_rows_teach_nothing_and_get_a_neutral_name():
    assert keys(r("AplPay STORE LAKEVIEW CO")) == [] == keys(r("DEPOSIT ID NUMBER 41177"))
    assert neutral(r("AplPay STORE LAKEVIEW CO"), "wallet") == "Apple Pay purchase"
    assert neutral(r("DEPOSIT ID NUMBER 41177", amount=-70000), "deposit") == "Deposit"
    assert neutral(r("CHECK 1042"), "deposit") == "Check"
    raw = "REAL TIME PAYMENT CREDIT RECD FROM ABA/CONTR BNK-0001 FROM: BNF-Trustly, Inc REF: Zx81"
    assert neutral(r(raw), "processor") == "Trustly payment"


def test_a_real_time_payment_is_known_by_its_sender():
    quill = "REAL TIME PAYMENT CREDIT RECD FROM ABA/CONTR BNK-0001 FROM: Quill/Quill Credit via Trustly REF: a1 INFO: x"
    dice = "REAL TIME PAYMENT CREDIT RECD FROM ABA/CONTR BNK-0001 FROM: BNF-Dicehouse Credit via Nuvei US REF: b2"
    assert sender(quill) == "Quill" and sender(dice) == "Dicehouse"
    assert keys(r(quill)) == ["s:QUILL"] and keys(r(dice)) == ["s:DICEHOUSE"]  # never "REAL TIME PAYMENT CREDIT"


# ---------- in the check-in ----------

@pytest.fixture
def fake(monkeypatch, tmp_path):
    f = FakePlaid()
    f.accounts.append({"account_id": "acc-sav", "name": "Savings", "mask": "3333", "type": "depository",
                       "subtype": "savings", "balances": {"current": 5000.0, "available": 5000.0}})
    monkeypatch.setenv("PLAID_CLIENT_ID", "id")
    monkeypatch.setenv("PLAID_SECRET", "secret")
    monkeypatch.setenv("PLAID_ENV", "sandbox")
    monkeypatch.setenv("TALLY_BANK_DB", str(tmp_path / "bank.db"))
    monkeypatch.setattr(plaid, "call", f)
    return f


def _connect(client, world, auto=True):
    client.post("/api/bank/sandbox/connect")
    ids = {a["name"]: a["id"] for a in client.get("/api/bank").json()["items"][0]["accounts"]}
    for name, acct in (("Checking", "chk"), ("Card", "card"), ("Savings", "sav")):
        client.put(f"/api/bank/accounts/{ids[name]}", json={"tally_account_id": world[acct]})
    if auto:
        con = db.connect()
        db.set_setting(con, "bank_auto", "1")
        con.commit()
        con.close()


def _box(client) -> dict:
    return {b["raw"]: b for b in client.get("/api/bank/inbox").json()}


def _answer(client, raw, **body):
    row = _box(client)[raw]
    res = client.post(f"/api/bank/inbox/{row['id']}/accept", json=body)
    assert res.status_code == 201, res.text
    return res.json()


def test_an_apple_pay_store_line_is_asked_every_time(client, world, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    _connect(client, world)
    fake.push(added=[prow("a1", "acc-card", 8.50, "2026-09-10", "AplPay STORE LAKEVIEW CO", None,
                          "GENERAL_MERCHANDISE_OTHER_GENERAL_MERCHANDISE", "HIGH")])
    assert client.post("/api/bank/sync").json()["added"] == 0
    g = _box(client)["AplPay STORE LAKEVIEW CO"]["guess"]
    assert g["unclear"]["kind"] == "nameless" and g["what"] == "Apple Pay purchase" and g["suggest"] is None
    assert g["unclear"]["question"] == "Apple Pay purchase · $8.50 — what was it?"
    _answer(client, "AplPay STORE LAKEVIEW CO", what="Zephyr Bakery", category_id=world["food"])
    # The same text again, twice (the second time with sure history it would have been filed by itself before):
    # a different shop each time as far as Tally knows.
    fake.push(added=[prow(f"a{i}", "acc-card", 8.50 + i, f"2026-09-1{i}", "AplPay STORE LAKEVIEW CO", None,
                          "GENERAL_MERCHANDISE_OTHER_GENERAL_MERCHANDISE", "HIGH") for i in (2, 3)])
    assert client.post("/api/bank/sync").json()["added"] == 0
    _answer(client, "AplPay STORE LAKEVIEW CO", what="Zephyr Bakery", category_id=world["food"])
    box = client.get("/api/bank/inbox").json()
    assert len(box) == 1 and box[0]["guess"]["what"] == "Apple Pay purchase"
    assert box[0]["guess"]["unclear"]["kind"] == "nameless" and box[0]["same"] is None
    assert client.post("/api/bank/inbox/accept-sure").json() == []


def test_a_bare_deposit_never_borrows_an_earlier_name(client, world, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    _connect(client, world)
    fake.push(added=[prow("d1", "acc-chk", -700.0, "2026-09-02", "DEPOSIT ID NUMBER 1001", None,
                          "TRANSFER_IN_OTHER_TRANSFER_IN", "LOW")])
    client.post("/api/bank/sync")
    _answer(client, "DEPOSIT ID NUMBER 1001", what="Bike sale", category_id=world["interest"])
    fake.push(added=[prow(f"d{i}", "acc-chk", -700.0, f"2026-09-0{i + 2}", f"DEPOSIT ID NUMBER {i}00{i}", None,
                          "TRANSFER_IN_OTHER_TRANSFER_IN", "LOW") for i in (2, 3)])
    assert client.post("/api/bank/sync").json()["added"] == 0
    for b in client.get("/api/bank/inbox").json():
        assert b["guess"]["what"] == "Deposit" and b["guess"]["unclear"]["kind"] == "nameless"


def test_processor_only_payouts_ask_and_named_senders_learn(client, world, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    _connect(client, world)
    head = "REAL TIME PAYMENT CREDIT RECD FROM ABA/CONTR BNK-0001 FROM: "
    fake.push(added=[prow(f"q{i}", "acc-chk", -20.0 - i, f"2026-09-0{i}", f"{head}Quill/Quill Credit via Trustly REF: {i}",
                          None, "TRANSFER_IN_OTHER_TRANSFER_IN", "LOW") for i in (1, 2)])
    client.post("/api/bank/sync")
    for b in client.get("/api/bank/inbox").json():
        assert b["guess"]["what"] == "Quill"
        _answer(client, b["raw"], what="Quill", category_id=world["interest"])
    fake.push(added=[prow("q3", "acc-chk", -25.0, "2026-09-05", f"{head}Quill/Quill Credit via Trustly REF: 3", None,
                          "TRANSFER_IN_OTHER_TRANSFER_IN", "LOW"),
                     prow("t1", "acc-chk", -30.0, "2026-09-06", f"{head}BNF-Trustly, Inc REF: 9", None,
                          "TRANSFER_IN_OTHER_TRANSFER_IN", "LOW")])
    assert client.post("/api/bank/sync").json()["added"] == 1  # Quill, filed the same way twice before
    box = _box(client)
    assert list(box) == [f"{head}BNF-Trustly, Inc REF: 9"]
    trustly = box[f"{head}BNF-Trustly, Inc REF: 9"]["guess"]
    assert trustly["what"] == "Trustly payment" and trustly["unclear"]["kind"] == "nameless"


def test_money_from_a_person_is_never_taken_for_a_transfer(client, world, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    _connect(client, world)
    fake.push(added=[prow("z", "acc-chk", -100.0, "2026-09-11", "Zelle payment from PAT LEE 4400123", None,
                          "TRANSFER_IN_TRANSFER_IN_FROM_APPS", "HIGH"),
                     prow("s", "acc-sav", 100.0, "2026-09-11", "Online Transfer to CHK ...1111 transaction#: 7", None,
                          "TRANSFER_OUT_ACCOUNT_TRANSFER", "HIGH")])
    assert client.post("/api/bank/sync").json()["added"] == 0
    z = _box(client)["Zelle payment from PAT LEE 4400123"]["guess"]
    assert z["source"] != "transfer" and z["pair_id"] is None
    assert z["unclear"]["kind"] == "rail"
    assert z["unclear"]["question"] == ("Zelle from Pat Lee · +$100.00 — was this a transfer from Savings, or money "
                                        "from someone?")


def test_a_person_s_money_doesnt_match_a_transfer_entry_either(client, world, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    _connect(client, world)
    move = client.post("/api/transactions", json={"date": "2026-09-11", "what": "To checking", "category_id": world["move"],
                                                  "from_id": world["sav"], "to_id": world["chk"], "amount": 100}).json()
    fake.push(added=[prow("z", "acc-chk", -100.0, "2026-09-11", "Zelle payment from PAT LEE 4400123", None,
                          "TRANSFER_IN_TRANSFER_IN_FROM_APPS", "HIGH")])
    client.post("/api/bank/sync")
    assert "Zelle payment from PAT LEE 4400123" in _box(client)
    b = bank.connect()
    assert b.execute("SELECT COUNT(*) FROM txns WHERE txn_id=?", (move["id"],)).fetchone()[0] == 0


def test_an_obvious_transfer_is_still_filed_by_itself(client, world, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    _connect(client, world)
    fake.push(added=[prow("o", "acc-chk", 300.0, "2026-09-15", "Online Transfer to SAV ...3333 transaction#: 1", None,
                          "TRANSFER_OUT_SAVINGS", "HIGH"),
                     prow("i", "acc-sav", -300.0, "2026-09-15", "Online Transfer from CHK ...1111 transaction#: 1", None,
                          "TRANSFER_IN_ACCOUNT_TRANSFER", "HIGH")])
    assert client.post("/api/bank/sync").json()["added"] == 1
    assert client.get("/api/bank/inbox").json() == []


def test_a_pair_that_only_matches_by_size_is_asked(client, world, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    _connect(client, world)
    fake.push(added=[prow("o", "acc-chk", 300.0, "2026-09-15", "Online Transfer to SAV ...3333 transaction#: 1", None,
                          "TRANSFER_OUT_SAVINGS", "HIGH"),
                     prow("i", "acc-sav", -300.0, "2026-09-16", "DEPOSIT ID NUMBER 5555", None,
                          "TRANSFER_IN_OTHER_TRANSFER_IN", "LOW")])
    assert client.post("/api/bank/sync").json()["added"] == 0
    box = _box(client)
    dep = box["DEPOSIT ID NUMBER 5555"]["guess"]
    assert dep["source"] == "transfer" and dep["confidence"] == "guess" and dep["unclear"]["kind"] == "move"
    assert dep["unclear"]["question"] == "Deposit · +$300.00 — was this a transfer from Checking, or money from someone?"
    out = box["Online Transfer to SAV ...3333 transaction#: 1"]["guess"]
    assert out["unclear"]["question"].endswith("was this a transfer to Savings, or a payment to someone?")
    # Answering it as the transfer still takes both rows as one entry.
    _answer(client, "DEPOSIT ID NUMBER 5555")
    assert client.get("/api/bank/inbox").json() == []


def test_text_your_history_always_files_as_the_move_counts_as_saying_so():
    a = r("CROSS RIVER BANK", amount=200, rid=1, account=1)
    b = r("TRANSFER", amount=-200, rid=2, account=2)
    assert not bank_moves.obvious(a, b)
    assert bank_moves.obvious(a, b, taught={1})
    assert bank_moves.obvious(r("JPMorgan Chase", counterparty="Chase Bank", account=1),
                              r("Online Transfer to SAV", rid=2, account=2), {2: "Chase", 1: "SoFi"})
    assert not bank_moves.obvious(r("Zelle payment from PAT LEE"), r("Online Transfer to CHK", rid=2), taught={1, 2})


# ---------- who set each entry, and Cleanup ----------

def _sources():
    con = db.connect()
    try:
        return provenance.sources(con, bank.connect())
    finally:
        con.close()


def test_provenance_of_each_way_an_entry_is_made(client, world, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    _connect(client, world)
    fake.push(added=[prow(f"k{i}", "acc-card", 4.0 + i, f"2026-09-0{i}", "KING SOOPERS #12 BOULDER CO", "King Soopers",
                          "FOOD_AND_DRINK_GROCERIES", "VERY_HIGH") for i in (1, 2, 3)]
              + [prow("x", "acc-card", 9.0, "2026-09-08", "ZEPHYR BAKERY 0412", "Zephyr Bakery",
                      "FOOD_AND_DRINK_GROCERIES", "LOW"),
                 prow("y", "acc-card", 11.0, "2026-09-09", "QUILL BOOKS 77", "Quill Books")])
    client.post("/api/bank/sync")
    auto = [x[0] for x in bank.connect().execute("SELECT txn_id FROM txns WHERE how='auto'")]
    assert auto and all(_sources()[x] == "auto" for x in auto)
    kept = _answer(client, "ZEPHYR BAKERY 0412")  # Tally's guess, added as it was
    assert _sources()[kept["id"]] == "accepted"
    mine = _answer(client, "QUILL BOOKS 77", what="Quill", category_id=world["food"])
    assert _sources()[mine["id"]] == "owner"
    typed = client.post("/api/transactions", json={"date": "2026-09-10", "what": "Market", "category_id": world["food"],
                                                   "from_id": world["card"], "amount": 3}).json()
    assert _sources()[typed["id"]] == "owner"
    first = auto[0]
    client.post("/api/names/apply", json={"ids": [first], "what": "King Soopers Market"})
    assert _sources()[first] == "owner"  # never goes back to Tally's
    # Entries from before provenance was kept: a row Tally added by itself is Tally's; the rest are yours.
    con = db.connect()
    con.execute("DELETE FROM entry_source")
    con.commit()
    con.close()
    assert _sources()[auto[1]] == "auto" and _sources()[typed["id"]] == "owner"


def test_cleanup_leaves_what_you_set_yourself(client, world):
    post = lambda what: client.post("/api/transactions", json={"date": "2026-09-10", "what": what, "amount": 4,
                                                                "category_id": world["food"],
                                                                "from_id": world["card"]}).json()["id"]
    mine = post("Skyline Cafe, LLC")
    tallys = [post("Skyline Cafe"), post("Skyline Cafe"), post("skyline cafe")]
    con = db.connect()
    con.execute("UPDATE entry_source SET source='auto' WHERE txn_id != ?", (mine,))
    con.commit()
    con.close()
    got = client.get("/api/names/cleanup").json()
    assert len(got) == 1 and got[0]["title"] == "Skyline Cafe"
    assert got[0]["ids"] == [tallys[2]] and got[0]["kept"] == 1 and mine not in got[0]["ids"]
    assert got[0]["detail"].endswith("Leaves 1 you set yourself as it is.")
    client.post("/api/names/apply", json={"ids": got[0]["ids"], **got[0]["fix"]})
    # What's left is only yours: nothing to suggest.
    assert client.get("/api/names/cleanup").json() == []
