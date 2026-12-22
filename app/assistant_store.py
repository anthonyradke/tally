"""Ask's conversations in the ledger database (tables in migrate.py): messages, the change cards the assistant
proposed, and applying a card through the same code as the app's own routes (/names/apply, /transactions), with
Undo from the `before` it kept. A deleted conversation stays a day for Undo."""
from __future__ import annotations
import json
import threading
import uuid
from datetime import datetime, timedelta, timezone
from typing import Optional
from fastapi import HTTPException

from . import assistant_tools, bank, names, provenance, service
from .entries import _parse, _remove, _write

KEEP_DELETED = timedelta(days=1)
_applying = threading.Lock()  # two quick taps on Apply would otherwise both run, and the second's `before` be wrong


def now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def create(con, title: str) -> str:
    cid = uuid.uuid4().hex[:16]
    t = now()
    con.execute("INSERT INTO assistant_conversations(id, title, created_at, updated_at) VALUES(?,?,?,?)",
                (cid, title, t, t))
    return cid


def find(con, cid: str, deleted: bool = False):
    row = con.execute("SELECT * FROM assistant_conversations WHERE id=?", (cid,)).fetchone()
    if row is None or (row["deleted_at"] and not deleted):
        raise HTTPException(404, {"errors": ["That conversation is gone."]})
    return row


def add(con, cid: str, role: str, text: str, error: Optional[str] = None, work: Optional[dict] = None,
        cited: Optional[list[dict]] = None) -> int:
    """A message; an answer keeps its work log (`work`: its tool calls and how long it took), a question the
    entries it was asked about (`cited`, as the ledger had them then)."""
    t = now()
    mid = con.execute("INSERT INTO assistant_messages(conversation_id, role, text, error, created_at, work, cited) "
                      "VALUES(?,?,?,?,?,?,?)", (cid, role, text, error, t, json.dumps(work) if work else None,
                                                json.dumps(cited) if cited else None)).lastrowid
    con.execute("UPDATE assistant_conversations SET updated_at=? WHERE id=?", (t, cid))
    return mid


def propose(con, cid: str, mid: int, proposals: list[dict]) -> None:
    for p in proposals:
        body = {k: v for k, v in p.items() if k not in ("id", "state")}
        con.execute("INSERT INTO assistant_proposals(id, conversation_id, message_id, body, updated_at) VALUES(?,?,?,?,?)",
                    (p["id"], cid, mid, json.dumps(body), now()))


def _card(r) -> dict:
    card = {**json.loads(r["body"]), "id": r["id"], "state": r["state"]}
    if r["state"] == "applied" and r["before"] and card.get("kind") == "accept":
        outcome = json.loads(r["before"])
        count = outcome.get("count", len(outcome["actions"]))
        skipped = outcome.get("skipped_ids", [])
        card.update(proposed_count=card["count"], count=count, skipped=card["count"] - count, skipped_ids=skipped)
        if card["skipped"]:
            card.update(title=f"Added {count} of {card['proposed_count']}", detail=f"{card['skipped']} skipped")
    return card


def messages(con, cid: str) -> list[dict]:
    cards: dict[int, list] = {}
    for r in con.execute("SELECT * FROM assistant_proposals WHERE conversation_id=? ORDER BY rowid", (cid,)):
        cards.setdefault(r["message_id"], []).append(_card(r))
    return [{"id": r["id"], "role": r["role"], "text": r["text"], "error": r["error"], "created_at": r["created_at"],
             "proposals": cards.get(r["id"], []), "work": json.loads(r["work"]) if r["work"] else None,
             "cited": json.loads(r["cited"]) if r["cited"] else []}
            for r in con.execute("SELECT * FROM assistant_messages WHERE conversation_id=? ORDER BY id", (cid,))]


def conversation(con, cid: str) -> dict:
    c = find(con, cid)
    return {"id": c["id"], "title": c["title"], "created_at": c["created_at"], "updated_at": c["updated_at"],
            "messages": messages(con, cid)}


def listing(con) -> list[dict]:
    """Newest first, each with its last message as a preview. Conversations deleted over a day ago go for good."""
    cutoff = (datetime.now(timezone.utc) - KEEP_DELETED).isoformat(timespec="seconds")
    old = [r[0] for r in con.execute("SELECT id FROM assistant_conversations WHERE deleted_at < ?", (cutoff,))]
    for cid in old:
        for table in ("assistant_proposals", "assistant_messages"):
            con.execute(f"DELETE FROM {table} WHERE conversation_id=?", (cid,))  # a constant, never input
        con.execute("DELETE FROM assistant_conversations WHERE id=?", (cid,))
    if old:
        con.commit()
    rows = con.execute(
        "SELECT c.*, (SELECT COALESCE(NULLIF(m.text, ''), m.error, '') FROM assistant_messages m "
        "WHERE m.conversation_id = c.id ORDER BY m.id DESC LIMIT 1) AS last "
        "FROM assistant_conversations c WHERE c.deleted_at IS NULL ORDER BY c.updated_at DESC, c.rowid DESC")
    return [{"id": r["id"], "title": r["title"], "created_at": r["created_at"], "updated_at": r["updated_at"],
             "preview": (r["last"] or "")[:160]} for r in rows]


def remove(con, cid: str, back: bool = False) -> None:
    find(con, cid, deleted=True)
    con.execute("UPDATE assistant_conversations SET deleted_at=? WHERE id=?", (None if back else now(), cid))
    con.commit()


def transcript(con, cid: str, limit: int = 12) -> str:
    """The conversation so far as text, for a new session when the CLI no longer has the old one."""
    rows = [r for r in messages(con, cid) if r["text"]][-limit:]
    about = lambda r: f" (about entries {', '.join(str(e['id']) for e in r['cited'])})" if r["cited"] else ""
    return "\n\n".join(f"{'Me' + about(r) if r['role'] == 'user' else 'You'}: {r['text']}" for r in rows)


# ---------- applying a card ----------

def _proposal(con, cid: str, pid: str):
    find(con, cid)
    row = con.execute("SELECT * FROM assistant_proposals WHERE id=? AND conversation_id=?", (pid, cid)).fetchone()
    if row is None:
        raise HTTPException(404, {"errors": ["That suggestion is gone."]})
    return row


def _mark(con, pid: str, state: str, before) -> None:
    written = con.execute("UPDATE assistant_proposals SET state=?, before=?, updated_at=? "
                          "WHERE id=? AND (state='applied')=?",
                          (state, json.dumps(before) if before is not None else None, now(), pid, state == "undone"))
    if not written.rowcount:
        raise names._changed("This card changed. Refresh the conversation.")


def apply(con, cid: str, pid: str) -> dict:
    """Makes the change a card proposed, through the route's own code, which checks it again against the ledger
    as it is now. Returns the card and `before`."""
    with _applying, bank.settling, con:
        con.execute("BEGIN IMMEDIATE")
        row = _proposal(con, cid, pid)
        if row["state"] == "applied":
            raise HTTPException(409, {"errors": ["That's already done."]})
        body = json.loads(row["body"])
        if body.get("kind") == "names":
            ids = body["ids"]
            versions = names.snapshots(con, ids)
            if not versions:
                raise HTTPException(404, {"errors": ["Those entries are gone."]})
            if (body.get("plan_hash") != names.digest(versions)
                    or (body.get("merchant_id") and set(assistant_tools._same(
                        con, service.load(con), body["merchant_id"])) != set(ids))):
                raise names._changed("The entries changed. Ask for a fresh preview.")
            r = names.apply(con, ids, body.get("what"), body.get("category_id"), commit=False)
            before, count = r["before"], r["count"]
        elif body.get("kind") in ("answer", "accept"):
            from .assistant_checkin import apply as answer
            con.commit()  # Check-In attaches the feed before taking its write lock
            before, count = answer(con, body, pid)
        elif body.get("kind") == "add":
            entry = {k: body.get("entry", {}).get(k) for k in ("date", "what", "category_id", "from_id", "to_id",
                                                                "amount", "note")}
            t, meta = _parse(entry)
            st = service.load(con)
            if (t.category_id not in st.cat or t.from_id in st.hidden or t.to_id in st.hidden
                    or not con.execute("SELECT 1 FROM categories WHERE id=? AND active=1", (t.category_id,)).fetchone()
                    or [assistant_tools._entry(st, t)] != body.get("entries")):
                raise names._changed("The accounts or category changed. Ask for a fresh preview.")
            tid = _write(st, t, meta)
            provenance.mark(con, [tid], provenance.OWNER)
            before, count = {"id": tid, "applied": names.snapshots(con, [tid])[tid]["version"]}, 1
        else:
            raise HTTPException(422, {"errors": ["Tally can't apply that."]})
        if body["kind"] not in ("answer", "accept"):
            _mark(con, pid, "applied", before)
        return {"ok": True, "count": count, "before": before, "proposal": _card(_proposal(con, cid, pid))}


def undo(con, cid: str, pid: str) -> dict:
    """Check the applied snapshot before reverting the card or deleting an added entry."""
    with _applying, bank.settling, con:
        con.execute("BEGIN IMMEDIATE")
        row = _proposal(con, cid, pid)
        if row["state"] != "applied" or not row["before"]:
            raise HTTPException(409, {"errors": ["There's nothing to undo."]})
        body, before = json.loads(row["body"]), json.loads(row["before"])
        if body.get("kind") == "names":
            count = names.revert(con, before, commit=False, strict=True)["count"]
        elif body.get("kind") in ("answer", "accept"):
            from .assistant_checkin import undo as unanswer
            con.commit()
            count = unanswer(con, before, pid)
        else:
            tid = before["id"]
            current = names.snapshots(con, [tid]).get(tid)
            if not current or current["version"] != before.get("applied"):
                raise names._changed("That entry changed since it was added. Review it before deleting.")
            count = len(_remove(con, [tid], commit=False))
        if body["kind"] not in ("answer", "accept"):
            _mark(con, pid, "undone", None)
        return {"ok": True, "count": count, "proposal": _card(_proposal(con, cid, pid))}
