"""Ask's live work log: events from the recorded CLI stream, their labels, `?after=` paging and the log kept with
each answer. The CLI never runs here (fake processes from test_assistant.py)."""
from __future__ import annotations
import json
import threading
from pathlib import Path

from app import assistant
from app.assistant_events import Work, label, span
from tests.test_assistant import FakeProc, ask, cli, stream, wait  # noqa: F401 (cli is a fixture)

RECORDED = Path(__file__).parent / "fixtures" / "assistant_stream.jsonl"


def recorded() -> assistant.Job:
    job = assistant.Job("c")
    for line in RECORDED.read_text().splitlines():
        assistant.feed(job, json.loads(line))
    return job


def test_recorded_stream_gives_tool_rows_in_order():
    job = recorded()
    events = job.work.since(0)
    assert [e["kind"] for e in events] == ["status", "tool", "tool", "proposal", "text"]
    history, propose = job.work.tools()
    assert history["label"] == "Merchant history · Costco" and history["status"] == "done"
    assert propose["label"] == "Proposing a rename" and propose["status"] == "done"
    assert history["start_ms"] <= history["end_ms"] <= propose["start_ms"]
    assert events[3]["id"] == job.proposals[0]["id"] and events[3]["title"] == "Rename to Costco Wholesale"
    assert [e["seq"] for e in events] == sorted(e["seq"] for e in events)
    assert job.work.running() is None


def test_a_tool_shows_running_until_its_result_and_changes_come_again():
    job = assistant.Job("c")
    start = {"type": "stream_event", "event": {"type": "content_block_start", "content_block": {
        "type": "tool_use", "id": "t1", "name": "mcp__tally__search_entries", "input": {}}}}
    assistant.feed(job, start)
    [tool] = [e for e in job.work.since(0) if e["kind"] == "tool"]
    assert tool["label"] == "Searching entries" and tool["status"] == "running" and tool["end_ms"] is None
    assert job.view()["tool"] == "Searching entries"  # what older app builds show
    seen = job.work.seq
    assistant.feed(job, {"type": "assistant", "message": {"id": "m", "content": [{
        "type": "tool_use", "id": "t1", "name": "mcp__tally__search_entries",
        "input": {"text": "Chipotle", "start": "2026-11-01", "end": "2026-11-30"}}]}})
    [changed] = job.work.since(seen)
    assert changed["id"] == "t1" and changed["label"] == "Searching entries · Chipotle, Nov 2026"
    seen = job.work.seq
    assistant.feed(job, {"type": "user", "message": {"content": [
        {"type": "tool_result", "tool_use_id": "t1", "is_error": True, "content": "nope"}]}})
    [failed] = job.work.since(seen)
    assert failed["status"] == "error" and failed["end_ms"] is not None
    assert len([e for e in job.work.since(0) if e["kind"] == "tool"]) == 1  # one row, changed in place


def test_text_after_a_tool_starts_a_new_stretch():
    w = Work()
    w.text()
    w.text()
    w.tool("t", "list_accounts")
    w.text()
    assert [e["id"] for e in w.since(0) if e["kind"] == "text"] == ["text0", "text1"]


def test_timeline_keeps_only_counts_and_dates_from_results():
    job = assistant.Job("c")
    assistant.feed(job, {"type": "assistant", "message": {"content": [{
        "type": "tool_use", "id": "search", "name": "mcp__tally__search_entries",
        "input": {"start": "2026-02-01", "end": "2026-02-28", "prompt": "private"}}]}})
    seen = job.work.seq
    result = {"total": 73, "shown": 1, "entries": [{"what": "private", "date": "2026-02-23"}]}
    assistant.feed(job, {"type": "user", "message": {"content": [{
        "type": "tool_result", "tool_use_id": "search", "content": [{"type": "text", "text": json.dumps(result)}]}]}})
    [event] = job.work.since(seen)
    [stored] = job.work.record()["tools"]
    for row in (event, stored):
        assert row["status"] == "done" and row["result_count"] == 73
        assert (row["start_date"], row["end_date"]) == ("2026-02-01", "2026-02-28")
        assert "private" not in json.dumps(row)


def test_timeline_scopes_and_missing_metadata():
    def step(name, result, error=False):
        work = Work()
        work.tool("t", name)
        work.tool_done("t", error=error, result=result)
        return work.record()["tools"][0]

    feb = step("month_summary", {"month": "2024-02", "by_category": [{}, {}]})
    assert (feb["start_date"], feb["end_date"], feb["result_count"]) == ("2024-02-01", "2024-02-29", 2)
    assert step("month_summary", {"month": "2026-11", "through": "2026-11-07"})["end_date"] == "2026-11-07"
    assert step("list_categories", {"categories": []})["result_count"] == 0
    assert step("list_accounts", {"accounts": [{}], "as_of": "2026-11-05"})["start_date"] == "2026-11-05"
    rows = [{"date": "2026-11-02"}, {"date": "2026-10-30"}]
    for name in ("get_entries", "propose_change"):
        item = step(name, {"entries": rows, "count": 2})
        assert (item["start_date"], item["end_date"], item["result_count"]) == ("2026-10-30", "2026-11-02", 2)
    for name in ("merchant_history", "checkin_list"):
        page = step(name, {"count": 80, "rows": rows, "latest": rows})
        assert page["result_count"] == 80 and "start_date" not in page
    for bad in (-1, True, "secret", 2**70):
        assert "result_count" not in step("search_entries", {"total": bad})
    assert "start_date" not in step("list_accounts", {"as_of": "2026-01-01 private"})
    assert "result_count" not in step("get_entries", {"entries": rows}, error=True)


def test_finish_stops_running_tools_and_fixes_the_length():
    w = Work()
    w.tool("t", "month_summary", {"month": "2026-10"})
    w.finish("stopped")
    [t] = w.tools()
    assert t["status"] == "stopped" and w.since(0)[-1] == {**w.since(0)[-1], "kind": "status", "status": "stopped"}
    kept = w.record()
    assert kept["tools"] == [{"name": "month_summary", "label": "Month summary · Oct 2026", "status": "stopped",
                              "start_ms": t["start_ms"], "end_ms": t["end_ms"]}]
    assert w.ms() == kept["duration_ms"]


def test_labels():
    assert span("2026-11-01", "2026-11-30") == "Nov 2026"
    assert span("2026-10-01", "2026-11-30") == "Oct–Nov 2026"
    assert span("2025-12-01", "2026-01-31") == "Dec 2025 – Jan 2026"
    assert span("2026-11-01", "2026-11-15") == "Nov 1–15"
    assert span("2026-10-28", "2026-11-03") == "Oct 28 – Nov 3"
    assert span("2026-11-01", None) == "since Nov 1" and span(None, "bad") == ""
    assert label("search_entries", {"category": "Dining Out", "min_amount": 50}) == "Searching entries · Dining Out, over $50"
    assert label("search_entries", {}) == "Searching entries"
    assert label("month_summary", {}) == "Month summary · this month"
    assert label("propose_change", {"kind": "add_entry"}) == "Proposing a new entry"
    assert label("propose_change", {"kind": "edit_entries", "category": "Gas"}) == "Proposing a new category"
    assert label("list_categories", None) == "Reading categories" and label("other", {}) == "Working"
    assert len(label("search_entries", {"text": "x" * 200})) == 64


def test_polls_page_with_after_and_answers_keep_their_work_log(client, cli):  # noqa: F811
    hold = threading.Event()
    lines = stream("Here it is.", {"kind": "names", "ids": [1], "what": "X", "category_id": None, "title": "Rename to X",
                                   "summary": "", "detail": "1 entry", "count": 1, "entries": []})
    cli.queue.append(FakeProc(lines[:3], hold=hold))  # init, the tool call and its result; then it waits
    start = ask(client, "rename it")
    jid = start["job"]["id"]
    first = client.get(f"/api/assistant/jobs/{jid}?after=0").json()
    for _ in range(100):
        if any(e["kind"] == "proposal" for e in first["events"]):
            break
        first = client.get(f"/api/assistant/jobs/{jid}").json()
    kinds = [e["kind"] for e in first["events"]]
    assert kinds == ["status", "tool", "proposal"] and first["status"] == "running" and first["elapsed_ms"] >= 0
    again = client.get(f"/api/assistant/jobs/{jid}?after={first['seq']}").json()
    assert again["events"] == [] and again["seq"] == first["seq"]  # nothing new: nothing sent
    assert client.get(f"/api/assistant/jobs/{jid}?after=x").status_code == 422
    hold.set()
    assert wait(client, jid)["status"] == "done"
    last = client.get(f"/api/assistant/jobs/{jid}?after={first['seq']}").json()
    assert [(e["kind"], e.get("status")) for e in last["events"]] == [("status", "done")]
    [_, answer] = client.get(f"/api/assistant/conversations/{start['conversation_id']}").json()["messages"]
    [tool] = answer["work"]["tools"]
    assert tool["label"] == "Proposing a change" and tool["status"] == "done" and answer["work"]["duration_ms"] >= 0
    assert client.get(f"/api/assistant/conversations/{start['conversation_id']}").json()["messages"][0]["work"] is None


def test_thinking_is_a_row_until_it_writes_or_calls_a_tool():
    job = assistant.Job("c")
    block = lambda kind: {"type": "stream_event", "event": {"type": "content_block_start",  # noqa: E731
                                                           "content_block": {"type": kind, "id": "t9", "name": "mcp__tally__list_accounts"}}}
    assistant.feed(job, block("thinking"))
    assistant.feed(job, {"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "thinking_delta", "thinking": "hm"}}})
    [think] = [e for e in job.work.since(0) if e["kind"] == "thinking"]
    assert think["status"] == "running" and job.work.running() is None  # not a tool: older apps show nothing
    assistant.feed(job, block("tool_use"))
    assert [(e["kind"], e["status"]) for e in job.work.steps()] == [("thinking", "done"), ("tool", "running")]
    assert job.work.tools()[0]["label"] == "Reading accounts"
    assistant.feed(job, block("thinking"))
    assistant.feed(job, {"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": "Hi"}}})
    job.work.finish("done")
    kept = job.work.record()["tools"]
    assert [(s["name"], s["label"], s["status"]) for s in kept] == [
        ("thinking", "Thought", "done"), ("list_accounts", "Reading accounts", "stopped"), ("thinking", "Thought", "done")]
    assert label("month_summary", None) == "Month summary"  # before its input arrives
