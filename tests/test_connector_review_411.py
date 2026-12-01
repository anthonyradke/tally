"""4.11.1: fixes from the security review of the connector's fix route. Undo is all or nothing and restores only
into the very same category (id, name and type), a plan hash is good for one use (also after an Undo), bank text
and typed names lose invisible blanks and stray variation selectors, the asked entry is flagged when it already
has the new value, a real fix runs in one write transaction, and a fix stops at 50 entries. All data is made up."""
from __future__ import annotations
import sqlite3
import pytest
from fastapi import HTTPException
from app import api_connector, api_connector_fix, connector_input, connector_read, db, names
from tests import test_connector as base
from tests.conftest import txn
from tests.test_connector import _entries
from tests import test_connector_fix as fixes
from tests.test_connector_fix import _fix, _saloons

cx, fake, rows, hand = base.cx, base.fake, base.rows, fixes.hand


def _hobbies(client, hand, keys=("m1",)) -> int:
    """A new spending category with some of the shop's entries moved into it in the app."""
    extra = client.post("/api/categories", json={"name": "Hobbies", "type": "Spending"}).json()["id"]
    for k in keys:
        t = _entries(client)[hand[k]]
        assert client.put(f"/api/transactions/{t['id']}", json={**t, "category_id": extra}).status_code == 200
    return extra


def _undo(cx, aid):
    return cx.post("/api/connector/undo", json={"action_id": aid})


# ---------- M1: Undo restores into the same category or not at all ----------

def test_undo_refuses_when_the_old_category_was_deleted_and_its_id_reused(cx, client, hand, world):
    extra = _hobbies(client, hand, ("m1", "m2", "m3"))
    out = _fix(cx, hand["m1"], category="Gas", same_for_all_from_merchant=True).json()
    assert out["count"] == 3
    assert client.delete(f"/api/categories/{extra}").status_code == 204
    new = client.post("/api/categories", json={"name": "Medical", "type": "Spending"}).json()["id"]
    assert new == extra  # SQLite hands the deleted id to the next category
    before = _entries(client)
    u = _undo(cx, out["action_id"])
    assert u.status_code == 409, u.text
    assert _entries(client) == before  # nothing moved into Medical
    assert {before[hand[k]]["category_id"] for k in ("m1", "m2", "m3")} == {world["gas"]}


@pytest.mark.parametrize("kind", ["Money in", "Saving"])
def test_undo_refuses_when_the_old_category_changed_type(cx, client, hand, world, kind):
    extra = _hobbies(client, hand)
    out = _fix(cx, hand["m1"], category="Gas").json()
    assert client.put(f"/api/categories/{extra}", json={"name": "Hobbies", "type": kind}).status_code == 200
    u = _undo(cx, out["action_id"])
    assert u.status_code == 409, u.text
    assert _entries(client)[hand["m1"]]["category_id"] == world["gas"]


def test_undo_refuses_when_the_old_category_was_renamed(cx, client, hand, world):
    extra = _hobbies(client, hand)
    out = _fix(cx, hand["m1"], category="Gas").json()
    assert client.put(f"/api/categories/{extra}", json={"name": "Crafts", "type": "Spending"}).status_code == 200
    assert _undo(cx, out["action_id"]).status_code == 409
    assert _entries(client)[hand["m1"]]["category_id"] == world["gas"]


def test_undo_reports_the_real_count(cx, client, hand, world):
    _hobbies(client, hand, ("m1", "m2", "m3"))
    out = _fix(cx, hand["m1"], category="Gas", same_for_all_from_merchant=True).json()
    u = _undo(cx, out["action_id"])
    assert u.status_code == 200 and u.json()["undone"]["restored"] == 3


def test_strict_revert_is_all_or_nothing(client, hand, world):
    con = db.connect()
    try:
        before = names.apply(con, [hand["m1"], hand["m2"]], "Corner Market", world["gas"], identify=True)["before"]
        assert {x["category_name"] for x in before} == {"Groceries"}
        gone = {**before[0], "id": 999999}  # an entry that isn't there
        with pytest.raises(HTTPException) as e:
            names.revert(con, [before[1], gone], strict=True)
        assert e.value.status_code == 409
        legacy = [{k: x[k] for k in ("id", "what", "category_id")} for x in before]  # saved by 4.11.0
        with pytest.raises(HTTPException) as e:
            names.revert(con, legacy, strict=True)
        assert e.value.status_code == 409 and "before" in e.value.detail["errors"][0]
        now = {r[0]: r[1] for r in con.execute("SELECT id, what FROM transactions WHERE id IN (?,?)",
                                                (hand["m1"], hand["m2"]))}
        assert set(now.values()) == {"Corner Market"}  # nothing written by either refusal
        assert names.revert(con, before, strict=True)["count"] == 2
        assert names.revert(con, legacy)["count"] == 2  # the app's own Undo keeps its old, lenient rule
    finally:
        con.close()


def test_strict_revert_rolls_back_when_a_write_misses(client, hand, world, monkeypatch):
    con = db.connect()
    try:
        before = names.apply(con, [hand["m1"], hand["m2"]], "Corner Market", world["gas"], identify=True)["before"]
        real = con.execute
        seen = []

        class Con:  # the second UPDATE finds no row, as if the entry vanished between the check and the write
            def __getattr__(self, k):
                return getattr(con, k)

            def execute(self, sql, *a):
                cur = real(sql, *a)
                if sql.startswith("UPDATE transactions"):
                    seen.append(1)
                    if len(seen) == 2:
                        return type("C", (), {"rowcount": 0})()
                return cur
        with pytest.raises(HTTPException) as e:
            names.revert(Con(), before, strict=True)
        assert e.value.status_code == 409
        whats = {r[0] for r in con.execute("SELECT what FROM transactions WHERE id IN (?,?)", (hand["m1"], hand["m2"]))}
        assert whats == {"Corner Market"}  # the first write was rolled back
    finally:
        con.close()


def test_answer_undo_is_strict_too(cx, client, rows, world):
    first, second = _saloons(client)
    extra = client.post("/api/categories", json={"name": "Hobbies", "type": "Spending"}).json()["id"]
    for i in (first, second):
        t = _entries(client)[i]
        client.put(f"/api/transactions/{i}", json={**t, "category_id": extra})
    a = cx.post(f"/api/connector/checkin/{rows['saloon']}/answer",
                json={"name": "Golden Canyon Saloon", "category": "Gas", "same_for_all": True})
    assert a.status_code == 200, a.text
    assert client.put(f"/api/categories/{extra}", json={"name": "Hobbies", "type": "Saving"}).status_code == 200
    before = _entries(client)
    assert _undo(cx, a.json()["action_id"]).status_code == 409
    assert _entries(client) == before


# ---------- L1: a plan hash is good for one use ----------

def test_a_fix_cannot_be_replayed_after_its_undo(cx, client, hand):
    plan = _fix(cx, hand["m1"], name="Corner Market", same_for_all_from_merchant=True, dry_run=True).json()
    a = _fix(cx, hand["m1"], name="Corner Market", same_for_all_from_merchant=True, expect_hash=plan["plan_hash"])
    assert a.status_code == 200
    assert _undo(cx, a.json()["action_id"]).status_code == 200
    before = _entries(client)
    again = _fix(cx, hand["m1"], name="Corner Market", same_for_all_from_merchant=True, expect_hash=plan["plan_hash"])
    assert again.status_code == 409 and _entries(client) == before
    fresh = _fix(cx, hand["m1"], name="Corner Market", same_for_all_from_merchant=True, dry_run=True).json()
    assert fresh["plan_hash"] != plan["plan_hash"]  # a new dry run, shown again, can still be applied
    assert _fix(cx, hand["m1"], name="Corner Market", same_for_all_from_merchant=True,
                expect_hash=fresh["plan_hash"]).status_code == 200


def test_a_used_hash_is_refused_even_if_it_matches(cx, client, hand, monkeypatch):
    plan = _fix(cx, hand["m1"], name="Corner Market", dry_run=True).json()
    assert _fix(cx, hand["m1"], name="Corner Market", expect_hash=plan["plan_hash"]).status_code == 200
    con = db.connect()
    try:
        assert api_connector_fix.log.hash_used(con, plan["plan_hash"])
    finally:
        con.close()
    monkeypatch.setattr(api_connector_fix.log, "last_touching", lambda *a, **k: None)  # as if the action aged out
    client.post("/api/names/apply", json={"ids": [hand["m1"]], "what": "Corner Shop"})  # back by hand in the app
    assert _fix(cx, hand["m1"], name="Corner Market", expect_hash=plan["plan_hash"]).status_code == 409


def test_an_answer_cannot_be_replayed_after_its_undo(cx, client, rows):
    url = f"/api/connector/checkin/{rows['saloon']}/answer"
    body = {"name": "Golden Canyon Saloon", "category": "Gas", "same_for_all": True}
    plan = cx.post(url, json={**body, "dry_run": True}).json()
    a = cx.post(url, json={**body, "expect_hash": plan["plan_hash"]})
    assert a.status_code == 200 and _undo(cx, a.json()["action_id"]).status_code == 200
    assert cx.post(url, json={**body, "expect_hash": plan["plan_hash"]}).status_code == 409
    fresh = cx.post(url, json={**body, "dry_run": True}).json()
    assert fresh["plan_hash"] != plan["plan_hash"]
    assert cx.post(url, json={**body, "expect_hash": fresh["plan_hash"]}).status_code == 200


def test_a_swapped_entry_changes_the_hash(cx, client, hand, world):
    plan = _fix(cx, hand["m1"], name="Corner Market", same_for_all_from_merchant=True, dry_run=True).json()
    client.delete(f"/api/transactions/{hand['m3']}")
    client.post("/api/transactions", json=txn(world, what="Corner Shop", date="2026-09-20"))
    r = _fix(cx, hand["m1"], name="Corner Market", same_for_all_from_merchant=True, expect_hash=plan["plan_hash"])
    assert r.status_code == 409


# ---------- L2: invisible text ----------

BLANKS = "⠀ㅤᅟᅠﾠ"


def test_bank_text_drops_selectors_and_blanks():
    s = "SHOP" + "".join(chr(0xFE00 + i) for i in range(16)) + BLANKS + "X" + "\U000E0100" + "Y"
    assert connector_read.bank_text(s) == "SHOP XY"  # a selector is dropped, a blank becomes a space
    assert connector_read.bank_text("I ❤️ NY") == "I ❤️ NY"  # an emoji keeps its style
    assert connector_read.bank_text("⠀ㅤ") is None


@pytest.mark.parametrize("bad", ["Shop️", "Shop\U000E0100", *[f"Sh{c}op" for c in BLANKS]])
def test_names_with_hidden_characters_are_refused(cx, hand, bad):
    r = _fix(cx, hand["m1"], name=bad, dry_run=True)
    assert r.status_code == 422 and "characters" in r.json()["detail"]["errors"][0]


def test_ask_gets_bank_text_cleaned_the_same_way(monkeypatch):
    from app import assistant_tools

    class Bank:
        def execute(self, *a):
            return [{"txn_id": 7, "authorized_date": None, "date": "2026-11-20", "amount": 9.41, "pending": 0,
                     "raw": "SHOP\u2800\u202eX\ufe0fY\U000E0100", "merchant": "I \u2764\ufe0f NY",
                     "counterparty": "\u3164", "pfc_detail": None, "pfc": "FOOD"}]

        def close(self):
            pass
    monkeypatch.setattr(assistant_tools, "bank_ro", lambda: Bank())
    [row] = assistant_tools._bank_rows([7])[7]
    assert row["untrusted_bank_text"] == "SHOP XY"
    assert row["untrusted_merchant"] == "I \u2764\ufe0f NY"
    assert row["untrusted_counterparty"] is None


def test_emoji_names_still_pass():
    assert connector_input.visible("Café ☕️")
    assert connector_input.visible("\U0001f3f3️‍\U0001f308")
    assert not connector_input.visible("a️")


# ---------- L3: the asked entry with the new value already ----------

def test_dry_run_flags_the_asked_entry_by_bank_merchant(cx, client, rows):
    first, second = _saloons(client)
    assert _fix(cx, first, name="Golden Canyon Saloon").status_code == 200
    out = _fix(cx, first, name="Golden Canyon Saloon", same_for_all_from_merchant=True, dry_run=True)
    assert out.status_code == 200, out.text
    j = out.json()
    assert j["entry_already_set"] is True and j["entry_id"] == first
    assert j["entry_ids"] == [second] and j["count"] == 1
    applied = _fix(cx, first, name="Golden Canyon Saloon", same_for_all_from_merchant=True,
                   expect_hash=j["plan_hash"])
    assert applied.status_code == 200 and applied.json()["count"] == 1


# ---------- race: one write transaction ----------

def test_a_real_fix_holds_the_write_lock_from_its_checks(cx, client, hand, monkeypatch):
    real = api_connector_fix._plan
    seen = {}

    def plan(con, *a):
        seen["tx"] = con.in_transaction
        other = sqlite3.connect(con.execute("PRAGMA database_list").fetchone()[2], timeout=0)
        try:
            other.execute("BEGIN IMMEDIATE")
            seen["locked"] = False
            other.rollback()
        except sqlite3.OperationalError:
            seen["locked"] = True
        finally:
            other.close()
        return real(con, *a)
    monkeypatch.setattr(api_connector_fix, "_plan", plan)
    assert _fix(cx, hand["m1"], name="Corner Market").status_code == 200
    assert seen == {"tx": True, "locked": True}
    seen.clear()
    assert _fix(cx, hand["m1"], name="Corner Mart", dry_run=True).status_code == 200
    assert seen["locked"] is False  # a dry run takes no lock


def test_a_refused_fix_leaves_no_transaction_open(cx, client, hand):
    assert _fix(cx, hand["move"], name="X").status_code == 422
    assert _fix(cx, hand["m1"], name="Corner Market").status_code == 200  # the ledger isn't stuck


# ---------- hardening ----------

def test_fix_cap_is_50_and_answers_keep_200():
    assert api_connector_fix.FIX_MAX == 50 and api_connector.SAME_MAX == 200
