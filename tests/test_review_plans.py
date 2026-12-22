"""Synthetic previews, drift and Undo across Ask, Cleanup and merchant rules."""
from contextlib import closing

import pytest
from fastapi import HTTPException

from app import bank, db, rules
from tests import test_assistant_checkin as checkin
from tests.conftest import txn
from tests.test_names import _add, _as_tallys, _one
from tests.test_rules_and_batch import post

fake, rows, plain = checkin.fake, checkin.rows, checkin.plain
APPLY = "/api/assistant/apply"
UNDO = "/api/assistant/undo"
NAMES = "/api/names/apply"


def _ask(client, kind, **options):
    return checkin._card(client, checkin._propose(kind=kind, **options))


def test_proposed_and_applied_names_refuse_stale_entries(client, world):
    ids = [_add(client, world)["id"] for _ in range(2)]
    card = _ask(client, "edit_entries", ids=ids, what="Corner")
    post(client, APPLY, **card)
    assert client.put(f"/api/transactions/{ids[1]}", json=txn(world, what="Custom", category_id=world["gas"])).is_success
    assert client.post(UNDO, json=card).status_code == 409
    assert [_one(client, i)["what"] for i in ids] == ["Corner", "Custom"]
    assert _one(client, ids[1])["category_id"] == world["gas"]


def test_ask_rechecks_before_rename(client, world):
    tid = _add(client, world)["id"]
    card = _ask(client, "edit_entries", ids=[tid], what="Corner")
    client.put(f"/api/transactions/{tid}", json=txn(world, note="new note"))
    assert client.post(APPLY, json=card).status_code == 409
    assert _one(client, tid)["what"] == "Market"


def test_undo_does_not_delete_edited_addition(client, world):
    card = _ask(client, "add_entry", entry=dict(date="2026-09-10", what="Market", category="Groceries",
                                                 amount=12.34, **{"from": "Card"}))
    tid = post(client, APPLY, **card)["before"]["id"]
    assert client.put(f"/api/transactions/{tid}", json=txn(world, note="changed")).is_success
    assert client.post(UNDO, json=card).status_code == 409
    assert _one(client, tid)["note"] == "changed"


@pytest.mark.parametrize("new_match", [True, False])
def test_ask_same_checks_members_and_values(client, rows, world, new_match):
    card = _ask(client, "answer_row", row_id=rows["saloon"], what="Golden Canyon", category="Groceries",
                same_for_all=True)
    if new_match:
        _add(client, world, what="Goldencanyonsaloon")
    else:
        with closing(db.connect()) as con:
            con.execute("UPDATE transactions SET amount=amount+1")
            con.commit()
    assert client.post(APPLY, json=card).status_code == 409
    assert rows["saloon"] in checkin._waiting(client)
    assert all(t["what"] != "Golden Canyon" for t in client.get("/api/transactions").json()["items"])


def test_ask_checkin_card_and_bank_decision_roll_back_together(client, rows, monkeypatch):
    card = _ask(client, "answer_row", row_id=rows["saloon"], what="Golden Canyon", same_for_all=True)
    mark = checkin.store._mark

    def conflict(*args):
        raise HTTPException(409)

    monkeypatch.setattr(checkin.store, "_mark", conflict)
    assert client.post(APPLY, json=card).status_code == 409
    assert rows["saloon"] in checkin._waiting(client)
    assert {t["what"] for t in client.get("/api/transactions").json()["items"]} == {"Goldencanyonsaloon"}
    monkeypatch.setattr(checkin.store, "_mark", mark)
    assert post(client, APPLY, **card)["count"] == 3
    monkeypatch.setattr(checkin.store, "_mark", conflict)
    assert client.post(UNDO, json=card).status_code == 409
    assert rows["saloon"] not in checkin._waiting(client)
    assert len(client.get("/api/transactions").json()["items"]) == 3
    monkeypatch.setattr(checkin.store, "_mark", mark)
    assert post(client, UNDO, **card)["count"] == 3


def test_ask_partial_outcome_persists(client, plain):
    with closing(bank.connect()) as b:
        b.execute("INSERT INTO txns(plaid_id,account_id,date,amount,raw,merchant,pending) "
                  "SELECT 'twin',account_id,date,amount+123,raw,merchant,0 FROM txns WHERE id=?", (plain,))
        twin = b.execute("SELECT id FROM txns WHERE plaid_id='twin'").fetchone()[0]
        b.commit()
    card = _ask(client, "add_as_guessed", row_ids=[plain, twin])
    with closing(bank.connect()) as b:
        bank.decide(b, twin, None, "ignored")
        b.commit()
    result = post(client, APPLY, **card)
    assert result["count"] == 1
    conv = client.get("/api/assistant/conversations/" + card["conversation_id"]).json()
    stored = conv["messages"][0]["proposals"][0]
    assert stored == result["proposal"]
    assert (stored["count"], stored["proposed_count"], stored["skipped"], stored["skipped_ids"]) == (1, 2, 1, [twin])
    assert post(client, UNDO, **card)["count"] == 1
    assert plain in checkin._waiting(client) and twin not in checkin._waiting(client)


def test_cleanup_ownership_undo_and_stale_apply(client, world):
    tid = _add(client, world, what="Www.goldencanyon.com")["id"]
    _as_tallys()
    [s] = client.get("/api/cleanup").json()
    plan = dict(ids=s["ids"], suggestion_id=s["id"], plan_hash=s["plan_hash"], **s["fix"])
    out = post(client, NAMES, **plan)
    assert post(client, NAMES, action="revert", rows=out["before"])["count"] == 1
    assert client.get("/api/cleanup").json() == [s]
    assert client.put(f"/api/transactions/{tid}", json=txn(world, what="Custom")).is_success
    assert client.post(NAMES, json=plan).status_code == 409
    assert _one(client, tid)["what"] == "Custom"


def test_backfill_checks_rule_and_row_versions_and_restores_absent_source(client, world):
    ids = [_add(client, world)["id"] for _ in range(6)]
    with closing(db.connect()) as con:
        con.execute("DELETE FROM entry_source")
        con.commit()
    rule = post(client, "/api/rules", match_type="contains", pattern="Market", what="Corner")
    path = f"/api/rules/{rule['id']}"
    plan = post(client, path + "/preview", include_manual=True)
    assert len(plan["samples"]) == len(ids) and all(r["new_what"] == "Corner" for r in plan["samples"])
    assert client.put(path, json={"what": "Dinner"}).is_success
    assert client.post(path + "/backfill", json=dict(plan, include_manual=True)).status_code == 409
    plan = post(client, path + "/preview", include_manual=True)
    assert client.put(f"/api/transactions/{ids[0]}", json=txn(world, note="changed")).is_success
    assert client.post(path + "/backfill", json=dict(plan, include_manual=True)).status_code == 409
    plan = post(client, path + "/preview", include_manual=True)
    out = post(client, path + "/backfill", include_manual=True, **plan)
    post(client, NAMES, action="revert", rows=out["before"])
    with closing(db.connect()) as con:
        assert [r[0] for r in con.execute("SELECT txn_id FROM entry_source")] == [ids[0]]


def test_rule_undo_restores_previous_or_refuses_drift(world):
    with closing(db.connect()) as con:
        data = dict(match_type="contains", pattern="Market", what="Corner", auto_file=False)
        rid = rules.save(con, data)["id"]
        prior = rules.snapshot(con)
        rules.save(con, dict(data, what="New", auto_file=True))
        change = rules.change(con, prior, rid)
        rules.restore(con, change)
        assert rules.snapshot(con) == prior
        rules.save(con, dict(data, what="Custom"))
        with pytest.raises(HTTPException) as exc:
            rules.restore(con, change)
        assert exc.value.status_code == 409 and rules.get(con, rid)["what"] == "Custom"


def test_bulk_names_processes_all_rows_and_refuses_stale_undo(client, world):
    with closing(db.connect()) as con:
        con.executemany("INSERT INTO transactions(date, what, category_id, from_account_id, amount) "
                        "VALUES('2026-09-10','Market',?,?,100)", [(world["food"], world["card"])] * 5001)
        con.commit()
        ids = [r[0] for r in con.execute("SELECT id FROM transactions")]
    result = post(client, NAMES, ids=ids, what="Shop")
    assert result["count"] == 5001 and _one(client, ids[-1])["what"] == "Shop"
    assert client.put(f"/api/transactions/{ids[-1]}", json=txn(world, what="Custom")).is_success
    assert client.post(NAMES, json=dict(action="revert", rows=result["before"])).status_code == 409
    assert _one(client, ids[0])["what"] == "Shop"
