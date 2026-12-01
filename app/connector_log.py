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


def plan_hash(row_id: int, over: dict, ids: list[int], amount: int) -> str:
    """What an answer would do, as a hash: the bank row (and its amount), the entry's fields and the exact past
    entries "same for all" would change. A dry run returns it; a real answer with `expect_hash` must match it."""
    plan = {"row_id": row_id, "amount": amount, "entry": over, "same_for_all_ids": sorted(set(ids))}
    return hashlib.sha256(json.dumps(plan, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def fix_hash(entry_id: int, what, category_id, rows: list[dict]) -> str:
    """What a fix would do, as a hash: the entry asked about, the new name and category, and every entry it would
    change exactly as it is now (so an edit, a deletion or another entry joining the merchant changes the hash)."""
    now = sorted([r["id"], r["what"], r["category_id"], r["date"], r["amount"], r["from_id"], r["to_id"]] for r in rows)
    plan = {"entry_id": entry_id, "what": what, "category_id": category_id, "entries": now}
    return hashlib.sha256(json.dumps(plan, sort_keys=True, separators=(",", ":")).encode()).hexdigest()
