"""Ask's live work log: what an answer is doing while it runs, as an ordered list of events the app polls.

Each event has an `id` and a `seq`. A change to an event (a tool finishing) sends it again with a new seq, so
`since(after)` hands the app only what changed since its last poll and the app merges by id. Kinds:
- tool: a ledger tool call with a short label made from its input ("Searching entries · Chipotle, Nov 2026"),
  status running | done | error | stopped, and start_ms/end_ms from the start of the answer;
- thinking: the model reasoning before it writes or calls a tool, with the same status and times;
- text: a stretch of answer text begins (the text itself is the job's `text`);
- proposal: propose_change returned a card;
- status: the answer started or finished.

Times are milliseconds from the start of the answer, not clock times, so the phone's clock never matters."""
from __future__ import annotations
import threading
import time
from datetime import date, timedelta
from functools import wraps
from typing import Any, Optional

BASE = {"search_entries": "Searching entries", "month_summary": "Month summary", "list_categories": "Reading categories",
        "list_accounts": "Reading accounts", "merchant_history": "Merchant history",
        "propose_change": "Proposing a change", "get_entries": "Reading the attached entries",
        "checkin_list": "Reading the check-in"}
PROPOSE = {"rename_merchant": "Proposing a rename", "add_entry": "Proposing a new entry",
           "answer_row": "Proposing an answer", "add_as_guessed": "Proposing to add as guessed"}
LONGEST = 64


def _day(s: Any) -> Optional[date]:
    try:
        return date.fromisoformat(str(s)[:10])
    except ValueError:
        return None


def _month(d: date) -> str:
    return f"{d:%b} {d.year}"


def _last(d: date) -> bool:
    return (d + timedelta(days=1)).month != d.month


def span(start: Any, end: Any) -> str:
    """A date range in few words: "Nov 2026", "Oct–Nov 2026", "Nov 1–15", "Oct 28 – Nov 3", "since Nov 1"."""
    a, b = _day(start), _day(end)
    if a and b:
        if a.day == 1 and _last(b) and b >= a:
            if (a.year, a.month) == (b.year, b.month):
                return _month(a)
            return f"{a:%b}–{_month(b)}" if a.year == b.year else f"{_month(a)} – {_month(b)}"
        if (a.year, a.month) == (b.year, b.month):
            return f"{a:%b} {a.day}–{b.day}" if a != b else f"{a:%b} {a.day}"
        return f"{a:%b} {a.day} – {b:%b} {b.day}"
    if a:
        return f"since {a:%b} {a.day}"
    if b:
        return f"until {b:%b} {b.day}"
    return ""


def _money(v: Any) -> str:
    try:
        x = float(v)
    except (TypeError, ValueError):
        return ""
    return f"${x:,.0f}" if x == int(x) else f"${x:,.2f}"


def label(name: str, args: Any) -> str:
    """What a tool call is doing, from its name and input."""
    head = BASE.get(name, "Working")
    if not isinstance(args, dict):  # the input hasn't arrived yet
        return head
    a = args
    bits: list[str] = []
    if name == "search_entries":
        bits = [str(a[k]).strip() for k in ("text", "category", "account") if a.get(k) not in (None, "")]
        when = span(a.get("start"), a.get("end"))
        lo, hi = _money(a.get("min_amount")), _money(a.get("max_amount"))
        bits += [when] if when else []
        bits += [f"{lo}–{hi}" if lo and hi else f"over {lo}" if lo else f"under {hi}"] if lo or hi else []
    elif name == "month_summary":
        d = _day(f"{a.get('month', '')}-01")
        bits = [_month(d) if d else "this month"]
    elif name == "merchant_history" and a.get("name"):
        bits = [str(a["name"]).strip()]
    elif name == "get_entries" and isinstance(a.get("ids"), list) and len(a["ids"]) == 1:
        head = "Reading the attached entry"
    elif name == "propose_change":
        head = PROPOSE.get(str(a.get("kind")), head)
        if a.get("kind") == "edit_entries":
            head = "Proposing a rename" if a.get("what") and not a.get("category") else \
                "Proposing a new category" if a.get("category") and not a.get("what") else head
    out = f"{head} · {', '.join(b for b in bits if b)}" if any(bits) else head
    return out if len(out) <= LONGEST else out[:LONGEST - 1].rstrip(" ,·") + "…"


def locked(method):
    @wraps(method)
    def guarded(self, *args, **kwargs):
        with self.lock:
            return method(self, *args, **kwargs)
    return guarded


class Work:
    def __init__(self, started: Optional[float] = None):
        self.lock = threading.RLock()  # shared with the owning Job
        self.on_event = None
        self.t0 = started if started is not None else time.monotonic()
        self.seq = 0
        self._events: dict[str, dict] = {}
        self._parts = 0
        self._thinks = 0
        self._think: Optional[str] = None  # the thinking row still running
        self.text_open = False
        self.end: Optional[int] = None  # set when the answer finished: its length

    @locked
    def ms(self) -> int:
        return self.end if self.end is not None else int((time.monotonic() - self.t0) * 1000)

    def _emit(self, ev: dict) -> dict:
        self.seq += 1
        ev = {**ev, "seq": self.seq}
        self._events[ev["id"]] = ev
        if self.on_event:
            self.on_event(ev)
        return ev

    @locked
    def since(self, after: int = 0) -> list[dict]:
        return sorted((e for e in self._events.values() if e["seq"] > after), key=lambda e: e["seq"])

    @locked
    def tools(self) -> list[dict]:
        return sorted((e for e in self._events.values() if e["kind"] == "tool"), key=lambda e: e["start_ms"])

    @locked
    def steps(self) -> list[dict]:
        """Tool calls and thinking, in the order they started."""
        return sorted((e for e in self._events.values() if e["kind"] in ("tool", "thinking")), key=lambda e: e["start_ms"])

    @locked
    def thinking(self) -> None:
        """The model started reasoning (one row until it writes or calls a tool)."""
        if self._think is None:
            self._think = f"think{self._thinks}"
            self._thinks += 1
            self._emit({"id": self._think, "kind": "thinking", "status": "running", "start_ms": self.ms(), "end_ms": None})

    def _thought(self, status: str = "done") -> None:
        if self._think is not None:
            self._emit({**self._events[self._think], "status": status, "end_ms": self.ms()})
            self._think = None

    @locked
    def running(self) -> Optional[str]:
        """The tool call running now, in words without its details (the `tool` older app builds show)."""
        now = [e for e in self.tools() if e["status"] == "running"]
        return BASE.get(now[-1]["name"], "Working") if now else None

    @locked
    def status(self, status: str) -> None:
        self._emit({"id": "status", "kind": "status", "status": status, "at_ms": self.ms()})

    @locked
    def text(self) -> None:
        """Text is being written: a new stretch begins unless one is already open."""
        if not self.text_open:
            self._thought()
            self.text_open = True
            self._emit({"id": f"text{self._parts}", "kind": "text", "part": self._parts, "at_ms": self.ms()})
            self._parts += 1

    @locked
    def tool(self, tid: str, name: str, args: Any = None) -> None:
        """A tool call starts, or its input arrived (the label gets its details)."""
        self.text_open = False
        self._thought()
        old = self._events.get(tid)
        if old is None:
            self._emit({"id": tid, "kind": "tool", "name": name, "label": label(name, args), "status": "running",
                        "start_ms": self.ms(), "end_ms": None})
        elif args and old["label"] != label(name, args):
            self._emit({**old, "label": label(name, args)})

    @locked
    def tool_done(self, tid: str, error: bool = False) -> None:
        old = self._events.get(tid)
        if old is not None and old["status"] == "running":
            self._emit({**old, "status": "error" if error else "done", "end_ms": self.ms()})

    @locked
    def proposal(self, pid: str, title: str) -> None:
        self._emit({"id": pid, "kind": "proposal", "title": title, "at_ms": self.ms()})

    @locked
    def finish_steps(self, final: str) -> None:
        """Tools still running when the answer ends stopped with it."""
        self._thought("done" if final == "done" else "stopped")
        for e in [e for e in self._events.values() if e["kind"] == "tool" and e["status"] == "running"]:
            self._emit({**e, "status": "error" if final == "error" else "stopped", "end_ms": self.ms()})
        self.end = self.ms()

    @locked
    def finish(self, final: str) -> None:
        self.finish_steps(final)
        self.status(final)

    @locked
    def record(self) -> dict:
        """What is kept with the stored answer: its steps (tool calls, and thinking as name "thinking") and how
        long it took."""
        keep = ("status", "start_ms", "end_ms")
        return {"tools": [{"name": e.get("name", "thinking"), "label": e.get("label", "Thought"), **{k: e[k] for k in keep}}
                          for e in self.steps()], "duration_ms": self.ms()}
