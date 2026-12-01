"""Ask: the in-app assistant. Each question runs the model's official command-line client in print mode as a
subprocess, signed in with the owner's subscription through its own environment (an OAuth token variable and a
config folder, below); Tally never reads or handles that sign-in itself. The model gets no built-in tools: its only
tools are the read-only ledger tools of assistant_mcp.py. Changes it suggests come back as proposals the app shows
as cards (assistant_store.py).

The app can't read a streamed body, so a question is a job: POST starts it, GET polls the text so far. One job runs
at a time. A job stops when it runs past TIMEOUT or when nobody has polled it for IDLE seconds (the app was closed).

Settings (environment): TALLY_ASSISTANT_BIN (the CLI, default ~/.local/bin/claude), TALLY_ASSISTANT_MODEL,
TALLY_ASSISTANT_TIMEOUT (seconds)."""
from __future__ import annotations
import json
import os
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import time
import uuid
from dataclasses import dataclass, field
from datetime import date
from pathlib import Path
from typing import Any, Callable, Optional

from .assistant_mcp import NAME, TOOLS

ROOT = Path(__file__).resolve().parent.parent
PROMPT = Path(__file__).with_name("assistant_prompt.md")
IDLE = 30.0  # seconds without a poll before a job is taken as abandoned
ALLOWED = [f"mcp__{NAME}__{t['name']}" for t in TOOLS]
# --tools "" already leaves none of these; denying them by name too means a CLI that ignored it still has none.
DENIED = ["Bash", "Read", "Write", "Edit", "MultiEdit", "NotebookEdit", "Glob", "Grep", "LS", "WebFetch", "WebSearch",
          "Task", "Agent", "TodoWrite", "KillShell", "BashOutput", "SlashCommand", "Skill", "ExitPlanMode"]
LABEL = {"search_entries": "Searching entries", "month_summary": "Reading the month", "list_categories": "Reading categories",
         "list_accounts": "Reading accounts", "merchant_history": "Looking up a merchant",
         "propose_change": "Checking a change"}
KEEP_ENV = ("PATH", "HOME", "USER", "LANG", "LC_ALL", "TZ", "CLAUDE_CONFIG_DIR", "CLAUDE_CODE_OAUTH_TOKEN",
            "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "SSL_CERT_FILE", "SSL_CERT_DIR")
SIGNED_OUT = ("invalid api key", "/login", "authentication_error", "oauth token", "not logged in", "401")


def binary() -> str:
    return os.environ.get("TALLY_ASSISTANT_BIN") or os.path.expanduser("~/.local/bin/claude")


def model() -> str:
    return os.environ.get("TALLY_ASSISTANT_MODEL") or "claude-sonnet-5-5"


def timeout() -> float:
    try:
        return float(os.environ.get("TALLY_ASSISTANT_TIMEOUT", "180"))
    except ValueError:
        return 180.0


def unready() -> Optional[str]:
    """Why Ask can't run on this server, or None when it can: the CLI must be there and signed in (a token in the
    environment, or a sign-in saved in its config folder)."""
    b = binary()
    if not (os.path.isfile(b) and os.access(b, os.X_OK)):
        return "Ask isn't set up on this server."
    folder = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")
    if not os.environ.get("CLAUDE_CODE_OAUTH_TOKEN") and not os.path.exists(os.path.join(folder, ".credentials.json")):
        return "Ask isn't signed in on this server."
    return None


def system_prompt(today: Optional[date] = None) -> str:
    d = today or date.today()
    return PROMPT.read_text().replace("{today}", f"{d:%A, %B} {d.day}, {d.year} ({d.isoformat()})")


def mcp_config() -> str:
    env = {"TALLY_DB": os.path.abspath(os.environ.get("TALLY_DB", "data/tally.db")),
           "TALLY_BANK_DB": os.path.abspath(os.environ.get("TALLY_BANK_DB", "data/bank.db")),
           "PYTHONPATH": str(ROOT), "TZ": os.environ.get("TZ", "")}
    return json.dumps({"mcpServers": {NAME: {"type": "stdio", "command": sys.executable,
                                             "args": ["-m", "app.assistant_mcp"], "env": env}}})


def argv(session: Optional[str]) -> list[str]:
    return [binary(), "-p", "--output-format", "stream-json", "--verbose", "--include-partial-messages",
            "--model", model(), "--tools", "", "--allowedTools", ",".join(ALLOWED),
            "--disallowedTools", ",".join(DENIED), "--mcp-config", mcp_config(), "--strict-mcp-config",
            "--system-prompt", system_prompt(), "--permission-mode", "dontAsk", "--setting-sources", "",
            "--disable-slash-commands", *(["--resume", session] if session else [])]


def child_env() -> dict[str, str]:
    """Only what the CLI needs: Tally's own token and the bank keys stay out of it."""
    env = {k: os.environ[k] for k in KEEP_ENV if os.environ.get(k)}
    return {**env, "DISABLE_AUTOUPDATER": "1", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"}


def workdir() -> str:
    """An empty folder to run in. Always the same path: the CLI files a session under its working folder, and
    --resume only finds it from there."""
    d = os.path.join(tempfile.gettempdir(), "tally-assistant")
    shutil.rmtree(d, ignore_errors=True)
    os.makedirs(d, mode=0o700, exist_ok=True)
    return d


def spawn(args: list[str], env: dict, cwd: str) -> subprocess.Popen:
    """Starts the CLI (tests replace this with a recorded transcript)."""
    return subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env,
                            cwd=cwd, text=True, bufsize=1, start_new_session=True)


@dataclass
class Job:
    conversation_id: str
    id: str = field(default_factory=lambda: uuid.uuid4().hex[:16])
    status: str = "running"  # running | done | error | stopped
    parts: list[str] = field(default_factory=list)
    partial: str = ""
    tool: Optional[str] = None
    proposals: list[dict] = field(default_factory=list)
    session: Optional[str] = None
    error: Optional[str] = None
    signed_out: bool = False
    message_id: Optional[int] = None
    seen: float = field(default_factory=time.monotonic)
    started: float = field(default_factory=time.monotonic)
    stop: bool = False
    timed_out: bool = False
    _calls: dict[str, str] = field(default_factory=dict)  # tool_use id -> tool name
    _texts: set = field(default_factory=set)  # (message id, text) already taken, so a repeated block isn't doubled
    _result: str = ""

    def text(self) -> str:
        return "\n\n".join(p for p in [*self.parts, self.partial] if p.strip()).strip()

    def view(self) -> dict:
        return {"id": self.id, "conversation_id": self.conversation_id, "status": self.status, "text": self.text(),
                "tool": self.tool, "proposals": self.proposals, "error": self.error, "message_id": self.message_id}


def _tool(name: str) -> str:
    return name.split("__")[-1]


def _blocks(content: Any) -> list[dict]:
    return [b for b in content if isinstance(b, dict)] if isinstance(content, list) else []


def feed(job: Job, ev: dict) -> None:
    """Takes one stream-json event from the CLI into the job: text as it's written, which tool is running, and the
    proposals propose_change returned."""
    kind = ev.get("type")
    if ev.get("session_id"):
        job.session = ev["session_id"]
    if kind == "stream_event":
        e = ev.get("event") or {}
        if e.get("type") == "content_block_delta" and (e.get("delta") or {}).get("type") == "text_delta":
            job.partial += e["delta"].get("text", "")
            job.tool = None
        elif e.get("type") == "content_block_start" and (e.get("content_block") or {}).get("type") == "tool_use":
            job.tool = LABEL.get(_tool(e["content_block"].get("name", "")), "Working")
    elif kind == "assistant":
        msg = ev.get("message") or {}
        for b in _blocks(msg.get("content")):
            if b.get("type") == "text" and b.get("text", "").strip() and (msg.get("id"), b["text"]) not in job._texts:
                job._texts.add((msg.get("id"), b["text"]))
                job.parts.append(b["text"].strip())
                job.partial = ""
            elif b.get("type") == "tool_use":
                job._calls[b.get("id", "")] = _tool(b.get("name", ""))
                job.tool = LABEL.get(_tool(b.get("name", "")), "Working")
    elif kind == "user":
        for b in _blocks((ev.get("message") or {}).get("content")):
            if b.get("type") == "tool_result" and job._calls.get(b.get("tool_use_id", "")) == "propose_change" \
                    and not b.get("is_error"):
                c = b.get("content")
                raw = c if isinstance(c, str) else "".join(x.get("text", "") for x in _blocks(c))
                try:
                    p = json.loads(raw)
                except ValueError:
                    continue
                if isinstance(p, dict) and p.get("kind") in ("names", "add"):
                    job.proposals.append({**p, "id": uuid.uuid4().hex[:12], "state": "proposed"})
        job.tool = None
    elif kind == "result":
        job._result = ev.get("result") or ""
        if ev.get("is_error") or (ev.get("subtype") not in (None, "success")):
            job.error = job._result or str(ev.get("subtype") or "error")
            job.signed_out = any(s in job.error.lower() for s in SIGNED_OUT)


# ---------- running ----------
_lock = threading.Lock()
_jobs: dict[str, Job] = {}
_current: Optional[Job] = None
finish: Callable[[Job, str], None] = lambda job, final: None  # set by api_assistant: stores the answer


def busy() -> Optional[Job]:
    return _current if _current is not None and _current.status == "running" else None


def get(job_id: str) -> Optional[Job]:
    job = _jobs.get(job_id)
    if job is not None:
        job.seen = time.monotonic()
    return job


def start(conversation_id: str, prompt: str, session: Optional[str], fallback: str = "") -> Optional[Job]:
    """Starts a job, or returns None when one is already running. `fallback` is the prompt with the conversation
    so far, used when the CLI no longer has `session` (its config folder was reset)."""
    global _current
    with _lock:
        if busy():
            return None
        job = Job(conversation_id)
        _current = job
        _jobs[job.id] = job
        for k in [k for k, j in _jobs.items() if j.status != "running" and time.monotonic() - j.seen > 600]:
            del _jobs[k]
    threading.Thread(target=_run, args=(job, prompt, session, fallback), daemon=True).start()
    return job


def cancel(job: Job) -> None:
    job.stop = True


def _kill(proc) -> None:
    """The CLI and the tool server it started (its own process group, start_new_session)."""
    try:
        if isinstance(proc, subprocess.Popen):
            os.killpg(proc.pid, signal.SIGKILL)
        else:
            proc.kill()
    except OSError:
        pass


def _watch(job: Job, proc) -> None:
    limit = timeout()
    while proc.poll() is None:
        now = time.monotonic()
        if job.stop or now - job.seen > IDLE or now - job.started > limit:
            job.timed_out = now - job.started > limit
            job.stop = True
            _kill(proc)
            return
        time.sleep(0.25)


def _once(job: Job, prompt: str, session: Optional[str]) -> tuple[int, str]:
    proc = spawn(argv(session), child_env(), workdir())
    threading.Thread(target=_watch, args=(job, proc), daemon=True).start()
    try:
        proc.stdin.write(prompt)
        proc.stdin.close()
    except (BrokenPipeError, OSError):
        pass
    for line in proc.stdout:
        try:
            ev = json.loads(line)
        except ValueError:
            continue
        if isinstance(ev, dict):
            feed(job, ev)
    rc = proc.wait()
    err = proc.stderr.read() if proc.stderr else ""
    return rc, err or ""


def _run(job: Job, prompt: str, session: Optional[str], fallback: str) -> None:
    """Runs the job to the end, stores the answer (finish), and only then marks it finished, so a poll that sees it
    finished finds the stored message too."""
    global _current
    final = "error"
    try:
        rc, err = _once(job, prompt, session)
        lost = session and not job.text() and "no conversation found" in f"{job.error or ''} {err}".lower()
        if lost and not job.stop:  # the CLI lost the session: start a new one with the conversation so far
            job.error, job.session = None, None
            rc, err = _once(job, fallback or prompt, None)
        if job.stop:
            final = "stopped"
            job.error = "Ask took too long and stopped." if job.timed_out else None
        elif job.error or (rc != 0 and not job.text()):
            low = f"{job.error or ''} {err}".lower()
            job.signed_out = job.signed_out or any(s in low for s in SIGNED_OUT)
            job.error = "Ask isn't signed in on the server." if job.signed_out else "Ask couldn't answer. Try again."
        else:
            final = "done"
            if not job.text() and job._result:
                job.parts.append(job._result.strip())
    except Exception:  # the CLI missing since the check, a pipe error: say so instead of spinning forever
        job.error = "Ask couldn't start on the server."
    finally:
        if final != "stopped":
            job.partial = ""
        job.tool = None
        try:
            finish(job, final)
        finally:
            job.status = final
            with _lock:
                if _current is job:
                    _current = None
