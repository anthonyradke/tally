"""Ask: the job runner and routes, with the CLI replaced by recorded stream-json transcripts. The real CLI never
runs here. The read-only tools are tested in test_assistant_tools.py."""
from __future__ import annotations
import io
import json
import threading
import time
from pathlib import Path
import pytest

from app import assistant, assistant_tools as tools
from tests.conftest import txn

RECORDED = Path(__file__).parent / "fixtures" / "assistant_stream.jsonl"


class FakeProc:
    """Stands in for the CLI: plays lines, or holds until killed when `hold` is set."""
    def __init__(self, lines, hold: threading.Event | None = None, rc: int = 0, err: str = ""):
        self.lines, self.hold, self.rc = list(lines), hold, rc
        self.stdin, self.stderr = io.StringIO(), io.StringIO(err)
        self.stdin.close = lambda: None  # keep what was written readable
        self.killed, self.done = False, False

    @property
    def stdout(self):
        for line in self.lines:
            yield line + "\n"
        while self.hold is not None and not self.hold.is_set() and not self.killed:
            time.sleep(0.02)
        self.done = True

    def poll(self):
        return (-9 if self.killed else self.rc) if self.done or self.killed else None

    def wait(self):
        while not (self.done or self.killed):
            time.sleep(0.01)
        return -9 if self.killed else self.rc

    def kill(self):
        self.killed = True


def stream(text: str, proposal: dict | None = None, session: str = "s-1") -> list[str]:
    """A transcript shaped like the recorded one: an optional propose_change call, then the answer."""
    ev = [{"type": "system", "subtype": "init", "session_id": session, "tools": assistant.ALLOWED}]
    if proposal is not None:
        ev += [{"type": "assistant", "message": {"id": "m1", "content": [
                   {"type": "tool_use", "id": "t1", "name": "mcp__tally__propose_change", "input": {}}]}},
               {"type": "user", "message": {"content": [{"type": "tool_result", "tool_use_id": "t1", "content": [
                   {"type": "text", "text": json.dumps(proposal)}]}]}}]
    ev += [{"type": "stream_event", "event": {"type": "content_block_delta",
                                               "delta": {"type": "text_delta", "text": text}}},
           {"type": "assistant", "message": {"id": "m2", "content": [{"type": "text", "text": text}]}},
           {"type": "result", "subtype": "success", "is_error": False, "result": text, "session_id": session}]
    return [json.dumps(e) for e in ev]


@pytest.fixture
def cli(monkeypatch, tmp_path):
    """Ask set up, with each spawn taking the next fake from `cli.queue` and recording its arguments."""
    class Cli:
        queue: list = []
        calls: list = []
    monkeypatch.setattr(assistant, "unready", lambda: None)
    monkeypatch.setattr(assistant, "workdir", lambda: str(tmp_path))

    def spawn(args, env, cwd):
        p = Cli.queue.pop(0)
        Cli.calls.append({"args": args, "env": env, "cwd": cwd, "proc": p})
        return p
    monkeypatch.setattr(assistant, "spawn", spawn)
    yield Cli
    deadline = time.time() + 5
    while assistant.busy() and time.time() < deadline:  # leave no job running for the next test
        assistant.busy().stop = True
        time.sleep(0.05)


def ask(client, message: str, conversation_id: str | None = None) -> dict:
    r = client.post("/api/assistant/chat", json={"message": message, **({"conversation_id": conversation_id}
                                                                        if conversation_id else {})})
    assert r.status_code == 200, r.text
    return r.json()


def wait(client, job_id: str) -> dict:
    for _ in range(300):
        j = client.get(f"/api/assistant/jobs/{job_id}").json()
        if j["status"] != "running":
            return j
        time.sleep(0.02)
    raise AssertionError("job never finished")


def test_recorded_transcript_gives_text_session_and_card():
    job = assistant.Job("c")
    for line in RECORDED.read_text().splitlines():
        assistant.feed(job, json.loads(line))
    assert job.session and job.error is None
    assert job.text().startswith("I found 9 Costco entries") and job.text().count("I found") == 1
    [p] = job.proposals
    assert p["kind"] == "names" and p["what"] == "Costco Wholesale" and p["count"] == 9 and p["state"] == "proposed"


def test_argv_gives_no_builtin_tools_and_env_no_secrets(monkeypatch):
    monkeypatch.setenv("TALLY_TOKEN", "secret-token")
    monkeypatch.setenv("PLAID_SECRET", "plaid")
    monkeypatch.setenv("CLAUDE_CODE_OAUTH_TOKEN", "oauth")
    args = assistant.argv("abc")
    assert args[args.index("--tools") + 1] == ""
    assert "--strict-mcp-config" in args and args[args.index("--resume") + 1] == "abc"
    assert all(t.startswith("mcp__tally__") for t in args[args.index("--allowedTools") + 1].split(","))
    assert "Bash" in args[args.index("--disallowedTools") + 1].split(",")
    cfg = json.loads(args[args.index("--mcp-config") + 1])["mcpServers"]["tally"]
    assert cfg["args"] == ["-m", "app.assistant_mcp"] and Path(cfg["env"]["TALLY_DB"]).is_absolute()
    env = assistant.child_env()
    assert "TALLY_TOKEN" not in env and "PLAID_SECRET" not in env and env["CLAUDE_CODE_OAUTH_TOKEN"] == "oauth"
    assert "TALLY_TOKEN" not in json.dumps(cfg)


def test_not_set_up(client, monkeypatch):
    monkeypatch.setenv("TALLY_ASSISTANT_BIN", "/nonexistent/claude")
    s = client.get("/api/assistant/status").json()
    assert s["ready"] is False and "set up" in s["reason"]
    r = client.post("/api/assistant/chat", json={"message": "hi"})
    assert r.status_code == 501 and "set up" in r.json()["detail"]["errors"][0]
    assert client.get("/api/assistant/conversations").json() == []


def test_chat_stores_answer_and_card_then_apply_and_undo(client, world, cli):
    ids = [client.post("/api/transactions", json=txn(world, what="COSTCO WHSE #12")).json()["id"] for _ in range(2)]
    con = tools.ledger()
    proposal = tools.propose_change(con, "edit_entries", ids=ids, what="Costco")
    con.close()
    cli.queue.append(FakeProc(stream("Tap Apply to rename both.", proposal)))
    start = ask(client, "rename the costco ones")
    cid = start["conversation_id"]
    assert cli.calls[0]["proc"].stdin.getvalue() == "rename the costco ones"
    assert "--resume" not in cli.calls[0]["args"]
    done = wait(client, start["job"]["id"])
    assert done["status"] == "done" and done["text"] == "Tap Apply to rename both." and done["message_id"]
    conv = client.get(f"/api/assistant/conversations/{cid}").json()
    assert conv["title"] == "rename the costco ones" and conv["job"] is None
    user, answer = conv["messages"]
    assert user["role"] == "user" and answer["role"] == "assistant"
    [card] = answer["proposals"]
    assert card["state"] == "proposed" and card["count"] == 2
    body = {"conversation_id": cid, "proposal_id": card["id"]}
    r = client.post("/api/assistant/apply", json=body).json()
    assert r["count"] == 2 and r["proposal"]["state"] == "applied" and {b["what"] for b in r["before"]} == {"COSTCO WHSE #12"}
    assert {client.get(f"/api/transactions/{i}").json()["what"] for i in ids} == {"Costco"}
    assert client.post("/api/assistant/apply", json=body).status_code == 409  # a second tap does nothing
    assert client.post("/api/assistant/undo", json=body).json()["proposal"]["state"] == "undone"
    assert {client.get(f"/api/transactions/{i}").json()["what"] for i in ids} == {"COSTCO WHSE #12"}
    assert client.post("/api/assistant/undo", json=body).status_code == 409

    # The next question resumes the CLI's session.
    cli.queue.append(FakeProc(stream("Sure.")))
    wait(client, ask(client, "thanks", cid)["job"]["id"])
    args = cli.calls[1]["args"]
    assert args[args.index("--resume") + 1] == "s-1"
    assert len(client.get(f"/api/assistant/conversations/{cid}").json()["messages"]) == 4


def test_add_entry_card_applies_and_undoes(client, world, cli):
    con = tools.ledger()
    proposal = tools.propose_change(con, "add_entry", entry={"date": "2026-09-12", "what": "Coffee", "category": "Groceries",
                                                            "from": "Card", "amount": 4.5})
    con.close()
    cli.queue.append(FakeProc(stream("Apply adds it.", proposal)))
    start = ask(client, "add a coffee")
    wait(client, start["job"]["id"])
    [_, answer] = client.get(f"/api/assistant/conversations/{start['conversation_id']}").json()["messages"]
    body = {"conversation_id": start["conversation_id"], "proposal_id": answer["proposals"][0]["id"]}
    added = client.post("/api/assistant/apply", json=body).json()["before"]["id"]
    t = client.get(f"/api/transactions/{added}").json()
    assert t["what"] == "Coffee" and t["amount"] == 450 and t["from_id"] == world["card"]
    client.post("/api/assistant/undo", json=body)
    assert client.get(f"/api/transactions/{added}").status_code == 404
    # Applying again after Undo adds it again.
    again = client.post("/api/assistant/apply", json=body).json()["before"]["id"]
    assert client.get(f"/api/transactions/{again}").status_code == 200


def test_apply_checks_the_ledger_again(client, world, cli):
    tid = client.post("/api/transactions", json=txn(world)).json()["id"]
    con = tools.ledger()
    proposal = tools.propose_change(con, "edit_entries", ids=[tid], category="Gas")
    con.close()
    cli.queue.append(FakeProc(stream("Apply moves it.", proposal)))
    start = ask(client, "move it")
    wait(client, start["job"]["id"])
    client.delete(f"/api/transactions/{tid}")  # gone before Apply
    [_, answer] = client.get(f"/api/assistant/conversations/{start['conversation_id']}").json()["messages"]
    r = client.post("/api/assistant/apply", json={"conversation_id": start["conversation_id"],
                                                  "proposal_id": answer["proposals"][0]["id"]})
    assert r.status_code == 404 and answer["proposals"][0]["state"] == "proposed"


def test_one_answer_at_a_time_and_stop(client, cli):
    hold = threading.Event()
    cli.queue.append(FakeProc(stream("partial")[:3], hold=hold))
    start = ask(client, "first")
    r = client.post("/api/assistant/chat", json={"message": "second"})
    assert r.status_code == 409
    assert client.get("/api/assistant/status").json()["busy"] is True
    conv = client.get(f"/api/assistant/conversations/{start['conversation_id']}").json()
    assert conv["job"]["id"] == start["job"]["id"]  # reopening the chat finds the answer being written
    client.post(f"/api/assistant/jobs/{start['job']['id']}/stop")
    done = wait(client, start["job"]["id"])
    assert done["status"] == "stopped" and done["text"] == "partial" and cli.calls[0]["proc"].killed
    [_, answer] = client.get(f"/api/assistant/conversations/{start['conversation_id']}").json()["messages"]
    assert answer["text"] == "partial"


def test_abandoned_and_slow_answers_stop(client, cli, monkeypatch):
    monkeypatch.setattr(assistant, "IDLE", 0.3)
    cli.queue.append(FakeProc([], hold=threading.Event()))
    job = assistant.get(ask(client, "nobody polls this")["job"]["id"])
    time.sleep(0.8)  # no polls meanwhile
    assert job.status == "stopped" and cli.calls[0]["proc"].killed
    monkeypatch.setattr(assistant, "IDLE", 30)
    monkeypatch.setenv("TALLY_ASSISTANT_TIMEOUT", "0.3")
    cli.queue.append(FakeProc([], hold=threading.Event()))
    done = wait(client, ask(client, "slow")["job"]["id"])
    assert done["status"] == "stopped" and "too long" in done["error"]


def test_lost_session_starts_a_new_one_with_the_conversation(client, cli):
    cli.queue.append(FakeProc(stream("First answer.")))
    start = ask(client, "first question")
    wait(client, start["job"]["id"])
    lost = [json.dumps({"type": "result", "subtype": "error_during_execution", "is_error": True,
                        "result": "No conversation found with session ID: s-1"})]
    cli.queue += [FakeProc(lost, rc=1), FakeProc(stream("Second answer.", session="s-2"))]
    done = wait(client, ask(client, "second question", start["conversation_id"])["job"]["id"])
    assert done["status"] == "done" and done["text"] == "Second answer."
    retry = cli.calls[2]
    assert "--resume" not in retry["args"]
    prompt = retry["proc"].stdin.getvalue()
    assert "first question" in prompt and "First answer." in prompt and prompt.endswith("Now: second question")


def test_signed_out_and_failed_answers_say_so(client, cli):
    out = [json.dumps({"type": "result", "subtype": "success", "is_error": True,
                       "result": "Invalid API key · Please run /login"})]
    cli.queue.append(FakeProc(out, rc=1))
    done = wait(client, ask(client, "hi")["job"]["id"])
    assert done["status"] == "error" and done["error"] == "Ask isn't signed in on the server."
    cli.queue.append(FakeProc([], rc=1, err="boom"))
    done = wait(client, ask(client, "hi again")["job"]["id"])
    assert done["status"] == "error" and done["error"] == "Ask couldn't answer. Try again."


def test_conversations_list_delete_and_restore(client, cli):
    for q in ("one", "two"):
        cli.queue.append(FakeProc(stream(f"answer {q}")))
        wait(client, ask(client, q)["job"]["id"])
    convs = client.get("/api/assistant/conversations").json()
    assert [c["title"] for c in convs] == ["two", "one"] and convs[0]["preview"] == "answer two"
    cid = convs[0]["id"]
    assert client.delete(f"/api/assistant/conversations/{cid}").json() == {"ok": True}
    assert [c["title"] for c in client.get("/api/assistant/conversations").json()] == ["one"]
    assert client.get(f"/api/assistant/conversations/{cid}").status_code == 404
    client.post(f"/api/assistant/conversations/{cid}/restore")
    assert len(client.get("/api/assistant/conversations").json()) == 2


def test_bad_input(client, cli):
    assert client.post("/api/assistant/chat", json={"message": "  "}).status_code == 422
    assert client.post("/api/assistant/chat", json={"message": "x" * 5000}).status_code == 422
    assert client.post("/api/assistant/chat", json={"message": "hi", "conversation_id": "nope"}).status_code == 404
    assert client.post("/api/assistant/apply", json={"conversation_id": 1}).status_code == 422
    assert client.get("/api/assistant/jobs/nope").status_code == 404
