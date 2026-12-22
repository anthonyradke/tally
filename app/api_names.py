"""Names across the ledger: renaming or moving every entry from one merchant at once (names.py), and Settings ›
Cleanup (cleanup.py). Works with or without bank sync: without it, a merchant is its entries' name."""
from __future__ import annotations
from fastapi import APIRouter
from . import bank, cleanup as cleanup_list, names, service
from .api import Body, Con
from .inputs import bad, text

router = APIRouter(prefix="/api/names")


def _with_bank(fn, *a):
    b = names.bank_db()
    try:
        return fn(b, *a)
    finally:
        if b is not None:
            b.close()


@router.get("/same/{txn_id}")
def same(txn_id: int, con: Con):
    """The other entries from the same merchant as this one, as it is now: {"ids", "count", "label"}. The app asks
    before an edit, then sends these ids to /apply with the new name or category."""
    return _with_bank(lambda b: names.same(con, b, service.load(con), txn_id))


@router.post("/apply")
def apply(b: Body, con: Con):
    """Body: {"ids": [...], "what"?: str, "category_id"?: int}: every one of them gets that name and/or category, in
    one transaction, each checked against the category's From/To rules. Returns {"count", "before"}; Undo is
    {"action": "revert", "rows": before}."""
    with bank.settling, con:
        con.execute("BEGIN IMMEDIATE")
        if b.get("action") == "revert":
            return names.undo_receipt(con, b.get("rows"))
        if "suggestion_id" in b or "plan_hash" in b or b.get("action") == "cleanup":
            suggestion = next((s for s in cleanup(con) if s["id"] == b.get("suggestion_id")), None)
            if (not suggestion or b.get("plan_hash") != suggestion["plan_hash"] or b.get("ids") != suggestion["ids"]
                    or b.get("category_id") != suggestion["fix"].get("category_id")
                    or ("what" in suggestion["fix"]) != (b.get("what") is not None)):
                raise names._changed("This suggestion changed. Refresh Cleanup and review it again.")
        return names.receipt(con, b.get("ids"), b.get("what"), b.get("category_id"))


@router.get("/cleanup")
def cleanup(con: Con):
    """Suggestions over the whole ledger (cleanup.py), dismissed ones left out. Each: {"id", "kind": "names" | "weak" |
    "split", "title", "detail", "count", "ids", "raw", "fix": {"what"} | {"category_id"}, "names"?}."""
    if con.in_transaction:
        return _with_bank(lambda b: cleanup_list.cleanup(con, b, service.load(con)))
    with bank.settling, con:
        con.execute("BEGIN")
        return _with_bank(lambda b: cleanup_list.cleanup(con, b, service.load(con)))


@router.post("/cleanup/dismiss")
def dismiss(b: Body, con: Con):
    """Body: {"id": suggestion id, "back"?: true}. `back` brings a dismissed one back (its Undo)."""
    sid = text(b.get("id"), "Suggestion", 4000)
    if not sid:
        bad("Which suggestion?")
    names.dismiss(con, sid, back=b.get("back") is True)
    return {"ok": True}
