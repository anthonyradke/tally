"""Catching up in Ask (app/assistant_checkin.py): the check-in read on read-only connections, answer and "add as
guessed" cards that write nothing until Apply, Apply through the connector's answer code, and Undo. Made-up data."""
# ruff: noqa: F811  (the check-in fixtures come from test_connector)
from __future__ import annotations
import pytest

from app import assistant_mcp as mcp, assistant_store as store, assistant_tools as tools, db
from tests.test_setup import prow
from tests.test_connector import fake, rows  # noqa: F401  (fixtures)


@pytest.fixture
def plain(client, rows, fake, world):
    """A gas station seen twice before under a clear name: Tally's guess needs no question."""
    fake.push(added=[prow(k, "acc-card", v, d, f"SHELL OIL 5730{k}", "Shell", "TRANSPORTATION_GAS", "VERY_HIGH")
                     for k, v, d in (("s1", 30.0, "2026-09-03"), ("s2", 31.0, "2026-09-10"), ("s3", 32.0, "2026-09-20"))])
    client.post("/api/bank/sync")
    box = {b["raw"]: b for b in client.get("/api/bank/inbox").json()}
    for k in ("s1", "s2"):
        client.post(f"/api/bank/inbox/{box[f'SHELL OIL 5730{k}']['id']}/accept",
                    json={"category_id": world["gas"], "what": "Shell"})
    return box["SHELL OIL 5730s3"]["id"]


def _card(client, proposal: dict) -> dict:
    """Stores the card as an answer's would be and returns the body Apply and Undo take."""
    con = db.connect()
    cid = store.create(con, "catch up")
    mid = store.add(con, cid, "assistant", "Here you go.")
    store.propose(con, cid, mid, [{**proposal, "id": "card1", "state": "proposed"}])
    con.commit()
    return {"conversation_id": cid, "proposal_id": "card1"}


def _propose(**kw) -> dict:
    con = tools.ledger()
    try:
        return tools.propose_change(con, **kw)
    finally:
        con.close()


def _waiting(client) -> set[int]:
    return {x["id"] for x in client.get("/api/bank/inbox").json() if not x["pending"]}


def test_checkin_list_reads_the_waiting_rows_oldest_first(rows, plain):
    con = tools.ledger()
    out = mcp.FUNCS["checkin_list"](con)
    con.close()
    assert out["count"] == 4
    assert [r["row_id"] for r in out["rows"]] == [rows["saloon"], rows["venmo"], rows["quill"], plain]
    by = {r["row_id"]: r for r in out["rows"]}
    assert by[plain]["can_add_as_guessed"] and not by[rows["saloon"]]["can_add_as_guessed"]
    assert by[rows["saloon"]]["same_for_all"]["count"] == 2
    assert not by[rows["venmo"]]["can_add_as_guessed"] and by[rows["venmo"]]["ask_if_loan"]
    assert "Checking" in out["accounts"] and out["untrusted"]


def test_checkin_list_without_bank_sync(client, world):
    con = tools.ledger()
    assert mcp.FUNCS["checkin_list"](con) == {"bank_sync": False, "count": 0, "rows": []}
    con.close()


def test_answer_card_files_the_row_and_undo_puts_it_back(client, rows, world):
    p = _propose(kind="answer_row", row_id=rows["quill"], what="Quill Stationers", category="Gas", summary="")
    assert p["kind"] == "answer" and p["title"] == "File Quill Stationers as Gas" and p["count"] == 1
    assert p["entries"][0]["amount"] == 12.0 and p["entries"][0]["from"] == "Card"
    assert rows["quill"] in _waiting(client)  # proposing wrote nothing
    body = _card(client, p)
    r = client.post("/api/assistant/apply", json=body)
    assert r.status_code == 200 and r.json()["count"] == 1
    assert rows["quill"] not in _waiting(client)
    made = [t for t in client.get("/api/transactions?limit=50").json()["items"] if t["what"] == "Quill Stationers"]
    assert len(made) == 1 and made[0]["category_id"] == world["gas"] and made[0]["from_id"] == world["card"]
    assert client.post("/api/assistant/undo", json=body).json()["proposal"]["state"] == "undone"
    assert rows["quill"] in _waiting(client)
    assert not [t for t in client.get("/api/transactions?limit=50").json()["items"] if t["what"] == "Quill Stationers"]


def test_same_for_all_renames_the_merchants_past_entries(client, rows, world):
    p = _propose(kind="answer_row", row_id=rows["saloon"], what="Golden Canyon", category="Groceries",
                 same_for_all=True)
    assert p["count"] == 3 and "renames 2 past" in p["detail"]
    body = _card(client, p)
    assert client.post("/api/assistant/apply", json=body).status_code == 200
    names = [t["what"] for t in client.get("/api/transactions?limit=50").json()["items"]]
    assert names.count("Golden Canyon") == 3
    client.post("/api/assistant/undo", json=body)
    names = [t["what"] for t in client.get("/api/transactions?limit=50").json()["items"]]
    assert "Golden Canyon" not in names and len(names) == 2


def test_add_as_guessed_takes_plain_rows_only(client, rows, plain):
    for rid in (rows["venmo"], rows["saloon"]):
        with pytest.raises(ValueError, match="question"):
            _propose(kind="add_as_guessed", row_ids=[rid])
    p = _propose(kind="add_as_guessed", row_ids=[plain])
    assert p["kind"] == "accept" and p["count"] == 1 and p["entries"][0]["category"] == "Gas"
    body = _card(client, p)
    assert client.post("/api/assistant/apply", json=body).json()["count"] == 1
    assert plain not in _waiting(client)
    client.post("/api/assistant/undo", json=body)
    assert plain in _waiting(client)


def test_money_lent_goes_to_the_owes_me_account(client, rows, world):
    sam = client.post("/api/accounts", json={"name": "Sam (owes me)", "kind": "cash"}).json()["id"]
    client.post("/api/transactions", json={"date": "2026-09-01", "what": "Loan to Sam", "category_id": world["move"],
                                           "from_id": world["chk"], "to_id": sam, "amount": 20})
    p = _propose(kind="answer_row", row_id=rows["venmo"], lent_to="sam (owes me)")
    assert p["title"] == "Lent Loan to Sam" and p["entries"][0]["to"] == "Sam (owes me)"
    assert client.post("/api/assistant/apply", json=_card(client, p)).status_code == 200
    lent = [t for t in client.get("/api/transactions?limit=50").json()["items"] if t["to_id"] == sam]
    assert len(lent) == 2 and {t["from_id"] for t in lent} == {world["chk"]}


def test_a_transfer_needs_its_other_account(client, rows, world):
    with pytest.raises(ValueError, match="other account"):
        _propose(kind="answer_row", row_id=rows["venmo"], what="To savings", category="Transfer")
    p = _propose(kind="answer_row", row_id=rows["venmo"], what="To savings", category="Transfer",
                 other_account="Savings")
    assert p["entries"][0]["from"] == "Checking" and p["entries"][0]["to"] == "Savings"
    assert client.post("/api/assistant/apply", json=_card(client, p)).status_code == 200
    [t] = [t for t in client.get("/api/transactions?limit=50").json()["items"] if t["what"] == "To savings"]
    assert (t["from_id"], t["to_id"]) == (world["chk"], world["sav"])


@pytest.mark.parametrize("kw, msg", [
    ({"row_id": 999999, "what": "X", "category": "Gas"}, "isn't waiting"),
    ({"what": "X", "category": "Nope"}, "No category"),
    ({"what": "X", "category": "Paycheck"}, "doesn't fit"),
    ({"lent_to": "Nobody"}, "owes-me"),
])
def test_answer_refusals(rows, kw, msg):
    with pytest.raises(ValueError, match=msg):
        _propose(kind="answer_row", **{"row_id": rows["quill"], **kw})


def test_apply_checks_again_when_the_row_was_done_meanwhile(client, rows, world):
    body = _card(client, _propose(kind="answer_row", row_id=rows["quill"], what="Quill", category="Gas"))
    client.post(f"/api/bank/inbox/{rows['quill']}/accept", json={"category_id": world["gas"]})
    r = client.post("/api/assistant/apply", json=body)
    assert r.status_code == 409 and client.get("/api/transactions?limit=50").json()["total"] == 3
