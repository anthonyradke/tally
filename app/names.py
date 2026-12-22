"""One merchant, one name. Renaming or moving every entry from a merchant at once (`siblings`, `apply`, `revert`),
and the suggestions dismissed from the Cleanup list (cleanup.py).

A merchant is recognised by its bank rows' keys (bank_names.keys): two entries are from the same merchant when bank
rows paired with them share a key. Entries typed by hand have no bank row, so the same name in the same category
counts as well. Dismissals live in name_dismissed and bulk Undo receipts in connector_actions."""
from __future__ import annotations
import hashlib
import json
import os
from dataclasses import replace
from datetime import datetime, timedelta, timezone
from typing import Iterable, Optional
from fastapi import HTTPException

from . import bank, connector_log, provenance, service
from .bank_names import keys, weak
from .engine import validate
from .inputs import bad, opt_id, text, whole

NAMED = ("Spending", "Money in")  # types whose entries are named after a merchant (a transfer is named for its kind)


def bank_db():
    """The bank's database when this server has one (never creates it), else None."""
    path = os.environ.get("TALLY_BANK_DB", "data/bank.db")
    return bank.connect(path) if os.path.exists(path) else None


def linked(bcon, st, mapped=None) -> tuple[dict[str, set[int]], dict[int, list]]:
    """merchant key -> ids of the entries whose bank rows carry it, and entry id -> its paired bank rows. Payment
    rails (bank_unclear.rail) carry no merchant: two Venmo payments are two different things."""
    by_key: dict[str, set[int]] = {}
    rows: dict[int, list] = {}
    if bcon is None:
        return by_key, rows
    mapped = mapped if mapped is not None else bank._mapped(bcon, st)
    have = {t.id for t in st.txns}
    from .bank_unclear import rail
    for r in bcon.execute("SELECT * FROM txns WHERE status='linked' AND txn_id IS NOT NULL"):
        if r["txn_id"] in have and r["account_id"] in mapped:
            rows.setdefault(r["txn_id"], []).append(r)
            if rail(r):
                continue  # a Zelle line's key is the person's first name: not one merchant
            for k in keys(r):
                by_key.setdefault(k, set()).add(r["txn_id"])
    return by_key, rows


def siblings(entries: dict, by_key: dict[str, set[int]], ks: Iterable[str], what: str, cat: Optional[int]) -> list[int]:
    """Entries from the same merchant as something with merchant keys `ks`, named `what` in category `cat` now:
    those whose bank rows share a key and that are in the same category or under the same name, and those with the
    very same name in the same category. A merchant you file two ways (a subscription and a one-off) keeps the
    other way apart."""
    lw = (what or "").strip().lower()
    out = {i for k in ks for i in by_key.get(k, ()) if i in entries
           and (entries[i].category_id == cat or entries[i].what.strip().lower() == lw)}
    if lw:
        out |= {t.id for t in entries.values() if t.category_id == cat and t.what.strip().lower() == lw}
    return sorted(out)


def label(rows: list, what: str, places: Iterable[str] = ()) -> str:
    """What to call a merchant in "Same for all 7 from X": the bank's merchant name when it reads like one."""
    for r in rows:
        n = r["merchant"] or r["counterparty"]
        if n and not weak(n, places):
            return n
    return what


def move_name(st, cat_id, from_id, to_id) -> Optional[str]:
    """What to call a move between your own accounts whose bank text is shorthand ("ACH PMT"): a Credit Card
    Payment when a card is on either side of a transfer, else its category's name."""
    c = st.cat.get(cat_id)
    if c is None or c.type in NAMED:
        return None
    card = any(st.acct[a].kind == "card" for a in (from_id, to_id) if a in st.acct)
    return "Credit Card Payment" if card and c.type == "Transfer" else c.name


def same(con, bcon, st, txn_id: int) -> dict:
    """The other entries from the same merchant as entry `txn_id`, as it is now (asked before editing it)."""
    entries = {t.id: t for t in st.txns}
    t = entries.get(txn_id)
    if t is None:
        raise HTTPException(404)
    by_key, rows = linked(bcon, st)
    ks = [k for r in rows.get(txn_id, ()) for k in keys(r)]
    ids = [i for i in siblings(entries, by_key, ks, t.what, t.category_id) if i != txn_id]
    return {"ids": ids, "count": len(ids), "label": label(rows.get(txn_id, []), t.what)}


def check(st, raw_ids, what, category_id) -> tuple[list, Optional[str], object]:
    """The entries `apply` would change, the new name and the new category, after the checks it makes: each row is
    checked against the category's From/To rules, like a bulk recategorize. Writes nothing (the assistant's
    proposals use it on a read-only connection)."""
    if not isinstance(raw_ids, list) or not raw_ids:
        bad("Pick some entries.")
    want = {whole(i, "id") for i in raw_ids}
    name = text(what, "Name") if what is not None else None
    if what is not None and not name:
        bad("Type a name.")
    c = st.cat.get(opt_id(category_id, "Category") or 0) if category_id not in (None, "") else None
    if category_id not in (None, "") and c is None:
        bad("Pick a category.")
    if name is None and c is None:
        bad("Nothing to change.")
    rows = [t for t in st.txns if t.id in want]
    if not rows:
        raise HTTPException(404, {"errors": ["Those entries are gone. Pull to refresh."]})
    if len(rows) != len(want):
        raise _changed("Some entries are gone. Review the list again.")
    if c is not None:
        errs = sorted({e for t in rows for e in validate(replace(t, category_id=c.id), c.type, st.acct)})
        if errs:
            raise HTTPException(422, {"errors": [f"Can't move {'that entry' if len(rows) == 1 else 'these'} to "
                                                 f"{c.name} ({c.type}).", *errs]})
    return rows, name, c


def _changed(msg: str = "An entry changed. Review the entries again.") -> HTTPException:
    return HTTPException(409, {"errors": [msg]})


def digest(value) -> str:
    return hashlib.sha256(json.dumps(value, sort_keys=True, separators=(",", ":")).encode()).hexdigest()


def snapshots(con, ids) -> dict:
    """Full row fingerprints for previews and Undo, plus exact provenance (including absence)."""
    result = {}
    ids = list(ids)
    for start in range(0, len(ids), 500):
        part = ids[start:start + 500]
        marks = ",".join("?" * len(part))
        for r in con.execute("SELECT t.*, s.source, s.at FROM transactions t "
                             f"LEFT JOIN entry_source s ON s.txn_id=t.id WHERE t.id IN ({marks})", part):
            result[r["id"]] = {"version": digest(dict(r)), "source": [r["source"], r["at"]] if r["source"] else None}
    return result


def apply(con, raw_ids, what, category_id, commit: bool = True, identify: bool = False) -> dict:
    """Capture each old value and its provenance and fingerprint the result in the same transaction."""
    if not con.in_transaction:
        con.execute("BEGIN IMMEDIATE")
    st = service.load(con)
    rows, name, c = check(st, raw_ids, what, category_id)
    ids = [t.id for t in rows]
    old = snapshots(con, ids)
    before = []
    for t in rows:
        cat = st.cat[t.category_id]
        before.append({"id": t.id, "what": t.what, "category_id": t.category_id, "category_name": cat.name,
                       "category_type": cat.type, "source": old[t.id]["source"],
                       "rename": name is not None, "move": c is not None})
        con.execute("UPDATE transactions SET what=?, category_id=? WHERE id=?",
                    (name if name is not None else t.what, c.id if c is not None else t.category_id, t.id))
    provenance.mark(con, ids, provenance.OWNER)
    after = snapshots(con, ids)
    for x in before:
        x["applied"] = after[x["id"]]["version"]
    if commit:
        con.commit()
    return {"ok": True, "count": len(rows), "before": before}


def revert(con, raw, commit: bool = True, strict: bool = False) -> dict:
    """Undo server snapshots as a group, restoring only touched fields and their original ownership."""
    if not isinstance(raw, list) or not raw or not all(isinstance(x, dict) for x in raw):
        bad("rows must be a list.")
    if not con.in_transaction:
        con.execute("BEGIN IMMEDIATE")
    st = service.load(con)
    entries = {t.id: t for t in st.txns}
    strict = strict or any("applied" in x for x in raw)
    current = snapshots(con, [whole(x.get("id"), "id") for x in raw])
    todo = []
    for x in raw:
        t = entries.get(whole(x.get("id"), "id"))
        c = st.cat.get(whole(x.get("category_id"), "Category"))
        if strict:
            if "applied" not in x:
                raise _changed("That was saved before Tally checked Undo. Review it in the app.")
            if not t or current[t.id]["version"] != x["applied"] or not c or (
                    c.name != x["category_name"] or c.type != x["category_type"]):
                raise _changed()
        if not t or not c or validate(replace(t, category_id=c.id), c.type, st.acct):
            if strict:
                raise _changed()
            continue
        todo.append(x)
    for x in todo:
        fields = {}
        if x.get("rename", True):
            fields["what"] = x["what"]
        if x.get("move", True):
            fields["category_id"] = x["category_id"]
        sql = "UPDATE transactions SET " + ",".join(k + "=?" for k in fields) + " WHERE id=?"
        if con.execute(sql, (*fields.values(), x["id"])).rowcount != 1:
            con.rollback()
            raise _changed()
        if "source" in x:
            if x["source"] is None:
                con.execute("DELETE FROM entry_source WHERE txn_id=?", (x["id"],))
            else:
                con.execute("INSERT OR REPLACE INTO entry_source(txn_id,source,at) VALUES(?,?,?)",
                            (x["id"], *x["source"]))
    if commit:
        con.commit()
    return {"ok": True, "count": len(todo)}


def _receipt_rows(before, aid):
    return [{"id": x["id"], "what": x["what"], "category_id": x["category_id"], "action_id": aid} for x in before]


def receipt(con, ids, what, category_id) -> dict:
    """Keep the Undo authority on the server. Clients echo the before array as usual."""
    result = apply(con, ids, what, category_id, commit=False)
    cutoff = datetime.now(timezone.utc) - timedelta(days=connector_log.KEEP_DAYS)
    con.execute("DELETE FROM connector_actions WHERE source='names' AND created_at < ?",
                (cutoff.isoformat(timespec="seconds"),))
    aid = connector_log.record(con, "names", result, source="names")
    return {**result, "before": _receipt_rows(result["before"], aid), "action_id": aid}


def undo_receipt(con, rows):
    if not isinstance(rows, list) or not rows or not all(isinstance(x, dict) for x in rows):
        bad("rows must be a list.")
    aid = rows[0].get("action_id")
    action = connector_log.find(con, aid, source="names") if isinstance(aid, str) else None
    if not action or action["undone_at"]:
        raise _changed("This Undo is unavailable or already used.")
    before = action["state"]["before"]
    if rows != _receipt_rows(before, aid):
        raise _changed()
    result = revert(con, before, commit=False, strict=True)
    connector_log.undone(con, aid)
    return result


# ---------- the Cleanup list ----------

def dismissed(con) -> set[str]:
    return {r[0] for r in con.execute("SELECT id FROM name_dismissed")}


def dismiss(con, sid: str, back: bool = False) -> None:
    if back:
        con.execute("DELETE FROM name_dismissed WHERE id=?", (sid,))
    else:
        con.execute("INSERT OR IGNORE INTO name_dismissed(id) VALUES(?)", (sid,))
    con.commit()
