"""The connector's actions (table `connector_actions`, migrate.py): each answer and each fix of a filed entry with
what its Undo needs, kept 30 days. Also where the limits are counted, so they hold across restarts: changes (60 an
hour, answers and fixes together, from the actions) and every connector request (600 an hour, `connector_hits`: one
timestamp per request, kept an hour, nothing else)."""
from __future__ import annotations
import hashlib
import json
import secrets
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
    con.execute("DELETE FROM connector_actions WHERE created_at < ?", (_iso(_now() - timedelta(days=KEEP_DAYS)),))


def answers_last_hour(con) -> int:
    """Changes made through the connector, complete or not: answers (`answer`, `answer_partial`) and fixes."""
    return con.execute("SELECT COUNT(*) FROM connector_actions WHERE kind IN ('answer', 'answer_partial', 'fix') "
                       "AND created_at >= ?", (_iso(_now() - timedelta(hours=1)),)).fetchone()[0]


def hit(con) -> int:
    """Count one connector request (and commit it). Returns 0 when it may go on, else the seconds until the oldest
    request in the last hour drops out of the count."""
    now = _now()
    con.execute("DELETE FROM connector_hits WHERE at < ?", (_iso(now - timedelta(hours=1)),))
    n, oldest = con.execute("SELECT COUNT(*), MIN(at) FROM connector_hits").fetchone()
    if n >= REQUESTS_PER_HOUR:
        con.commit()
        wait = (datetime.fromisoformat(oldest) + timedelta(hours=1) - now).total_seconds()
        return max(1, int(wait) + 1)
    con.execute("INSERT INTO connector_hits(at) VALUES(?)", (_iso(now),))
    con.commit()
    return 0


def partial(con, action_id: str) -> None:
    """An answer whose ledger side was saved but whose bank side wasn't: still counted, not undoable as is."""
    con.execute("UPDATE connector_actions SET kind='answer_partial' WHERE id=?", (action_id,))
    con.commit()


def set_state(con, action_id: str, state: dict) -> None:
    con.execute("UPDATE connector_actions SET state=? WHERE id=?", (json.dumps(state), action_id))
    con.commit()


def record(con, kind: str, state: dict) -> str:
    """Store an action (no commit) and return its id."""
    aid = "act_" + secrets.token_hex(8)
    con.execute("INSERT INTO connector_actions(id, kind, created_at, state) VALUES(?,?,?,?)",
                (aid, kind, _iso(_now()), json.dumps(state)))
    return aid


def find(con, action_id: Optional[str]) -> Optional[dict]:
    """One action by id, or the newest one not undone yet; None when there's none (or it's past 30 days)."""
    cut = _iso(_now() - timedelta(days=KEEP_DAYS))
    if action_id is None:
        r = con.execute("SELECT * FROM connector_actions WHERE undone_at IS NULL AND kind IN ('answer', 'fix') "
                        "AND created_at >= ? ORDER BY created_at DESC, rowid DESC LIMIT 1", (cut,)).fetchone()
    else:
        r = con.execute("SELECT * FROM connector_actions WHERE id=? AND created_at >= ?", (action_id, cut)).fetchone()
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
