"""Durable answers and Undo snapshots. Request throttling uses a process-local sliding window."""
from __future__ import annotations
import hashlib
import json
import secrets
import threading
import time
from collections import deque
from datetime import datetime, timedelta, timezone
from typing import Optional

KEEP_DAYS = 30
ANSWERS_PER_HOUR = 60  # answers and fixes together
REQUESTS_PER_HOUR = 600


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _iso(t: datetime) -> str:
    return t.isoformat(timespec="seconds")


def purge(con) -> None:
    con.execute("DELETE FROM connector_actions WHERE source='connector' AND created_at < ?", (_iso(_now() - timedelta(days=KEEP_DAYS)),))


def answers_last_hour(con) -> int:
    """Changes made through the connector, complete or not: answers (`answer`, `answer_partial`) and fixes."""
    return con.execute("SELECT COUNT(*) FROM connector_actions WHERE source='connector' AND kind IN ('answer', 'answer_partial', 'fix') "
                       "AND created_at >= ?", (_iso(_now() - timedelta(hours=1)),)).fetchone()[0]


_hits: deque[float] = deque()
_hits_lock = threading.Lock()


def hit(con=None) -> int:
    """Seconds until another request can run, or zero when admitted. No ledger writes."""
    with _hits_lock:
        now = time.monotonic()
        while _hits and _hits[0] <= now - 3600:
            _hits.popleft()
        if len(_hits) >= REQUESTS_PER_HOUR:
            return max(1, int(_hits[0] + 3600 - now) + 1)
        _hits.append(now)
        return 0


def partial(con, action_id: str) -> None:
    """An answer whose ledger side was saved but whose bank side wasn't: still counted, not undoable as is."""
    con.execute("UPDATE connector_actions SET kind='answer_partial' WHERE id=?", (action_id,))
    con.commit()


def set_state(con, action_id: str, state: dict) -> None:
    con.execute("UPDATE connector_actions SET state=? WHERE id=?", (json.dumps(state), action_id))
    con.commit()


def record(con, kind: str, state: dict, source: str = "connector") -> str:
    """Store an action (no commit) and return its id."""
    aid = "act_" + secrets.token_hex(8)
    con.execute("INSERT INTO connector_actions(id, kind, created_at, state, source) VALUES(?,?,?,?,?)",
                (aid, kind, _iso(_now()), json.dumps(state), source))
    return aid


def find(con, action_id: Optional[str], *, source: str = "connector") -> Optional[dict]:
    """Only the connector has implicit last-action Undo and a 30-day retention limit."""
    cut = _iso(_now() - timedelta(days=KEEP_DAYS))
    if action_id is None:
        r = con.execute("SELECT * FROM connector_actions WHERE source='connector' AND undone_at IS NULL AND kind IN ('answer', 'fix') "
                        "AND created_at >= ? ORDER BY created_at DESC, rowid DESC LIMIT 1", (cut,)).fetchone()
    else:
        r = con.execute("SELECT * FROM connector_actions WHERE id=? AND source=? AND (source='ask' OR created_at >= ?)",
                        (action_id, source, cut)).fetchone()
    if r is None:
        return None
    return {"id": r["id"], "kind": r["kind"], "created_at": r["created_at"], "undone_at": r["undone_at"],
            "state": json.loads(r["state"])}


def undone(con, action_id: str) -> None:
    con.execute("UPDATE connector_actions SET undone_at=? WHERE id=?", (_iso(_now()), action_id))


def last_touching(con, entry_ids: list[int], row_id: Optional[int] = None) -> Optional[str]:
    """The newest connector action (answer or fix, undone or not) that changed any of these entries or answered
    this bank row. It goes into a plan's hash, so a hash is good for one use: once its change is made (and even
    after it is undone) the same plan hashes differently and an old `expect_hash` no longer matches."""
    ids = sorted({int(i) for i in entry_ids})
    marks = ",".join("?" * len(ids)) or "NULL"
    r = con.execute(
        "SELECT a.id FROM connector_actions a WHERE a.kind IN ('answer', 'answer_partial', 'fix') AND ("
        f"json_extract(a.state, '$.txn_id') IN ({marks}) OR json_extract(a.state, '$.entry_id') IN ({marks}) "
        f"OR json_extract(a.state, '$.row_id') IS ? OR EXISTS (SELECT 1 FROM json_each(a.state, '$.before') j "
        f"WHERE json_extract(j.value, '$.id') IN ({marks}))) ORDER BY a.created_at DESC, a.rowid DESC LIMIT 1",
        [*ids, *ids, row_id if row_id is not None else -1, *ids]).fetchone()
    return r[0] if r else None


def hash_used(con, plan: str) -> bool:
    """Whether a change was already made with this plan hash (kept 30 days with its action)."""
    return con.execute("SELECT 1 FROM connector_actions WHERE json_extract(state, '$.plan_hash') = ?",
                       (plan,)).fetchone() is not None


def plan_hash(row_id: int, over: dict, ids: list[int], amount: int, last: Optional[str] = None) -> str:
    """What an answer would do, as a hash: the bank row (and its amount), the entry's fields, the exact past
    entries "same for all" would change and the last connector action on any of them (`last_touching`). A dry run
    returns it; a real answer with `expect_hash` must match it."""
    plan = {"row_id": row_id, "amount": amount, "entry": over, "same_for_all_ids": sorted(set(ids)), "last": last}
    return hashlib.sha256(json.dumps(plan, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def fix_hash(entry_id: int, what, category_id, rows: list[dict], last: Optional[str] = None) -> str:
    """What a fix would do, as a hash: the entry asked about, the new name and category, every entry it would
    change exactly as it is now (so an edit, a deletion or another entry joining the merchant changes the hash) and
    the last connector action on any of them (`last_touching`: a fix undone and asked again hashes differently)."""
    now = sorted([r["id"], r["what"], r["category_id"], r["date"], r["amount"], r["from_id"], r["to_id"]] for r in rows)
    plan = {"entry_id": entry_id, "what": what, "category_id": category_id, "entries": now, "last": last}
    return hashlib.sha256(json.dumps(plan, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
