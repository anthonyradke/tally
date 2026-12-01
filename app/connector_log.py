"""The connector's actions (table `connector_actions`, migrate.py): each answer with what its Undo needs, kept 30
days. Also where the answer limit is counted, so it holds across restarts."""
from __future__ import annotations
import json
import secrets
from datetime import datetime, timedelta, timezone
from typing import Optional

KEEP_DAYS = 30
ANSWERS_PER_HOUR = 60


def _now() -> datetime:
    return datetime.now(timezone.utc)


def _iso(t: datetime) -> str:
    return t.isoformat(timespec="seconds")


def purge(con) -> None:
    con.execute("DELETE FROM connector_actions WHERE created_at < ?", (_iso(_now() - timedelta(days=KEEP_DAYS)),))


def answers_last_hour(con) -> int:
    return con.execute("SELECT COUNT(*) FROM connector_actions WHERE kind='answer' AND created_at >= ?",
                       (_iso(_now() - timedelta(hours=1)),)).fetchone()[0]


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
        r = con.execute("SELECT * FROM connector_actions WHERE undone_at IS NULL AND created_at >= ? "
                        "ORDER BY created_at DESC, rowid DESC LIMIT 1", (cut,)).fetchone()
    else:
        r = con.execute("SELECT * FROM connector_actions WHERE id=? AND created_at >= ?", (action_id, cut)).fetchone()
    if r is None:
        return None
    return {"id": r["id"], "kind": r["kind"], "created_at": r["created_at"], "undone_at": r["undone_at"],
            "state": json.loads(r["state"])}


def undone(con, action_id: str) -> None:
    con.execute("UPDATE connector_actions SET undone_at=? WHERE id=?", (_iso(_now()), action_id))
