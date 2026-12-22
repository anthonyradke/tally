"""POST /api/connector/entries/{id}/fix: give an entry that's already filed another name and/or category, and with
`same_for_all_from_merchant` the merchant's other entries too (docs/connector-api.md, "Fixing a filed entry").

It is the app's own edit with "Same for all": names.same finds the merchant's other entries as they are now (what
GET /api/names/same/{id} answers before an edit) and names.apply changes them in one transaction, after names.check
has checked every row against the new category's From/To rules (the check a bulk recategorize makes,
engine.validate). Undo is names.revert, through POST /api/connector/undo, only while nothing changed them since.

Narrower than the app on purpose: only Spending and Money in entries (named after a merchant), a category of the
same type (no income/spending flips; transfers, saving and loans stay in the app), never a split purchase's line,
never a deleted entry, at most FIX_MAX (50) entries, and never an amount, date, account or note.

A real fix runs in one write transaction (BEGIN IMMEDIATE) from its checks to its action, and its plan hash is good
for one use (connector_log.last_touching): after the fix, or its Undo, the same request hashes differently."""
from __future__ import annotations
import logging
from typing import Any, Optional
from fastapi import APIRouter, Depends, HTTPException

from . import bank, connector_log as log, connector_read as read, names, service
from .api import Con
from .api_connector import CATEGORY_MAX, NAME_MAX, _category
from .connector_input import Body, metered, only as _only, text as _str
from .entries import _full
from .inputs import bad

FIX_MAX = 50  # entries one fix may change (an answer's same_for_all keeps api_connector.SAME_MAX)

router = APIRouter(prefix="/api/connector", dependencies=[Depends(metered)])
logger = logging.getLogger("tally.connector")


def _gone(con, eid: int) -> HTTPException:
    if con.execute("SELECT 1 FROM deleted WHERE txn_id=?", (eid,)).fetchone():
        return HTTPException(409, {"errors": ["That entry was deleted. Restore it in the app first."]})
    return HTTPException(404, {"errors": ["No such entry."]})


def _split(con, ids: list[int]) -> set[int]:
    if not ids:
        return set()
    marks = ",".join("?" * len(ids))
    return {r[0] for r in con.execute(
        f"SELECT id FROM transactions WHERE split_group IS NOT NULL AND split_group != '' AND id IN ({marks})", ids)}


def _plan(con, b, eid: int, name: Optional[str], ref: Any, same_all: bool) -> dict:
    """Everything a fix checks, before anything is written: which entries change, to what, and the plan's hash."""
    st = service.load(con)
    entries = {t.id: t for t in st.txns}
    t = entries.get(eid)
    if t is None:
        raise _gone(con, eid)
    kind = st.cat[t.category_id].type
    if kind not in names.NAMED:
        bad(f"That entry is a {kind}; the connector only fixes spending and money in. Fix it in the app.")
    if _split(con, [eid]):
        bad("That entry is one line of a split purchase. Fix it in the app.")
    cat = _category(con, st, ref) if ref is not None else None
    if cat is not None and cat.type != kind:
        bad(f"{cat.name} ({cat.type}) doesn't fit a {kind} entry. Fix this one in the app.")
    others = names.same(con, b, st, eid)["ids"] if same_all else []
    skipped = _split(con, others)  # a split purchase's lines are left alone, as above
    ids = [eid, *[i for i in others if i not in skipped]]
    if len(ids) > FIX_MAX:
        raise HTTPException(422, {"errors": [f"That would change {len(ids)} entries; the connector stops at "
                                             f"{FIX_MAX}. Use the app for this one."]})
    odd = sorted({st.cat[entries[i].category_id].type for i in ids} - ({cat.type} if cat else set(names.NAMED)))
    if odd:
        bad(f"Some of the merchant's entries are {', '.join(odd)}; fix those in the app, or leave out "
            "same_for_all_from_merchant.")
    new_cat = cat.id if cat else None
    every = ids
    ids = [i for i in ids if (name is not None and entries[i].what != name)
           or (new_cat is not None and entries[i].category_id != new_cat)]
    if not ids:
        bad("Nothing would change: those entries already have that name and category.")
    names.check(st, ids, name, new_cat)  # the checks names.apply makes (From/To rules), on every row
    now = _full(con, ids)
    return {"st": st, "ids": ids, "now": now, "skipped": len(skipped), "cat": cat,
            "already": eid not in ids,  # the asked entry has that name and category already; the rest still change
            "hash": names.digest([log.fix_hash(eid, name, new_cat, now, log.last_touching(con, [*every, eid])),
                                  names.snapshots(con, every)])}


def _side(st, what: str, category_id: int) -> dict:
    c = st.cat.get(category_id)
    return {"untrusted_name": read.cap(what), "category": c.name if c else None}


def _fix(con, b, eid: int, name: Optional[str], ref: Any, same_all: bool, dry_run: bool,
         expect: Optional[str]) -> dict:
    with bank.settling:  # the check-in's lock: a sync or an answer can't pair rows with these entries meanwhile
        if dry_run:  # a dry run writes nothing: only the request limit counts it
            p = _plan(con, b, eid, name, ref, same_all)
            st, cat = p["st"], p["cat"]
            said = read.bank_texts_of(b, p["ids"])
            items = [{"entry_id": r["id"], "date": r["date"], "amount": read.usd(r["amount"]),
                      "before": _side(st, r["what"], r["category_id"]),
                      "after": _side(st, name if name is not None else r["what"],
                                     cat.id if cat else r["category_id"]),
                      "untrusted_bank_text": said.get(r["id"])} for r in p["now"]]
            return {"dry_run": True, "entry_id": eid, "entry_already_set": p["already"],
                    "untrusted_name": read.cap(name), "category": cat.name if cat else None,
                    "entry_ids": sorted(p["ids"]), "count": len(p["ids"]), "skipped_split": p["skipped"],
                    "entries": items, "plan_hash": p["hash"]}
        if con.in_transaction:
            con.commit()  # only the request count (connector_input.metered) is open here
        con.execute("BEGIN IMMEDIATE")  # the checks, the plan and the writes see one ledger: nothing slips between
        try:
            log.purge(con)
            if log.answers_last_hour(con) >= log.ANSWERS_PER_HOUR:
                raise HTTPException(429, {"errors": ["That's the limit of 60 changes an hour. Try again later."]},
                                    headers={"Retry-After": "600"})
            p = _plan(con, b, eid, name, ref, same_all)
            st, cat = p["st"], p["cat"]
            if expect is not None and (expect != p["hash"] or log.hash_used(con, p["hash"])):
                raise HTTPException(409, {"errors": ["That fix would now change something else than its dry run "
                                                     "said (an entry was edited, added or removed, or that dry run "
                                                     "was used already). Run the dry run again."]})
            before = names.apply(con, p["ids"], name, cat.id if cat else None, commit=False,
                                 identify=True)["before"]
            after = _full(con, p["ids"])
            aid = log.record(con, "fix", {"entry_id": eid, "before": before, "after": after,
                                          "plan_hash": p["hash"]})
            con.commit()
        except BaseException:
            con.rollback()
            raise
        logger.info("connector fix %s: %d entries changed", aid, len(before))
    was = {x["id"]: x for x in before}
    changed = [{"entry_id": r["id"], "date": r["date"], "amount": read.usd(r["amount"]), "change": "fixed",
                "before": _side(st, was[r["id"]]["what"], was[r["id"]]["category_id"]),
                "after": _side(st, r["what"], r["category_id"])}
               for r in sorted(after, key=lambda r: r["id"] != eid)]
    return {"action_id": aid, "entry_id": eid, "count": len(changed), "changed": changed}


def undo_fix(con, a: dict) -> dict:
    """Undo of a fix (called by POST /api/connector/undo under the check-in's lock): a strict names.revert (all or
    nothing, each old category still the same category), only when every entry it changed is still exactly as the
    fix left it. Commits."""
    con.execute("BEGIN IMMEDIATE")
    s = a["state"]
    after = s["after"]
    now = {r["id"]: r for r in _full(con, [r["id"] for r in after])}
    if any(now.get(r["id"]) != r for r in after):
        raise HTTPException(409, {"errors": ["It changed since (in the app or the bank). Undo it in the app."]})
    try:
        restored = names.revert(con, s["before"], commit=False, strict=True)["count"]
        log.undone(con, a["id"])
        con.commit()
    except BaseException:
        con.rollback()
        raise
    logger.info("connector undo %s: %d entries restored", a["id"], restored)
    return {"undone": {"action_id": a["id"], "entry_id": s["entry_id"], "entry_removed": False,
                       "restored": restored, "back_in_checkin": []}}


@router.post("/entries/{entry_id}/fix")
def fix(entry_id: int, b: Body, con: Con):
    _only(b, {"name", "category", "same_for_all_from_merchant", "dry_run", "expect_hash"})
    dry = b.get("dry_run", False)
    if not isinstance(dry, bool):
        bad("dry_run is true or false.")
    expect = b.get("expect_hash")
    if expect is not None and (dry or not isinstance(expect, str) or len(expect) != 64
                               or not all(ch in "0123456789abcdef" for ch in expect)):
        bad("expect_hash is the plan_hash of a dry run (64 hex digits), sent without dry_run.")
    same_all = b.get("same_for_all_from_merchant", False)
    if not isinstance(same_all, bool):
        bad("same_for_all_from_merchant is true or false.")
    name = _str(b.get("name"), "name", NAME_MAX)
    if "name" in b and name is None:
        bad("name is empty.")
    ref = b.get("category")
    if ref is not None and (isinstance(ref, bool) or not isinstance(ref, (int, str))):
        bad("category is a category's name or id.")
    if isinstance(ref, str):
        ref = _str(ref, "category", CATEGORY_MAX, required=True)
    if name is None and ref is None:
        bad("A fix needs a new name, a new category, or both.")
    if not 1 <= entry_id < 2 ** 53:
        raise HTTPException(404, {"errors": ["No such entry."]})
    bcon = names.bank_db()
    try:
        return _fix(con, bcon, entry_id, name, ref, same_all, dry, expect)
    finally:
        if bcon is not None:
            bcon.close()
