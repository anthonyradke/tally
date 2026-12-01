"""Which phone builds have talked to the server, for phone build reminders (docs/connector-api.md, "Phone builds").

The app sends `X-Tally-App-Version` (its version, from ios/app.json) and `X-Tally-Build` (an id stamped into each
build by ios/app.config.js) on its requests. Only requests let in by the app's own token are recorded (auth.app_login:
never Plaid's webhook, and nothing on a server without a token), in
`app-seen.json` next to the database: per build id, the version and when it was first and last seen. Nothing
financial goes in it, and nothing else does either; a header that doesn't look right is ignored, never stored.
The file is written atomically (a temporary file renamed over it), when a build or version is new, and otherwise
at most once a minute. At most NEW_PER_HOUR new builds are taken an hour (a real phone makes one per install), so
even a leaked token can't churn the list. Entries read back from the file are checked field by field."""
from __future__ import annotations
import json
import os
import re
import tempfile
import logging
import threading
import time
from collections import deque
from datetime import datetime, timezone
from typing import Optional
from fastapi import Request

VERSION = re.compile(r"^\d{1,4}\.\d{1,4}\.\d{1,4}(?:-[0-9A-Za-z.]{1,20})?$")
BUILD = re.compile(r"^[0-9A-Za-z][0-9A-Za-z._-]{0,39}$")
KEEP = 20  # builds remembered, newest last seen first
EVERY = 60.0  # seconds between writes that only move `last_seen`
NEW_PER_HOUR = 5  # new build ids (or versions) taken per rolling hour

log = logging.getLogger("tally.app_seen")
_lock = threading.Lock()
_state: dict = {"path": None, "builds": {}, "written": 0.0, "new": deque()}


def path() -> str:
    return os.environ.get("TALLY_APP_SEEN") or os.path.join(
        os.path.dirname(os.path.abspath(os.environ.get("TALLY_DB", "data/tally.db"))), "app-seen.json")


def _now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def _stamp(v) -> bool:
    if not isinstance(v, str) or len(v) > 40:
        return False
    try:
        datetime.fromisoformat(v)
    except ValueError:
        return False
    return True


def _entry(b) -> Optional[dict]:
    """One build from the file, only if every field looks right; anything else in it is dropped."""
    if not isinstance(b, dict):
        return None
    bid, ver = b.get("build_id"), b.get("version")
    if not (isinstance(bid, str) and BUILD.match(bid) and isinstance(ver, str) and VERSION.match(ver)
            and _stamp(b.get("first_seen")) and _stamp(b.get("last_seen"))):
        return None
    return {"build_id": bid, "version": ver, "first_seen": b["first_seen"], "last_seen": b["last_seen"]}


def _read(p: str) -> dict:
    try:
        with open(p, encoding="utf-8") as f:
            raw = json.load(f)
    except (OSError, ValueError):
        return {}
    builds = raw.get("builds") if isinstance(raw, dict) else None
    if not isinstance(builds, list):
        return {}
    out = {}
    for b in builds[:KEEP]:
        e = _entry(b)
        if e is not None:
            out[e["build_id"]] = e
    return out


def _write(p: str, builds: dict) -> None:
    rows = sorted(builds.values(), key=lambda b: b["last_seen"], reverse=True)[:KEEP]
    builds.clear()
    builds.update({b["build_id"]: b for b in rows})
    body = {"schema": 1, "updated_at": _now(), "latest": rows[0] if rows else None,
            "builds": sorted(rows, key=lambda b: b["first_seen"])}
    d = os.path.dirname(p) or "."
    os.makedirs(d, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".app-seen-", dir=d)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(body, f, indent=1)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, 0o644)  # not secret: read by the reminder collector
        os.replace(tmp, p)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def headers(request: Request) -> Optional[tuple[str, str]]:
    v = request.headers.get("x-tally-app-version", "").strip()
    b = request.headers.get("x-tally-build", "").strip()
    if VERSION.match(v) and BUILD.match(b):
        return v, b
    return None


def note(version: str, build: str) -> None:
    """Record the build behind a request the app's token let in (main.py calls it off the event loop). Never fails
    the request: a full disk, a read-only data folder or a mangled file is logged and passed over."""
    try:
        seen(version, build)
    except Exception:
        log.warning("couldn't record the app build", exc_info=True)


def seen(version: str, build: str, now: Optional[float] = None) -> bool:
    """Returns whether the file was written."""
    now = time.time() if now is None else now
    p = path()
    with _lock:
        if _state["path"] != p:
            _state.update(path=p, builds=_read(p), written=0.0, new=deque())
        builds = _state["builds"]
        e = builds.get(build)
        stamp = _now()
        if e is None or e.get("version") != version:
            new = _state["new"]
            while new and now - new[0] >= 3600:
                new.popleft()
            if len(new) >= NEW_PER_HOUR:
                return False  # over the hour's new builds: ignored, the known ones stay
            new.append(now)
            builds[build] = {"build_id": build, "version": version, "first_seen": stamp, "last_seen": stamp}
        else:
            e["last_seen"] = stamp
            if now - _state["written"] < EVERY:
                return False
        _write(p, builds)
        _state["written"] = now
        return True
