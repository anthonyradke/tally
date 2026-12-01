"""One merchant, one name. Renaming or moving every entry from a merchant at once (`siblings`, `apply`, `revert`),
and the suggestions dismissed from the Cleanup list (cleanup.py).

A merchant is recognised by its bank rows' keys (bank_names.keys): two entries are from the same merchant when bank
rows paired with them share a key. Entries typed by hand have no bank row, so the same name in the same category
counts as well. Nothing here is stored except the suggestions you dismiss (`name_dismissed`, migrate.py)."""
from __future__ import annotations
import os
from dataclasses import replace
from typing import Iterable, Optional
from fastapi import HTTPException

from . import bank, provenance, service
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
    want = {whole(i, "id") for i in raw_ids[:5000]}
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
    if c is not None:
        errs = sorted({e for t in rows for e in validate(replace(t, category_id=c.id), c.type, st.acct)})
        if errs:
            raise HTTPException(422, {"errors": [f"Can't move {'that entry' if len(rows) == 1 else 'these'} to "
                                                 f"{c.name} ({c.type}).", *errs]})
    return rows, name, c


def apply(con, raw_ids, what, category_id, commit: bool = True, identify: bool = False) -> dict:
    """Give every entry in `raw_ids` the name `what` and/or the category `category_id`, in one transaction (checked
    first by `check`). Returns `before` (each row's name and category as they were) for `revert`; `identify` adds
    each old category's name and type, which a strict `revert` needs to tell it is still the same category (the
    connector's answers and fixes). `commit=False` leaves the commit to the caller (the connector commits once)."""
    st = service.load(con)
    rows, name, c = check(st, raw_ids, what, category_id)
    before = [{"id": t.id, "what": t.what, "category_id": t.category_id} for t in rows]
    if identify:
        for x in before:
            x.update(category_name=st.cat[x["category_id"]].name, category_type=st.cat[x["category_id"]].type)
    for t in rows:
        con.execute("UPDATE transactions SET what=?, category_id=? WHERE id=?",
                    (name if name is not None else t.what, c.id if c is not None else t.category_id, t.id))
    provenance.mark(con, [t.id for t in rows], provenance.OWNER)
    if commit:
        con.commit()
    return {"ok": True, "count": len(rows), "before": before}


def _changed(msg: str = "It changed since (in the app or the bank). Undo it in the app.") -> HTTPException:
    return HTTPException(409, {"errors": [msg]})


def revert(con, raw, commit: bool = True, strict: bool = False) -> dict:
    """Undo for `apply`: each row's name and category back as `before` had them. A row deleted since, or edited so
    that its old category no longer fits, is left as it is. `commit=False` leaves the commit to the caller.

    `strict` (the connector's Undo of an answer or a fix): all or nothing. Every row must still be there and its old
    category must be the very same category (same id, name and type, so a deleted category whose id was handed to a
    new one is refused) and still fit; otherwise 409 and nothing is written. Every row is then written, or the
    whole transaction is rolled back with a 409; `count` is the number actually restored."""
    if not isinstance(raw, list) or not raw or not all(isinstance(x, dict) for x in raw):
        bad("rows must be a list.")
    st = service.load(con)
    entries = {t.id: t for t in st.txns}
    todo = []
    for x in raw:
        t = entries.get(whole(x.get("id"), "id"))
        c = st.cat.get(whole(x.get("category_id"), "Category"))
        if strict and ("category_name" not in x or "category_type" not in x):
            raise _changed("That was saved before Tally checked categories on Undo. Undo it in the app.")
        fits = t is not None and c is not None and not validate(replace(t, category_id=c.id), c.type, st.acct)
        if fits and strict:
            fits = x["category_name"] == c.name and x["category_type"] == c.type
        if not fits:
            if strict:
                raise _changed()
            continue
        todo.append((text(x.get("what"), "Name"), c.id, t.id))
    n = sum(con.execute("UPDATE transactions SET what=?, category_id=? WHERE id=?", row).rowcount for row in todo)
    if strict and n != len(raw):
        con.rollback()
        raise _changed()
    if commit:
        con.commit()
    return {"ok": True, "count": n}


# ---------- the Cleanup list ----------

def dismissed(con) -> set[str]:
    return {r[0] for r in con.execute("SELECT id FROM name_dismissed")}


def dismiss(con, sid: str, back: bool = False) -> None:
    if back:
        con.execute("DELETE FROM name_dismissed WHERE id=?", (sid,))
    else:
        con.execute("INSERT OR IGNORE INTO name_dismissed(id) VALUES(?)", (sid,))
    con.commit()
