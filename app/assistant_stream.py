"""Reading the CLI's stream-json output into an Ask job (assistant.py): the answer's text as it is written, each
tool call as it starts and ends for the work log (assistant_events.py), and the cards propose_change returned."""
from __future__ import annotations
import json
import uuid
from typing import Any

SIGNED_OUT = ("invalid api key", "/login", "authentication_error", "oauth token", "not logged in", "401")


def _tool(name: str) -> str:
    return name.split("__")[-1]


def _blocks(content: Any) -> list[dict]:
    return [b for b in content if isinstance(b, dict)] if isinstance(content, list) else []


def _result(b: dict) -> dict:
    c = b.get("content")
    raw = c if isinstance(c, str) else "".join(str(x.get("text", "")) for x in _blocks(c))
    try:
        p = json.loads(raw)
    except (ValueError, RecursionError):
        return {}
    return p if isinstance(p, dict) else {}


def _card(job, p: dict) -> None:
    """A propose_change result: the card it returned."""
    if p.get("kind") in ("names", "add", "answer", "accept"):
        card = {**p, "id": uuid.uuid4().hex[:12], "state": "proposed"}
        job.proposals.append(card)
        job.work.proposal(card["id"], str(p.get("title") or ""))


def feed(job, ev: dict) -> None:
    with job.lock:
        _feed(job, ev)
        job.publish_text()


def _feed(job, ev: dict) -> None:
    """Takes one stream-json event from the CLI into the job: text as it's written, each tool call as it starts and
    ends (with its input once known), and the proposals propose_change returned."""
    kind = ev.get("type")
    if ev.get("session_id"):
        job.session = ev["session_id"]
    if kind == "stream_event":
        e = ev.get("event") or {}
        block = e.get("content_block") or {}
        if e.get("type") == "content_block_delta" and (e.get("delta") or {}).get("type") == "text_delta":
            job.partial += e["delta"].get("text", "")
            job.work.text()
        elif e.get("type") == "content_block_start" and block.get("type") in ("thinking", "redacted_thinking"):
            job.work.thinking()
        elif e.get("type") == "content_block_start" and block.get("type") == "tool_use":
            name = _tool(block.get("name", ""))
            job._calls[block.get("id", "")] = name
            job.work.tool(block.get("id", ""), name)
    elif kind == "assistant":
        msg = ev.get("message") or {}
        for b in _blocks(msg.get("content")):
            if b.get("type") == "text" and b.get("text", "").strip() and (msg.get("id"), b["text"]) not in job._texts:
                job._texts.add((msg.get("id"), b["text"]))
                job.parts.append(b["text"].strip())
                job.partial = ""
                job.work.text()
            elif b.get("type") == "tool_use":
                name = _tool(b.get("name", ""))
                job._calls[b.get("id", "")] = name
                job.work.tool(b.get("id", ""), name, b.get("input"))
    elif kind == "user":
        for b in _blocks((ev.get("message") or {}).get("content")):
            if b.get("type") != "tool_result":
                continue
            tid = b.get("tool_use_id", "")
            error = bool(b.get("is_error"))
            result = {} if error else _result(b)
            job.work.tool_done(tid, error=error, result=result)
            if job._calls.get(tid) == "propose_change" and not error:
                _card(job, result)
    elif kind == "result":
        job._result = ev.get("result") or ""
        if ev.get("is_error") or (ev.get("subtype") not in (None, "success")):
            job.error = job._result or str(ev.get("subtype") or "error")
            job.signed_out = any(s in job.error.lower() for s in SIGNED_OUT)
