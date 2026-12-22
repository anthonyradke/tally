"""Catching up in Ask: the check-in's waiting rows for the assistant, and the two cards that answer them.

`checkin_list` reads the rows GET /api/bank/inbox lists (posted, on a connected account) on read-only connections,
shaped as the connector shows them (connector_read._row: Tally's guess, its question, similar past entries, bank text
in untrusted_* fields). Proposing writes nothing. Apply compares the reviewed
versions and uses the same attached bank transaction and Undo receipt as the app's Check-In."""
from __future__ import annotations
from contextlib import closing
from datetime import date
from typing import Any, Optional
from fastapi import HTTPException

from . import assistant_tools as tools, bank, bank_review, connector_log as log, connector_read as read, names, owes, service
from .engine import Txn, validate
from .entries import _in_range

BATCH = 30  # rows one "add as guessed" card takes at most
FITS = {"out": ("Spending", "Saving", "Loan", "Transfer"), "in": ("Money in", "Spending", "Transfer")}


def _inbox(con) -> tuple[Any, list[dict], dict, Any]:
    b = tools.bank_ro()
    if b is None:
        raise ValueError("This server doesn't connect to banks, so there's no check-in.")
    st = service.load(con)
    items = [x for x in bank.inbox(b, st) if not x["pending"]]
    raw = {r["id"]: r for r in b.execute("SELECT * FROM txns WHERE status='new' AND pending=0")}
    return st, items, raw, b


def checkin_list(con, limit: int = 20) -> dict:
    """The rows waiting in the check-in, oldest first so a catch-up goes in order, with Tally's guess for each."""
    try:
        st, items, raw, b = _inbox(con)
    except ValueError:
        return {"bank_sync": False, "count": 0, "rows": []}
    try:
        entries = {t.id: t for t in st.txns}
        by_key = names.linked(b, st)[0]
        todo = sorted((x for x in items if x["id"] in raw), key=lambda x: (x["authorized_date"] or x["date"], x["id"]))
        rows = [read._row(st, entries, by_key, raw[x["id"]], x) for x in todo[:max(1, min(int(limit), read.ROWS))]]
    finally:
        b.close()
    for item, row in zip(todo, rows, strict=False):
        row["can_add_as_guessed"] = item["eligible"]
    return {"bank_sync": True, "count": len(items), "shown": len(rows), "rows": rows,
            "owes_me_accounts": [read.cap(a.name) for a in owes.accounts(st)],
            "accounts": [read.cap(a.name) for a in st.accounts if a.id not in st.hidden], "untrusted": tools.UNTRUSTED}


# ---------- the body an answer sends (the check-in's Add), from the row as it is ----------

def _account(st, ref) -> int:
    a = tools._target(st, ref, "account")
    if a is None:
        raise ValueError("Name the other account.")
    return a.id


def body(con, st, item: dict, ask: dict) -> dict:
    """What api_bank._accept gets for this row: the name, and the category and accounts only where they aren't the
    guess. `ask`: what (name), category, other_account (a transfer's other side), lent_to (an owes-me account)."""
    g = item["guess"] or {}
    said = (ask.get("what") or "").strip()
    what = said or g.get("what")
    way = "out" if item["amount"] > 0 else "in"
    here = item["account_id"]
    if ask.get("lent_to") not in (None, ""):
        if ask.get("other_account") not in (None, ""):
            raise ValueError("Use lent_to or other_account, not both.")
        if way != "out":
            raise ValueError("Only money that went out can be lent.")
        acct = owes.find(st, ask["lent_to"])
        if acct is None:
            raise ValueError(f"No owes-me account called {ask['lent_to']!r}. "
                             f"The owes-me accounts are: {', '.join(a.name for a in owes.accounts(st)) or 'none'}.")
        cat = owes.lend_category(st, acct.id)
        if cat is None:
            raise ValueError("Record one loan in the app first, so Tally knows which category lending goes under.")
        return {"what": said or owes.lend_name(st, acct.id, cat), "category_id": cat, "from_id": here, "to_id": acct.id}
    if not what:
        raise ValueError("Give the entry a name.")
    from .api_connector import _category
    try:
        c = _category(con, st, ask.get("category") if ask.get("category") not in (None, "") else g.get("category_id"))
    except HTTPException:
        raise ValueError(f"No category called {ask.get('category')!r}. Use list_categories for the names.")
    if c.type not in FITS[way]:
        raise ValueError(f"{c.name} is {c.type}, which doesn't fit money going {way}.")
    over: dict = {"what": what}
    if c.id != g.get("category_id"):
        over["category_id"] = c.id
    other = ask.get("other_account")
    if other not in (None, ""):
        if c.type not in bank.MOVES:
            raise ValueError(f"{c.name} doesn't take another account.")
        o = _account(st, other)
        if o == here:
            raise ValueError("The other account can't be the row's own account.")
        over.update({"from_id": here, "to_id": o} if way == "out" else {"from_id": o, "to_id": here})
        over.setdefault("category_id", c.id)
    elif c.type == "Transfer" and not (g.get("from_id") and g.get("to_id")):
        raise ValueError(f"A transfer needs its other account: say where the money {'went' if way == 'out' else 'came from'}.")
    return over


def _shown(st, item: dict, over: dict) -> dict:
    """The entry the answer would make, as a card shows it (amounts as _accept works them out)."""
    g = item["guess"] or {}
    cid = over.get("category_id", g.get("category_id"))
    if "from_id" in over or "to_id" in over:
        f, t, amt = over.get("from_id"), over.get("to_id"), abs(item["amount"])
    elif "category_id" in over:
        here = item["account_id"]
        other = g.get("to_id") if g.get("from_id") == here else g.get("from_id")
        f, t, amt = bank.shape(st, cid, here, other, item["amount"])
    else:
        f, t, amt = g.get("from_id"), g.get("to_id"), g.get("amount")
    day = date.fromisoformat(item["authorized_date"] or item["date"])
    txn = Txn(None, day, over.get("what") or g.get("what") or "", cid, f, t, amt)
    if f in st.hidden or t in st.hidden or not st.con.execute(
            "SELECT 1 FROM categories WHERE id=? AND active=1", (cid,)).fetchone():
        raise ValueError("Pick a visible category and accounts.")
    if errors := validate(txn, st.cat[cid].type, st.acct):
        raise ValueError(" ".join(errors))
    _in_range(st, day)
    return tools._entry(st, txn)


# ---------- proposals (nothing written) ----------

def _waiting(items: list[dict], raw: dict, row_id: Any) -> dict:
    item = next((x for x in items if x["id"] == row_id), None) if isinstance(row_id, int) else None
    if item is None or row_id not in raw:
        raise ValueError(f"Row {row_id} isn't waiting in the check-in. Use checkin_list for the row_ids.")
    return item


def _version(item, shown, ids=()):
    return names.digest([item["version"], shown, ids])


def _past_fields(ask, over, item):
    """A name-only correction must leave earlier choices of category alone, and vice versa."""
    what = over.get("what") if (ask.get("what") or "").strip() else None
    category = over.get("category_id", item["guess"]["category_id"]) if ask.get("category") not in (None, "") else None
    return what, category


def propose_answer(con, summary: str, row_id: Any, what: Optional[str] = None, category: Any = None,
                   other_account: Any = None, lent_to: Any = None, same_for_all: bool = False) -> dict:
    st, items, raw, b = _inbox(con)
    b.close()
    item = _waiting(items, raw, row_id)
    ask = {"what": what, "category": category, "other_account": other_account, "lent_to": lent_to}
    over = body(con, st, item, ask)
    ids = list((item.get("same") or {}).get("ids") or []) if same_for_all else []
    if same_for_all and lent_to not in (None, ""):
        raise ValueError("Same for all doesn't go with money lent.")
    past = []
    if ids:
        past, rename, move = names.check(st, ids, *_past_fields(ask, over, item))
    e = _shown(st, item, over)
    lent = lent_to not in (None, "")
    title = f"{'Lent' if lent else 'File'} {e['what']}" + ("" if lent else f" as {e['category']}")
    detail = f"${abs(e['amount']):,.2f} · {e['to'] if lent else e['category']} · {_day(e['date'])}"
    if ids:
        detail += f" · {'renames' if rename else 'moves'} {len(ids)} past"
        if move:
            detail += f" to {move.name}"
    return {"kind": "answer", "row_id": item["id"], "ask": {k: v for k, v in ask.items() if v not in (None, "")},
            "past_ids": ids, "plan_hash": _version(item, e, ids),
            "same_for_all": same_for_all, "title": title, "summary": (summary or "").strip()[:300], "detail": detail,
            "count": 1 + len(ids), "entries": [dict(e, row_id=row_id), *[tools._entry(st, t) for t in past]]}


def propose_accept(con, summary: str, row_ids: Any) -> dict:
    if not isinstance(row_ids, list) or not row_ids:
        raise ValueError("Give the row_ids to add as guessed.")
    if len(row_ids) > BATCH:
        raise ValueError(f"One card adds {BATCH} rows at most. Split them.")
    st, items, raw, b = _inbox(con)
    b.close()
    shown, versions = [], {}
    for rid in dict.fromkeys(row_ids):
        item = _waiting(items, raw, rid)
        if not item["eligible"]:
            raise ValueError(f"Row {rid} has a question or no guess: ask about it, then answer it on its own.")
        entry = _shown(st, item, {})
        shown.append(dict(entry, row_id=rid))
        versions[str(rid)] = _version(item, entry)
    n = len(shown)
    return {"kind": "accept", "versions": versions, "row_ids": list(dict.fromkeys(row_ids)), "title": f"Add {n} as Tally guessed",
            "summary": (summary or "").strip()[:300], "detail": f"{n} {'entry' if n == 1 else 'entries'}",
            "count": n, "entries": shown}


def _day(iso: str) -> str:
    d = date.fromisoformat(iso)
    return f"{d:%b} {d.day}"


# ---------- Apply and Undo (on the server's own connections) ----------

def apply(con, card: dict, pid=None) -> tuple[dict, int]:
    """Validate the whole preview against one inbox before any entry can affect the next guess."""
    from . import api_bank, assistant_store
    from .api_connector import _bank

    with closing(_bank()) as b, bank_review.writing(b, con):
        st = service.load(con)
        items = {x["id"]: x for x in bank.inbox(b, st) if not x["pending"]}
        answer = card["kind"] == "answer"
        requested = [card["row_id"]] if answer else card["row_ids"]
        pending, skipped, claimed = [], [], set()
        past = None
        for rid in requested:
            item = items.get(rid)
            if answer:
                if not item:
                    bank_review.conflict()
                try:
                    over = body(con, st, item, card["ask"])
                    shown = _shown(st, item, over)
                except ValueError:
                    bank_review.conflict()
                ids = (item.get("same") or {}).get("ids", []) if card.get("same_for_all") else []
                if ids != card.get("past_ids") or _version(item, shown, ids) != card.get("plan_hash"):
                    raise names._changed("This answer or its past entries changed. Ask for a new preview.")
                if ids:
                    past = names.apply(con, ids, *_past_fields(card["ask"], over, item), commit=False)["before"]
            else:
                over = {}
                try:
                    current = _version(item, _shown(st, item, {})) if item and item["eligible"] else None
                except ValueError:
                    current = None
                if not current or rid in claimed or current != card.get("versions", {}).get(str(rid)):
                    skipped.append(rid)
                    continue
            g = bank.Guess(**item["guess"])
            pending.append((api_bank._bank_row(b, rid), over, g))
            claimed.add(rid)
            if g.pair_id:
                claimed.add(g.pair_id)
        if not pending:
            raise names._changed("Those rows changed. Ask for a fresh preview.")
        created = [api_bank._accept(b, st, row, over, g, attached=True) for row, over, g in pending]
        marks = ",".join("?" * len(created))
        linked = [r[0] for r in con.execute(f"SELECT id FROM feed.txns WHERE txn_id IN ({marks})", created)]
        op = bank_review.receipt(con, linked, created, past=past)
        count = len(created) + len(past or [])
        aid = log.record(con, "review", {"operation_id": op, "count": count}, source="ask")
        before = {"actions": [aid], "count": count, "skipped_ids": skipped}
        if pid:
            assistant_store._mark(con, pid, "applied", before)
        return before, count


def undo(con, before: dict, pid=None) -> int:
    """Restore the reviewed entries, their sources, bank decisions and the card together."""
    from . import assistant_store
    from .api_connector import _bank, _undo_answers

    with closing(_bank()) as b, bank.settling:
        actions = [log.find(con, aid, source="ask") for aid in reversed(before["actions"])]
        if not actions or any(a is None or a["undone_at"] for a in actions):
            raise names._changed("An answer is missing or already undone.")
        if all(a["kind"] == "answer" for a in actions):  # older conversations predate shared Check-In receipts
            count = sum(1 + r["restored"] for r in _undo_answers(b, con, actions))
            if pid:
                assistant_store._mark(con, pid, "undone", None)
            return count
        with bank_review.writing(b, con):
            count = 0
            for a in actions:
                if a["kind"] != "review":
                    bank_review.conflict()
                bank_review.undo(con, a["state"]["operation_id"])
                log.undone(con, a["id"])
                count += a["state"]["count"]
            if pid:
                assistant_store._mark(con, pid, "undone", None)
            return count
