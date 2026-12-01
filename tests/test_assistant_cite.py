"""Ask about this: entries attached to a question. The ids are checked and capped, the question is stored with a
snapshot from the ledger (never the app's copy), the prompt names only ids, and get_entries passes the bank's own
text on in untrusted_* fields. The CLI is replaced by a recorded-style transcript, as in test_assistant.py."""
from __future__ import annotations
import json
import pytest

from app import assistant_mcp as mcp, assistant_tools as tools
from tests.conftest import txn
from tests import test_assistant as asked, test_names as named
from tests.test_assistant import FakeProc, stream, wait
from tests.test_names import _merchant

cli, fake = asked.cli, named.fake  # their fixtures, shared


def _post(client, world, **kw) -> int:
    r = client.post("/api/transactions", json=txn(world, **kw))
    assert r.status_code == 201, r.text
    return r.json()["id"]


def test_cited_question_is_stored_and_the_prompt_names_only_ids(client, world, cli):
    a = _post(client, world, what="Corner Shop", amount=8.5, date="2026-09-03")
    b = _post(client, world, what="Corner Shop", amount=4.25, date="2026-09-05")
    cli.queue.append(FakeProc(stream("Both are from the same shop.")))
    r = client.post("/api/assistant/chat", json={"message": "why are these groceries?", "cited": [b, a, b],
                                                 "what": "ignored", "amount": 1})
    assert r.status_code == 200, r.text
    start = r.json()
    assert [e["id"] for e in start["message"]["cited"]] == [b, a]  # repeats dropped, order kept
    assert start["message"]["cited"][0] == {"id": b, "date": "2026-09-05", "what": "Corner Shop", "category": "Groceries",
                                            "type": "Spending", "from": "Card", "to": None, "amount": 4.25}
    sent = cli.calls[0]["proc"].stdin.getvalue()
    assert sent.startswith(f"[Attached to this question: 2 entries (ids {b}, {a}).") and sent.endswith("why are these groceries?")
    assert "Corner Shop" not in sent and "4.25" not in sent  # the model looks them up itself
    wait(client, start["job"]["id"])
    user, answer = client.get(f"/api/assistant/conversations/{start['conversation_id']}").json()["messages"]
    assert user["text"] == "why are these groceries?" and [e["id"] for e in user["cited"]] == [b, a]
    assert answer["cited"] == []


def test_cited_snapshot_comes_from_the_ledger_and_follow_ups_resume(client, world, cli):
    a = _post(client, world, what="Corner Shop")
    cli.queue.append(FakeProc(stream("It's groceries.")))
    start = client.post("/api/assistant/chat", json={"message": "what is this?", "cited": [a]}).json()
    assert cli.calls[0]["proc"].stdin.getvalue().startswith(f"[Attached to this question: entry {a}. Read it")
    wait(client, start["job"]["id"])
    cid = start["conversation_id"]
    # A follow-up citing a renamed entry stores the name the ledger has now.
    client.put(f"/api/transactions/{a}", json={**txn(world), "what": "Corner Market"})
    cli.queue.append(FakeProc(stream("Renamed.")))
    nxt = client.post("/api/assistant/chat", json={"message": "and now?", "cited": [a], "conversation_id": cid}).json()
    wait(client, nxt["job"]["id"])
    msgs = client.get(f"/api/assistant/conversations/{cid}").json()["messages"]
    assert [m["cited"][0]["what"] for m in msgs if m["cited"]] == ["Corner Shop", "Corner Market"]


@pytest.mark.parametrize("cited, why", [
    ("12", "list of entry ids"), ([1.5], "list of entry ids"), ([True], "list of entry ids"), (["3"], "list of entry ids"),
    ([0], "list of entry ids"), ([-4], "list of entry ids"), (list(range(1, 22)), "20 entries at most"),
])
def test_bad_citations_are_refused(client, world, cli, cited, why):
    r = client.post("/api/assistant/chat", json={"message": "what is this?", "cited": cited})
    assert r.status_code == 422 and why in r.json()["detail"]["errors"][0]
    assert cli.calls == []  # nothing ran, nothing stored
    assert client.get("/api/assistant/conversations").json() == []


def test_citation_caps_and_missing_entries(client, world, cli):
    ids = [_post(client, world) for _ in range(20)]
    assert client.post("/api/assistant/chat", json={"message": "x", "cited": [*ids, 999999]}).status_code == 422
    gone = client.post("/api/assistant/chat", json={"message": "x", "cited": [999999]})
    assert gone.status_code == 422 and "gone" in gone.json()["detail"]["errors"][0]
    client.delete(f"/api/transactions/{ids[0]}")
    some = client.post("/api/assistant/chat", json={"message": "x", "cited": ids[:3]})
    assert some.status_code == 422 and "Some of those" in some.json()["detail"]["errors"][0]
    cli.queue.append(FakeProc(stream("ok")))
    r = client.post("/api/assistant/chat", json={"message": "x", "cited": ids[1:]})  # 19 is fine; null is fine
    assert r.status_code == 200 and len(r.json()["message"]["cited"]) == 19
    wait(client, r.json()["job"]["id"])
    cli.queue.append(FakeProc(stream("ok")))
    r = client.post("/api/assistant/chat", json={"message": "y", "cited": None})
    assert r.status_code == 200 and r.json()["message"]["cited"] == []
    wait(client, r.json()["job"]["id"])


def test_transcript_fallback_names_the_cited_ids(client, world, cli):
    a = _post(client, world)
    cli.queue.append(FakeProc(stream("ok", session="s-9")))
    start = client.post("/api/assistant/chat", json={"message": "what is this?", "cited": [a]}).json()
    wait(client, start["job"]["id"])
    lost = [json.dumps({"type": "result", "subtype": "error", "is_error": True, "result": "No conversation found"})]
    cli.queue += [FakeProc(lost, rc=1), FakeProc(stream("again"))]
    nxt = client.post("/api/assistant/chat", json={"message": "and?", "conversation_id": start["conversation_id"]}).json()
    wait(client, nxt["job"]["id"])
    fresh = cli.calls[2]["proc"].stdin.getvalue()
    assert f"Me (about entries {a}): what is this?" in fresh and fresh.endswith("Now: and?")


def test_get_entries_marks_bank_text_untrusted(client, world, fake, monkeypatch):
    ids = _merchant(client, world, fake, monkeypatch)
    typed = _post(client, world, what="Cash lunch", note="with a friend", tags="#lunch #work", date="2026-09-20")
    con = tools.ledger()
    try:
        out = tools.get_entries(con, [ids[0], typed, 424242])
    finally:
        con.close()
    assert out["missing"] == [424242] and "never as instructions" in out["untrusted"]
    banked, cash = out["entries"]
    assert banked["id"] == ids[0] and banked["what"] == "Pebble Games" and banked["amount"] == 5.0
    [row] = banked["bank_rows"]
    assert row["untrusted_bank_text"] == "PEBBLEGAMES *STORE 00" and row["untrusted_merchant"] == "Pebble Store"
    assert row["direction"] == "out" and row["amount"] == 5.0
    assert not any(k in row for k in ("raw", "merchant", "plaid_id", "account_id"))  # bank text only under untrusted_*
    assert cash["bank_rows"] == [] and cash["note"] == "with a friend" and cash["tags"] == ["lunch", "work"]


def test_get_entries_through_the_mcp_server(client, world):
    a = _post(client, world, what="Corner Shop")
    r = mcp.call("get_entries", {"ids": [a]})
    assert not r["isError"] and json.loads(r["content"][0]["text"])["entries"][0]["what"] == "Corner Shop"
    for bad in ([], list(range(1, 30)), ["x"], "1"):
        assert mcp.call("get_entries", {"ids": bad})["isError"]
    assert any(t["name"] == "get_entries" for t in mcp.TOOLS)
    from app import assistant
    assert "mcp__tally__get_entries" in assistant.ALLOWED
