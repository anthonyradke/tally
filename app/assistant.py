"""Ask: the in-app assistant. Each question runs the model's official command-line client in print mode as a
subprocess, signed in with the owner's subscription through its own environment (an OAuth token variable and a
config folder, below); Tally never reads or handles that sign-in itself. The model gets no built-in tools: its only
tools are the read-only ledger tools of assistant_mcp.py. Changes it suggests come back as proposals the app shows
as cards (assistant_store.py).

A question is a job: POST starts it, GET streams or polls the text so far and the work
log of what it's doing (assistant_events.py, read from the stream by assistant_stream.py), only what changed since
the last poll. One job runs at a time. A job stops when it runs past TIMEOUT or when nobody has polled it for IDLE
seconds (the app was closed).

Settings (environment): TALLY_ASSISTANT_BIN (the CLI, default ~/.local/bin/claude), TALLY_ASSISTANT_MODEL,
TALLY_ASSISTANT_EFFORT (low/medium/high/xhigh/max), TALLY_ASSISTANT_TIMEOUT (seconds)."""
from __future__ import annotations
import asyncio
import contextlib
import json
import os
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
from typing import Callable, Optional

from .assistant_events import Work, locked
from .assistant_mcp import NAME, TOOLS
from .assistant_stream import SIGNED_OUT, feed

ROOT = Path(__file__).resolve().parent.parent
PROMPT = Path(__file__).with_name("assistant_prompt.md")
IDLE = 30.0  # seconds without a poll before a job is taken as abandoned
ALLOWED = [f"mcp__{NAME}__{t['name']}" for t in TOOLS]
# --tools "" already leaves none of these; denying them by name too means a CLI that ignored it still has none.
DENIED = ["Bash", "Read", "Write", "Edit", "MultiEdit", "NotebookEdit", "Glob", "Grep", "LS", "WebFetch", "WebSearch",
          "Task", "Agent", "TodoWrite", "KillShell", "BashOutput", "SlashCommand", "Skill", "ExitPlanMode"]
KEEP_ENV = ("PATH", "HOME", "USER", "LANG", "LC_ALL", "TZ", "CLAUDE_CONFIG_DIR", "CLAUDE_CODE_OAUTH_TOKEN",
            "HTTPS_PROXY", "HTTP_PROXY", "NO_PROXY", "SSL_CERT_FILE", "SSL_CERT_DIR")


def binary() -> str:
    return os.environ.get("TALLY_ASSISTANT_BIN") or os.path.expanduser("~/.local/bin/claude")


def model() -> str:
    return os.environ.get("TALLY_ASSISTANT_MODEL") or "claude-haiku-5-5"


EFFORTS = ("low", "medium", "high", "xhigh", "max")


def effort() -> str:
    value = (os.environ.get("TALLY_ASSISTANT_EFFORT") or "").strip().lower()
    return value if value in EFFORTS else "high"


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
            "--model", model(), "--effort", effort(), "--tools", "", "--allowedTools", ",".join(ALLOWED),
            "--disallowedTools", ",".join(DENIED), "--mcp-config", mcp_config(), "--strict-mcp-config",
            "--system-prompt", system_prompt(), "--permission-mode", "dontAsk", "--setting-sources", "",
            "--disable-slash-commands", *(["--resume", session] if session else [])]


def child_env() -> dict[str, str]:
    """Only what the CLI needs: Tally's own token and the bank keys stay out of it."""
    env = {k: os.environ[k] for k in KEEP_ENV if os.environ.get(k)}
    return {**env, "DISABLE_AUTOUPDATER": "1", "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"}


def workdir() -> str:
    """Parent for private per-job directories. Session loss falls back to the stored transcript."""
    return str(Path(os.environ.get("TALLY_DB", "data/tally.db")).resolve().parent)


def spawn(args: list[str], env: dict, cwd: str) -> subprocess.Popen:
    """Starts the CLI (tests replace this with a recorded transcript)."""
    return subprocess.Popen(args, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env,
                            cwd=cwd, text=True, errors="replace", bufsize=1, start_new_session=os.name == "posix")


@dataclass
class Job:
    conversation_id: str
    id: str = field(default_factory=lambda: uuid.uuid4().hex[:16])
    status: str = "running"  # running | done | error | stopped
    parts: list[str] = field(default_factory=list)
    partial: str = ""
    proposals: list[dict] = field(default_factory=list)
    session: Optional[str] = None
    error: Optional[str] = None
    signed_out: bool = False
    message_id: Optional[int] = None
    seen: float = field(default_factory=time.monotonic)
    started: float = field(default_factory=time.monotonic)
    stop: bool = False
    timed_out: bool = False
    work: Work = field(default_factory=Work)
    _calls: dict[str, str] = field(default_factory=dict)  # tool_use id -> tool name
    _texts: set = field(default_factory=set)  # (message id, text) already taken, so a repeated block isn't doubled
    _result: str = ""

    _stream: list[tuple[str, dict]] = field(default_factory=list)
    _last_text: str = ""
    _listeners: set = field(default_factory=set)
    worker: Optional[threading.Thread] = None

    @property
    def lock(self):
        return self.work.lock

    @locked
    def text(self) -> str:
        return "\n\n".join(p for p in [*self.parts, self.partial] if p.strip()).strip()

    def __post_init__(self) -> None:
        self.work.t0 = self.started
        self.work.on_event = self._work_event
        self.work.status("running")

    def _publish(self, kind: str, data: dict) -> None:
        # Append-only journal, unlike polling's latest version of each work row.
        self._stream.append((kind, data))
        for loop, wake in self._listeners:
            with contextlib.suppress(RuntimeError):  # a disconnected subscriber's loop closed
                loop.call_soon_threadsafe(wake.set)

    def _work_event(self, event: dict) -> None:
        if event["kind"] == "proposal":
            self._publish("proposal", self.proposals[-1])
        elif event["kind"] == "status" and event["status"] != "running":
            self._publish("error" if self.status == "error" else "done",
                          {"status": self.status, "message_id": self.message_id, "error": self.error, "text": self.text()})
        else:
            self._publish("work", event)

    @locked
    def publish_text(self) -> None:
        text = self.text()
        if text != self._last_text:
            # Normally only a delta. The CLI can replace a draft with different final wording.
            data = {"delta": text[len(self._last_text):]} if text.startswith(self._last_text) else {"replace": text}
            self._last_text = text
            # Polling always contains the full text. Count deltas so its cursor also works for SSE.
            self.work.seq += 1
            self._publish("text", data)

    async def stream(self, after: int):
        listener = (asyncio.get_running_loop(), asyncio.Event())
        _, wake = listener
        with self.lock:
            self._listeners.add(listener)
        try:
            while True:
                with self.lock:
                    self.seen = time.monotonic()
                    batch = self._stream[after:]
                    finished = self.status != "running"
                    wake.clear()
                for kind, data in batch:
                    after += 1
                    yield f"id: {after}\nevent: {kind}\ndata: {json.dumps(data)}\n\n"
                if finished:
                    break
                try:
                    await asyncio.wait_for(wake.wait(), timeout=min(IDLE / 3, 10))
                except TimeoutError:
                    yield ": keep-alive\n\n"
        finally:
            with self.lock:
                self._listeners.discard(listener)

    @locked
    def view(self, after: int = 0) -> dict:
        """The answer so far. Work rows and cards are replaced, never mutated after publication."""
        self.seen = time.monotonic()
        return {"id": self.id, "conversation_id": self.conversation_id, "status": self.status, "text": self.text(),
                "tool": self.work.running(), "proposals": list(self.proposals), "error": self.error,
                "message_id": self.message_id, "events": self.work.since(after), "seq": self.work.seq,
                "elapsed_ms": self.work.ms()}


# ---------- running ----------
_lock = threading.Lock()
_jobs: dict[str, Job] = {}
_current: Optional[Job] = None
finish: Callable[[Job, str], None] = lambda job, final: None  # set by api_assistant: stores the answer


def busy() -> Optional[Job]:
    with _lock:
        return _current


def get(job_id: str) -> Optional[Job]:
    with _lock:
        job = _jobs.get(job_id)
    if job is not None:
        with job.lock:
            job.seen = time.monotonic()
    return job


def start(conversation_id: str, prompt: str, session: Optional[str], fallback: str = "",
          commit: Callable[[], None] = lambda: None) -> Optional[Job]:
    """Claim the slot before committing the question. A refused chat rolls back with its request."""
    global _current
    with _lock:
        if _current is not None:
            return None
        job = Job(conversation_id)
        _current = job
        try:
            commit()
            for key, old in list(_jobs.items()):
                with old.lock:
                    if time.monotonic() - old.seen > 600 or len(_jobs) >= 64:
                        del _jobs[key]
            _jobs[job.id] = job
            job.worker = threading.Thread(target=_run, args=(job, prompt, session, fallback), daemon=True)
            job.worker.start()
        except BaseException:
            _current = None
            _jobs.pop(job.id, None)
            raise
    return job


def cancel(job: Job) -> None:
    with job.lock:
        job.stop = True


def shutdown() -> None:
    job = busy()
    if job:
        cancel(job)
        if job.worker:
            job.worker.join(timeout=5)


def _kill(proc) -> None:
    """Give the CLI and its tool server two seconds to exit before forcing the group down."""
    group = os.name == "posix" and isinstance(proc, subprocess.Popen)
    try:
        if group:
            os.killpg(proc.pid, signal.SIGTERM)
        elif hasattr(proc, "terminate"):
            proc.terminate()
        else:
            proc.kill()
            return
        until = time.monotonic() + 2
        while time.monotonic() < until:
            if proc.poll() is not None:
                if not group:
                    return
                os.killpg(proc.pid, 0)  # children may still own the pipes
            time.sleep(0.05)
        if group:
            os.killpg(proc.pid, signal.SIGKILL)
        else:
            proc.kill()
    except OSError:
        pass  # already gone


def _watch(job: Job, proc, finished: threading.Event) -> None:
    limit = timeout()
    while not finished.wait(0.1):
        if os.name == "posix" and isinstance(proc, subprocess.Popen) and proc.poll() is not None:
            _kill(proc)  # a child may still own stdout or stderr
            return
        with job.lock:
            now = time.monotonic()
            if not (job.stop or now - job.seen > IDLE or now - job.started > limit):
                continue
            job.timed_out = now - job.started > limit
            job.stop = True
        _kill(proc)
        return


def _once(job: Job, prompt: str, session: Optional[str], cwd: str) -> tuple[int, str]:
    proc = spawn(argv(session), child_env(), cwd)
    finished = threading.Event()
    err = ""

    def drain():
        nonlocal err
        if proc.stderr:
            for chunk in iter(lambda: proc.stderr.read(8192), ""):
                err = (err + chunk)[-65536:]

    reader = threading.Thread(target=drain, name="ask-stderr", daemon=True)
    watcher = threading.Thread(target=_watch, name="ask-watch", args=(job, proc, finished), daemon=True)
    out = proc.stdout
    try:
        reader.start()
        watcher.start()
        with contextlib.suppress(OSError):
            proc.stdin.write(prompt)
            proc.stdin.close()
        for line in out:
            try:
                ev = json.loads(line)
            except ValueError:
                continue
            if isinstance(ev, dict):
                feed(job, ev)
        rc = proc.wait()
        reader.join()
        return rc, err
    finally:
        finished.set()
        if watcher.ident is not None:
            watcher.join()
        if proc.poll() is None or (os.name == "posix" and isinstance(proc, subprocess.Popen)):
            # A tool server can outlive the CLI, even after a successful answer.
            _kill(proc)
            proc.wait()
        if reader.ident is not None:
            reader.join(timeout=2)
        for pipe in (proc.stdin, out, proc.stderr):
            if pipe is not None:
                with contextlib.suppress(OSError):
                    pipe.close()


def _run(job: Job, prompt: str, session: Optional[str], fallback: str) -> None:
    global _current
    final = "error"
    try:
        with tempfile.TemporaryDirectory(prefix="ask-", dir=workdir()) as cwd:
            rc, err = _once(job, prompt, session, cwd)
            with job.lock:
                lost = session and not job.stop and not job.text() and "no conversation found" in (
                    f"{job.error or ''} {err}".lower())
                if lost:
                    job.error, job.session = None, None
            if lost:
                rc, err = _once(job, fallback or prompt, None, cwd)
        with job.lock:
            if job.stop:
                final = "stopped"
                job.error = "Ask took too long and stopped." if job.timed_out else None
            elif job.error or (rc != 0 and not job.text()):
                low = f"{job.error or ''} {err}".lower()
                job.signed_out = job.signed_out or any(s in low for s in SIGNED_OUT)
                job.error = "Ask isn't signed in on the server." if job.signed_out else "Ask couldn't answer. Try again."
            else:
                final = "done"
                if not job.parts and (job._result or job.partial):
                    job.parts.append((job._result or job.partial).strip())
    except Exception:
        with job.lock:
            job.error = "Ask couldn't start on the server."
    finally:
        with job.lock:
            if final != "stopped":
                job.partial = ""
            job.publish_text()
            job.work.finish_steps(final)
        try:
            finish(job, final)
        except Exception:
            final = "error"
            with job.lock:
                job.error = "Ask couldn't save this answer."
        with _lock, job.lock:
            job.status = final
            job.work.status(final)
            if _current is job:
                _current = None
