"""4.11.0: POST /api/connector/entries/{id}/fix (app/api_connector_fix.py): a filed entry's name and/or category,
and with same_for_all_from_merchant the merchant's other entries, through names.same/names.apply; dry run and
expect_hash; Undo through /api/connector/undo; the direction rule, refusals and limits; and the bank's raw text in
search results. All data is made up."""
from __future__ import annotations
import logging
from datetime import datetime, timezone
import pytest
from fastapi.testclient import TestClient
from app import connector_read, db
from tests import test_connector as base
from tests.conftest import txn
from tests.test_connector import CT, H, _entries

cx, fake, rows = base.cx, base.fake, base.rows  # the connector tests' fixtures


def _actions() -> int:
    con = db.connect()
    try:
        return con.execute("SELECT COUNT(*) FROM connector_actions").fetchone()[0]
    finally:
        con.close()


def _fill(kind: str, n: int) -> None:
    con = db.connect()
    now = datetime.now(timezone.utc).isoformat(timespec="seconds")
    con.executemany("INSERT INTO connector_actions(id, kind, created_at, state) VALUES(?,?,?,?)",
                    [(f"act_{i:016x}", kind, now, "{}") for i in range(n)])
    con.commit()
    con.close()


def _saloons(client) -> list[int]:
    return sorted(t["id"] for t in _entries(client).values() if t["what"] == "Goldencanyonsaloon")


def _fix(cx, eid, **body):
    return cx.post(f"/api/connector/entries/{eid}/fix", json=body)


@pytest.fixture
def hand(client, world):
    """Entries typed by hand (no bank sync): three from one shop, a paycheck, a transfer, a saving and a loan."""
    def add(**kw):
        return client.post("/api/transactions", json=txn(world, **kw)).json()["id"]
    return {"m1": add(what="Corner Shop"), "m2": add(what="Corner Shop", date="2026-09-11"),
            "m3": add(what="Corner Shop", date="2026-09-12"), "pay": add(kind="in"), "move": add(kind="move"),
            "save": add(kind="save"), "loan": add(kind="loan")}


# ---------- the fix and its dry run ----------

def test_dry_run_lists_every_entry_with_its_bank_text_and_writes_nothing(cx, client, rows):
    first, second = _saloons(client)
    before = _entries(client)
    r = _fix(cx, first, name="Golden Canyon Saloon", category="Gas", same_for_all_from_merchant=True, dry_run=True)
    assert r.status_code == 200, r.text
    out = r.json()
    assert out["dry_run"] is True and out["entry_id"] == first and out["entry_ids"] == [first, second]
    assert out["count"] == 2 and out["category"] == "Gas" and out["untrusted_name"] == "Golden Canyon Saloon"
    assert out["skipped_split"] == 0 and len(out["plan_hash"]) == 64
    e = {x["entry_id"]: x for x in out["entries"]}
    assert e[first]["before"] == {"untrusted_name": "Goldencanyonsaloon", "category": "Groceries"}
    assert e[first]["after"] == {"untrusted_name": "Golden Canyon Saloon", "category": "Gas"}
    assert e[first]["untrusted_bank_text"] == "GOLDENCANYONSALOON 01"
    assert e[second]["untrusted_bank_text"] == "GOLDENCANYONSALOON 02"
    assert _entries(client) == before and _actions() == 0
    again = _fix(cx, first, name="Golden Canyon Saloon", category="Gas", same_for_all_from_merchant=True,
                 dry_run=True).json()
    assert again["plan_hash"] == out["plan_hash"]
    alone = _fix(cx, first, name="Golden Canyon Saloon", category="Gas", dry_run=True).json()
    assert alone["entry_ids"] == [first] and alone["plan_hash"] != out["plan_hash"]


def test_fix_renames_and_moves_the_merchant_and_nothing_else(cx, client, rows, world):
    first, second = _saloons(client)
    before = _entries(client)
    plan = _fix(cx, first, name="Golden Canyon Saloon", category="Gas", same_for_all_from_merchant=True,
                dry_run=True).json()
    r = _fix(cx, first, name="Golden Canyon Saloon", category="Gas", same_for_all_from_merchant=True,
             expect_hash=plan["plan_hash"])
    assert r.status_code == 200, r.text
    out = r.json()
    assert out["action_id"].startswith("act_") and out["entry_id"] == first and out["count"] == 2
    assert [x["entry_id"] for x in out["changed"]] == [first, second]
    assert out["changed"][0]["change"] == "fixed"
    assert out["changed"][0]["after"] == {"untrusted_name": "Golden Canyon Saloon", "category": "Gas"}
    now = _entries(client)
    gas = world["gas"]
    for i in (first, second):
        assert now[i]["what"] == "Golden Canyon Saloon" and now[i]["category_id"] == gas
        for k in ("date", "amount", "from_id", "to_id", "note", "tags", "split_group"):
            assert now[i][k] == before[i][k]
    assert {k: v for k, v in now.items() if k not in (first, second)} == \
        {k: v for k, v in before.items() if k not in (first, second)}
    # The bank row waiting in the check-in is untouched.
    assert rows["saloon"] in {x["row_id"] for x in cx.get("/api/connector/checkin").json()["rows"]}


def test_name_only_and_category_only(cx, client, hand, world):
    r = _fix(cx, hand["m1"], name="Corner Market")
    assert r.status_code == 200 and r.json()["count"] == 1
    e = _entries(client)
    assert e[hand["m1"]]["what"] == "Corner Market" and e[hand["m1"]]["category_id"] == world["food"]
    assert e[hand["m2"]]["what"] == "Corner Shop"
    r = _fix(cx, hand["m2"], category="gas", same_for_all_from_merchant=True)  # any case, as answers take it
    assert r.status_code == 200 and r.json()["count"] == 2  # same name in the same category: m2 and m3
    e = _entries(client)
    assert e[hand["m2"]]["category_id"] == e[hand["m3"]]["category_id"] == world["gas"]
    assert e[hand["m2"]]["what"] == "Corner Shop"


def test_money_in_can_be_renamed_and_moved_within_money_in(cx, client, hand, world):
    r = _fix(cx, hand["pay"], name="Salary", category="Other Income")
    assert r.status_code == 200, r.text
    e = _entries(client)[hand["pay"]]
    assert e["what"] == "Salary" and e["category_id"] == world["interest"]


def test_category_by_id_but_never_a_hidden_one(cx, client, hand, world):
    assert _fix(cx, hand["m1"], category=world["gas"]).status_code == 200
    client.put(f"/api/categories/{world['food']}", json={"active": False})
    r = _fix(cx, hand["m2"], category="Groceries")
    assert r.status_code == 422 and _entries(client)[hand["m2"]]["category_id"] == world["food"]
    assert _fix(cx, hand["m2"], category="Groc").status_code == 422  # never a partial match


# ---------- the direction rule and refusals ----------

@pytest.mark.parametrize("cat", ["Paycheck", "Transfer", "Roth IRA", "Loan payment"])
def test_spending_stays_spending(cx, client, hand, cat):
    before = _entries(client)
    r = _fix(cx, hand["m1"], category=cat)
    assert r.status_code == 422 and "doesn't fit" in r.json()["detail"]["errors"][0]
    assert _entries(client) == before and _actions() == 0


def test_money_in_stays_money_in(cx, client, hand):
    assert _fix(cx, hand["pay"], category="Groceries").status_code == 422


@pytest.mark.parametrize("which", ["move", "save", "loan"])
def test_transfers_saving_and_loans_are_left_to_the_app(cx, client, hand, which):
    before = _entries(client)
    for body in ({"name": "Renamed"}, {"category": "Transfer"}, {"name": "X", "dry_run": True}):
        r = _fix(cx, hand[which], **body)
        assert r.status_code == 422 and "in the app" in r.json()["detail"]["errors"][0], body
    assert _entries(client) == before


def test_mixed_types_under_one_merchant_are_refused(cx, client, rows, world, fake):
    """A refund from the saloon filed as Money in: moving the merchant to Gas would flip it into spending."""
    from tests.test_setup import prow
    fake.push(added=[prow("r", "acc-card", -4.0, "2026-09-15", "GOLDENCANYONSALOON 04", "Goldencanyonsaloon")])
    client.post("/api/bank/sync")
    box = {b["raw"]: b for b in client.get("/api/bank/inbox").json()}
    client.post(f"/api/bank/inbox/{box['GOLDENCANYONSALOON 04']['id']}/accept",
                json={"category_id": world["interest"], "what": "Goldencanyonsaloon"})
    first = _saloons(client)[0]
    before = _entries(client)
    r = _fix(cx, first, category="Gas", same_for_all_from_merchant=True)
    assert r.status_code == 422 and "Money in" in r.json()["detail"]["errors"][0]
    assert _entries(client) == before
    out = _fix(cx, first, name="Golden Canyon Saloon", same_for_all_from_merchant=True, dry_run=True).json()
    assert out["count"] == 3  # a name alone may go to the refund too, as the app's "Same for all" does


def test_deleted_unknown_and_odd_ids(cx, client, hand):
    client.delete(f"/api/transactions/{hand['m1']}")
    r = _fix(cx, hand["m1"], name="Back")
    assert r.status_code == 409 and "deleted" in r.json()["detail"]["errors"][0]
    assert _fix(cx, 999999, name="X").status_code == 404
    assert _fix(cx, 0, name="X").status_code == 404
    assert cx.post("/api/connector/entries/abc/fix", json={"name": "X"}).status_code == 422
    assert cx.post(f"/api/connector/entries/{2 ** 63}/fix", json={"name": "X"}).status_code in (404, 422)


def test_split_lines_are_refused_and_left_out(cx, client, hand, world):
    line = lambda cat, amt: {"date": "2026-09-03", "what": "Corner Shop", "category_id": cat, "from_id": world["card"],
                             "to_id": None, "amount": amt}
    split = client.post("/api/transactions/split", json={"lines": [line(world["food"], 20), line(world["gas"], 5)]}).json()
    food_line = [x["id"] for x in split if x["category_id"] == world["food"]][0]
    r = _fix(cx, food_line, name="Shop")
    assert r.status_code == 422 and "split" in r.json()["detail"]["errors"][0]
    out = _fix(cx, hand["m1"], name="Corner Market", same_for_all_from_merchant=True, dry_run=True).json()
    assert food_line not in out["entry_ids"] and out["skipped_split"] == 1
    assert out["entry_ids"] == sorted([hand["m1"], hand["m2"], hand["m3"]])
    assert _fix(cx, hand["m1"], name="Corner Market", same_for_all_from_merchant=True).status_code == 200
    assert _entries(client)[food_line]["what"] == "Corner Shop"


def test_nothing_to_change(cx, client, hand):
    r = _fix(cx, hand["m1"], name="Corner Shop", category="Groceries")
    assert r.status_code == 422 and "Nothing would change" in r.json()["detail"]["errors"][0]


def test_at_most_50_entries_checked_before_writing(cx, client, hand, monkeypatch):
    from app import api_connector_fix
    assert api_connector_fix.FIX_MAX == 50
    monkeypatch.setattr(api_connector_fix, "FIX_MAX", 2)
    before = _entries(client)
    r = _fix(cx, hand["m1"], name="Corner Market", same_for_all_from_merchant=True)
    assert r.status_code == 422 and "stops at 2" in r.json()["detail"]["errors"][0]
    assert _entries(client) == before and _actions() == 0
    assert _fix(cx, hand["m1"], name="Corner Market").status_code == 200  # one is fine


def test_the_from_to_rules_still_apply(cx, client, hand, world, monkeypatch):
    """names.check's validation runs on every row: an entry that can't take the category is refused whole."""
    from app import api_connector_fix, names
    calls = []
    real = names.check
    monkeypatch.setattr(names, "check", lambda *a, **k: calls.append(a[1]) or real(*a, **k))
    assert _fix(cx, hand["m1"], category="Gas", same_for_all_from_merchant=True).status_code == 200
    assert calls and sorted(calls[0]) == sorted([hand["m1"], hand["m2"], hand["m3"]])
    assert api_connector_fix.names is names


# ---------- input ----------

@pytest.mark.parametrize("body", [
    {}, {"same_for_all_from_merchant": True}, {"name": ""}, {"name": "   "}, {"name": None, "category": None},
    {"name": "x" * 81}, {"name": "Shop\u202e"}, {"name": "Sh\u200bop"}, {"name": "Shop\x00"}, {"name": "Shop\x7f"},
    {"name": 5}, {"category": True}, {"category": ["Gas"]}, {"category": "Gas\u200b"},
    {"name": "X", "same_for_all_from_merchant": "yes"}, {"name": "X", "dry_run": 1},
    {"name": "X", "expect_hash": "abc"}, {"name": "X", "expect_hash": "G" * 64},
    {"name": "X", "dry_run": True, "expect_hash": "a" * 64}, {"name": "X", "amount": 5}, {"name": "X", "date": "2026-09-01"},
    {"name": "X", "from_id": 1}, {"name": "X", "same_for_all": True}, {"name": "X", "note": "n"},
])
def test_fix_validation(cx, client, hand, body):
    before = _entries(client)
    assert _fix(cx, hand["m1"], **body).status_code == 422
    assert _entries(client) == before and _actions() == 0


def test_bodies(cx, hand):
    url = f"/api/connector/entries/{hand['m1']}/fix"
    assert cx.post(url, content=b'{"name":"X"}', headers={"Content-Type": "text/plain"}).status_code == 415
    assert cx.post(url, content=b"[1]", headers={"Content-Type": "application/json"}).status_code == 422
    big = b'{"name":"' + b"x" * 9000 + b'"}'
    assert cx.post(url, content=big, headers={"Content-Type": "application/json"}).status_code == 413


def test_name_whitespace_is_collapsed(cx, client, hand):
    assert _fix(cx, hand["m1"], name="  Corner\n\tMarket ").status_code == 200
    assert _entries(client)[hand["m1"]]["what"] == "Corner Market"


# ---------- expect_hash ----------

def test_expect_hash_refuses_when_an_entry_changed(cx, client, hand):
    plan = _fix(cx, hand["m1"], name="Corner Market", same_for_all_from_merchant=True, dry_run=True).json()
    t = _entries(client)[hand["m2"]]
    client.put(f"/api/transactions/{t['id']}", json={**t, "amount": 99})  # edited in the app meanwhile
    before = _entries(client)
    r = _fix(cx, hand["m1"], name="Corner Market", same_for_all_from_merchant=True, expect_hash=plan["plan_hash"])
    assert r.status_code == 409 and "dry run" in r.json()["detail"]["errors"][0]
    assert _entries(client) == before and _actions() == 0


def test_expect_hash_refuses_another_fix_and_a_new_merchant_entry(cx, client, hand, world):
    plan = _fix(cx, hand["m1"], name="Corner Market", same_for_all_from_merchant=True, dry_run=True).json()
    assert _fix(cx, hand["m1"], name="Corner Mart", same_for_all_from_merchant=True,
                expect_hash=plan["plan_hash"]).status_code == 409
    client.post("/api/transactions", json=txn(world, what="Corner Shop", date="2026-09-20"))
    assert _fix(cx, hand["m1"], name="Corner Market", same_for_all_from_merchant=True,
                expect_hash=plan["plan_hash"]).status_code == 409
    assert _actions() == 0


# ---------- undo ----------

def test_undo_puts_names_and_categories_back(cx, client, rows):
    first, second = _saloons(client)
    before = _entries(client)
    out = _fix(cx, first, name="Golden Canyon Saloon", category="Gas", same_for_all_from_merchant=True).json()
    r = cx.post("/api/connector/undo", json={"action_id": out["action_id"]})
    assert r.status_code == 200, r.text
    assert r.json()["undone"] == {"action_id": out["action_id"], "entry_id": first, "entry_removed": False,
                                  "restored": 2, "back_in_checkin": []}
    assert _entries(client) == before
    assert cx.post("/api/connector/undo", json={"action_id": out["action_id"]}).status_code == 409


def test_undo_without_an_id_takes_the_newest_fix(cx, client, hand):
    _fix(cx, hand["m1"], name="Corner Market")
    assert cx.post("/api/connector/undo", json={}).status_code == 200
    assert _entries(client)[hand["m1"]]["what"] == "Corner Shop"
    assert cx.post("/api/connector/undo", json={}).status_code == 404


def test_undo_refuses_when_an_entry_changed_since(cx, client, hand):
    out = _fix(cx, hand["m1"], name="Corner Market", same_for_all_from_merchant=True).json()
    client.post("/api/names/apply", json={"ids": [hand["m3"]], "what": "By hand"})
    before = _entries(client)
    assert cx.post("/api/connector/undo", json={"action_id": out["action_id"]}).status_code == 409
    assert _entries(client) == before
    t = _entries(client)[hand["m1"]]
    out2 = _fix(cx, hand["m1"], name="Corner Mart").json()
    client.put(f"/api/transactions/{t['id']}", json={**_entries(client)[hand["m1"]], "note": "edited"})
    assert cx.post("/api/connector/undo", json={"action_id": out2["action_id"]}).status_code == 409


def test_undo_refuses_when_an_entry_was_deleted_since(cx, client, hand):
    out = _fix(cx, hand["m1"], name="Corner Market", same_for_all_from_merchant=True).json()
    client.delete(f"/api/transactions/{hand['m2']}")
    assert cx.post("/api/connector/undo", json={"action_id": out["action_id"]}).status_code == 409
    assert _entries(client)[hand["m1"]]["what"] == "Corner Market"


def test_undo_of_an_answer_still_works_after_a_fix(cx, client, rows):
    a = cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": "A", "category": "Gas"}).json()
    first = _saloons(client)[0]
    f = _fix(cx, first, name="Saloon").json()
    assert cx.post("/api/connector/undo", json={}).json()["undone"]["action_id"] == f["action_id"]
    assert cx.post("/api/connector/undo", json={}).json()["undone"]["action_id"] == a["action_id"]


# ---------- limits ----------

def test_fixes_share_the_hourly_change_limit(cx, client, rows):
    first, second = _saloons(client)
    _fill("answer", 59)
    assert _fix(cx, first, name="Saloon").status_code == 200  # the 60th change
    assert _fix(cx, second, name="Saloon", dry_run=True).status_code == 200  # a dry run isn't one
    r = _fix(cx, second, name="Saloon")
    assert r.status_code == 429 and r.headers["retry-after"]
    assert cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": "X", "category": "Gas"}).status_code == 429


def test_fixes_count_toward_the_request_limit(cx, hand, monkeypatch):
    from app import connector_log
    monkeypatch.setattr(connector_log, "REQUESTS_PER_HOUR", 2)
    con = db.connect()
    con.execute("DELETE FROM connector_hits")
    con.commit()
    con.close()
    assert _fix(cx, hand["m1"], name="A", dry_run=True).status_code == 200
    assert _fix(cx, hand["m1"], name="A", dry_run=True).status_code == 200
    assert _fix(cx, hand["m1"], name="A").status_code == 429


# ---------- login ----------

def test_only_the_connector_from_loopback(client, hand, monkeypatch):
    from app.main import app
    url = f"/api/connector/entries/{hand['m1']}/fix"
    local = TestClient(app, raise_server_exceptions=False, client=("127.0.0.1", 50000), base_url="http://127.0.0.1:8000")
    monkeypatch.delenv("TALLY_CONNECTOR_TOKEN", raising=False)
    assert local.post(url, json={"name": "X"}, headers=H).status_code == 404  # not configured
    monkeypatch.setenv("TALLY_CONNECTOR_TOKEN", CT)
    monkeypatch.setenv("TALLY_TOKEN", "m" * 40)
    assert local.post(url, json={"name": "X"}).status_code == 401
    assert local.post(url, json={"name": "X"}, headers={"Authorization": "Bearer " + "m" * 40}).status_code == 401
    assert local.post(url, json={"name": "X"}, headers={**H, "Tailscale-User-Login": "x@example.com"}).status_code == 403
    assert local.post(url, json={"name": "X"}, headers={**H, "X-Forwarded-For": "100.64.0.1"}).status_code == 403
    away = TestClient(app, raise_server_exceptions=False, client=("100.64.0.9", 50000), base_url="http://127.0.0.1:8000")
    assert away.post(url, json={"name": "X"}, headers=H).status_code == 403
    off = TestClient(app, raise_server_exceptions=False, client=("127.0.0.1", 50000), base_url="http://tally.example:8000")
    assert off.post(url, json={"name": "X"}, headers=H).status_code == 403
    assert _entries_raw(hand["m1"]) == "Corner Shop"
    assert local.post(url, json={"name": "X"}, headers=H).status_code == 200


def _entries_raw(eid: int) -> str:
    con = db.connect()
    try:
        return con.execute("SELECT what FROM transactions WHERE id=?", (eid,)).fetchone()[0]
    finally:
        con.close()


def test_nothing_from_the_entries_reaches_the_log(cx, client, rows, caplog):
    caplog.set_level(logging.DEBUG)
    first = _saloons(client)[0]
    _fix(cx, first, name="Concert Hall", category="Gas", same_for_all_from_merchant=True, dry_run=True)
    out = _fix(cx, first, name="Concert Hall", category="Gas", same_for_all_from_merchant=True).json()
    cx.post("/api/connector/undo", json={"action_id": out["action_id"]})
    text = caplog.text.upper()
    assert "CONCERT" not in text and "GOLDENCANYON" not in text and "5.0" not in text
    assert out["action_id"] in caplog.text


# ---------- the bank's text ----------

def test_bank_text_is_sanitized_and_capped():
    clean = connector_read.bank_text
    assert clean(None) is None and clean("") is None and clean(" \t\n") is None
    assert clean("AplPay STORE   SPRINGFIELD\tST") == "AplPay STORE SPRINGFIELD ST"
    assert clean("SHOP\u202egnp.exe") == "SHOP gnp.exe"  # bidi override gone
    assert clean("A\u200bB\x00C\x1bD\u2028E\U000e0041F\ue000G") == "A B C D E F G"
    assert clean("Café") == "Café"  # NFC
    assert len(clean("x" * 500)) == 200


def test_search_carries_the_bank_text(cx, client, rows, world, fake):
    from tests.test_setup import prow
    fake.push(added=[prow("w", "acc-card", 9.0, "2026-09-20", "AplPay STORE\u202e   SPRINGFIELD\x07 ST")])
    client.post("/api/bank/sync")
    box = {b["raw"]: b for b in client.get("/api/bank/inbox").json()}
    raw = next(k for k in box if k.startswith("AplPay"))
    client.post(f"/api/bank/inbox/{box[raw]['id']}/accept", json={"category_id": world["food"], "what": "Mystery"})
    hand = client.post("/api/transactions", json=txn(world, what="Typed by hand")).json()["id"]
    out = cx.post("/api/connector/search", json={"limit": 50}).json()["entries"]
    by = {e["entry_id"]: e for e in out}
    texts = {e["untrusted_name"]: e["untrusted_bank_text"] for e in out}
    assert texts["Mystery"] == "AplPay STORE SPRINGFIELD ST"
    assert texts["Goldencanyonsaloon"] in ("GOLDENCANYONSALOON 01", "GOLDENCANYONSALOON 02")
    assert by[hand]["untrusted_bank_text"] is None
    # Search still matches only names, categories and accounts: the bank's text doesn't find an entry.
    assert cx.post("/api/connector/search", json={"text": "aplpay"}).json()["total"] == 0


def test_search_without_bank_sync_has_no_bank_text(cx, client, hand):
    out = cx.post("/api/connector/search", json={}).json()["entries"]
    assert out and all(e["untrusted_bank_text"] is None for e in out)
