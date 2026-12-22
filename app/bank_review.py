"""Check-In writes and receipts share one SQLite transaction across the ledger and feed."""
import json
import uuid
from contextlib import contextmanager
from datetime import datetime, timezone

from fastapi import HTTPException

from . import bank, db, names, rules
from .entries import _remove
from .inputs import bad, whole


def conflict():
    raise HTTPException(409, {"errors": ["These bank rows or entries changed. Refresh and review them again."]})


@contextmanager
def writing(b, con):
    with bank.settling:
        con.execute("ATTACH DATABASE ? AS feed", (b.execute("PRAGMA database_list").fetchone()[2],))
        try:
            with con:
                con.execute("BEGIN IMMEDIATE")
                yield
        finally:
            con.execute("DETACH DATABASE feed")


def row_ids(raw):
    ids = raw.get("ids")
    if not isinstance(ids, list) or not ids:
        bad("Choose bank rows.")
    ids = [whole(i, "Bank row") for i in ids]
    if len(ids) != len(set(ids)) or len(ids) > 5000:
        bad("Choose up to 5,000 distinct bank rows.")
    return ids


def check(versions, item):
    if not isinstance(versions, dict) or versions.get(str(item["id"])) != item["version"]:
        conflict()


def decide(con, bid, tid, how):
    if not con.execute("UPDATE feed.txns SET status=?,txn_id=?,how=?,decided_at=? WHERE id=? AND status='new'",
                       ("linked" if tid else "ignored", tid, how, datetime.now(timezone.utc).isoformat(), bid)).rowcount:
        conflict()


def _state(con, ids, created):
    marks = ",".join("?" * len(ids))
    where = f"t.id IN ({marks})"
    if created:
        where += f" OR t.txn_id IN ({','.join('?' * len(created))})"
    return names.digest([dict(r) for r in con.execute(
        "SELECT t.*,a.tally_account_id FROM feed.txns t JOIN feed.accounts a ON t.account_id=a.id "
        f"WHERE {where} ORDER BY t.id", (*ids, *created))])


def receipt(con, ids, created, rule=None, past=None):
    key = uuid.uuid4().hex
    receipt = {"ids": ids, "created": created, "rule": rule, "past": past,
               "entries": names.digest(names.snapshots(con, created)), "rows": _state(con, ids, created)}
    db.set_setting(con, f"internal:bank_review:{key}", json.dumps(receipt))
    return key


def undo(con, operation):
    key = f"internal:bank_review:{operation}"
    row = con.execute("SELECT value FROM settings WHERE key=?", (key,)).fetchone()
    if not row:
        conflict()
    saved = json.loads(row[0])
    ids, created = saved["ids"], saved["created"]
    if (_state(con, ids, created) != saved["rows"]
            or names.digest(names.snapshots(con, created)) != saved["entries"]):
        conflict()
    rules.restore(con, saved["rule"])
    if saved["past"]:
        names.revert(con, saved["past"], commit=False, strict=True)
    if created:
        _remove(con, created, commit=False)
    con.executemany("UPDATE feed.txns SET status='new', txn_id=NULL, how='review', decided_at=NULL WHERE id=?",
                    [(bid,) for bid in ids])
    con.execute("DELETE FROM settings WHERE key=?", (key,))
    return {"count": len(ids)}
