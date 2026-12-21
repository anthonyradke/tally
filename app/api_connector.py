"""/api/connector/*: the narrow API the assistant's connector service calls on this machine (docs/connector-api.md).
Login is connector_auth's (its own credential, loopback only); main.py sends these paths nowhere else.

Answers go through the same functions the app's check-in uses: the row is added by api_bank._accept (what the
check-in's Add runs), and "same for all" changes the merchant's past entries with names.apply (the check-in's
switch). Undo is the check-in's Undo: names.revert, the entry removed like a delete (kept 30 days in Recently
deleted) and the bank row put back in the check-in (api_bank.unlink, as reset), and only for an action the connector
made, while nothing has changed it since.

Each answer and each undo is one transaction per database: everything is checked first, the ledger's changes (the
entry, the renames, the action record) commit together, then the bank's (the row's pairing). SQLite can't commit two
databases at once; if the bank's commit fails after the ledger's, the action is marked `answer_partial` (still
counted, not undoable) and the error is logged. After an answer, the same pairing and settle pass as the app's Add
runs (api_bank._settle: on a ledger kept from the banks it may add other sure rows); Undo doesn't reverse that pass."""
from __future__ import annotations
import logging
from typing import Any, Callable, Optional
from fastapi import APIRouter, Depends, HTTPException

from . import api_bank, bank, bank_unclear, connector_log as log, connector_read as read, names, owes, plaid, service
from .api import Con
from .connector_input import Body, metered, only as _only, text as _str
from .entries import _full, _remove
from .inputs import bad

router = APIRouter(prefix="/api/connector", dependencies=[Depends(metered)])
logger = logging.getLogger("tally.connector")

NAME_MAX = 80
CATEGORY_MAX = 60
SEARCH_MAX = 80
SAME_MAX = 200
# What a connector answer may file a row under, by the row's direction: money out is spending, saving or a loan
# payment; money in is income or a refund in a Spending category. Anything else (a transfer) is answered in the app.
FITS = {"out": ("Spending", "Saving", "Loan"), "in": ("Money in", "Spending")}


def _bank():
    """The bank's database, or 404 when this server has no bank sync."""
    if not plaid.enabled():
        raise HTTPException(404, {"errors": ["This server doesn't connect to banks."]})
    return bank.connect()


# ---------- reads ----------

@router.get("/checkin")
def checkin(con: Con):
    """Rows waiting in the check-in, each with Tally's guess and a few similar past entries."""
    if not plaid.enabled():
        return {"bank_sync": False, "count": 0, "rows": [], "owes_me_accounts": []}
    b = bank.connect()
    try:
        return read.checkin(b, con)
    finally:
        b.close()


@router.post("/search")
def search(b: Body):
    _only(b, {"text", "month", "category", "account", "limit"})
    limit = b.get("limit", 20)
    if isinstance(limit, bool) or not isinstance(limit, int) or not 1 <= limit <= 50:
        bad("limit is a whole number from 1 to 50.")
    return read.search(_str(b.get("text"), "text", SEARCH_MAX) or "", _str(b.get("month"), "month", 7),
                       _str(b.get("category"), "category", CATEGORY_MAX), _str(b.get("account"), "account", CATEGORY_MAX),
                       limit)


@router.get("/month")
def month(month: Optional[str] = None):
    return read.month(_str(month, "month", 7))


@router.get("/balances")
def balances():
    return read.balances()


@router.get("/categories")
def categories():
    return read.categories()


# ---------- answering a row ----------

def _category(con, st, ref: Any):
    """A visible category by exact name (any case) or id. Never a partial match: an answer files money."""
    hidden = {r[0] for r in con.execute("SELECT id FROM categories WHERE active=0")}
    shown = [c for c in st.categories if c.id not in hidden]
    if isinstance(ref, int) and not isinstance(ref, bool):
        hit = [c for c in shown if c.id == ref]
    else:
        want = _str(ref, "category", CATEGORY_MAX, required=True)
        hit = [c for c in shown if c.name == want] or [c for c in shown if c.name.lower() == want.lower()]
    if len(hit) != 1:
        raise HTTPException(422, {"errors": ["No category by that name. GET /api/connector/categories lists them."]})
    return hit[0]


def _changed(st, rows: list[dict], before: dict[int, dict]) -> list[dict]:
    out = []
    for t in rows:
        was = before.get(t["id"])
        c = st.cat.get(t["category_id"])
        item = {"entry_id": t["id"], "date": t["date"], "amount": read.usd(t["amount"]),
                "change": "renamed" if was else "added",
                "after": {"untrusted_name": read.cap(t["what"]), "category": c.name if c else None}}
        if was:
            wc = st.cat.get(was["category_id"])
            item["before"] = {"untrusted_name": read.cap(was["what"]), "category": wc.name if wc else None}
        out.append(item)
    return out


def _loan(con, st, item, r, name: Optional[str], ref: Any, lent_ref: Any) -> dict:
    """The body the check-in's Add takes for money lent: the ledger's lending category, from the row's account to
    the owes-me account (owes.py), as the app sends a move with its other account picked."""
    if item["amount"] <= 0:
        bad("Only money that went out can be lent.")
    if (item["guess"] or {}).get("source") == "transfer" or not bank_unclear.rail(r):
        bad("That row doesn't look like money sent to a person.")
    acct = owes.find(st, lent_ref)
    if acct is None:
        bad("No owes-me account by that name. The owner adds one in the app first; GET /api/connector/owed lists them.")
    cat = owes.lend_category(st, acct.id)
    if cat is None:
        bad("Record one loan in the app first, so Tally knows which category lending goes under.")
    if ref is not None and _category(con, st, ref).id != cat:
        bad(f"Lending is filed under {st.cat[cat].name}.")
    return {"what": name or owes.lend_name(st, acct.id, cat), "category_id": cat, "from_id": item["account_id"],
            "to_id": acct.id}


def _answer(b, con, bid: int, name: Optional[str], ref: Any, same_all: bool, lent_ref: Any = None,
            dry_run: bool = False, expect: Optional[str] = None, *, build: Optional[Callable] = None,
            limit: bool = True) -> dict:
    """`build(con, st, item, r)`: Ask's answers (assistant_checkin.py) bring the check-in body themselves, made under
    this lock from the row as it is now; `limit=False` there, since the owner answers in the app."""
    with bank.settling, con:
        if not dry_run:
            con.execute("BEGIN IMMEDIATE")
        if not dry_run and limit:  # a dry run writes nothing and isn't an answer: only the request limit counts it
            log.purge(con)
            if log.answers_last_hour(con) >= log.ANSWERS_PER_HOUR:
                raise HTTPException(429, {"errors": ["That's the limit of 60 answers an hour. Try again later."]},
                                    headers={"Retry-After": "600"})
        st, items = read.waiting(b, con)
        item = next((x for x in items if x["id"] == bid), None)
        if item is None:
            if not b.execute("SELECT 1 FROM txns WHERE id=?", (bid,)).fetchone():
                raise HTTPException(404, {"errors": ["No such row."]})
            raise HTTPException(409, {"errors": ["That row isn't waiting for an answer any more."]})
        g = item["guess"] or {}
        ids: list[int] = []
        r = api_bank._bank_row(b, bid)
        cat = None
        if build is not None:
            over = build(con, st, item, r)
            ids = list((item.get("same") or {}).get("ids") or []) if same_all else []
            if ids:
                names.check(st, ids, over.get("what") or g.get("what"), over.get("category_id", g.get("category_id")))
        elif lent_ref is not None:
            if same_all:
                bad("same_for_all doesn't go with lent_to.")
            over = _loan(con, st, item, r, name, ref, lent_ref)
        else:
            if name is None or ref is None:
                bad("An answer needs a name and a category (or lent_to).")
            cat = _category(con, st, ref)
            way = "out" if item["amount"] > 0 else "in"
            if cat.type not in FITS[way]:
                bad(f"{cat.name} ({cat.type}) doesn't fit money going {way}. Answer this one in the app.")
            over = {"what": name}  # as the check-in's Add sends it: the category only when it isn't the guess
            if cat.id != g.get("category_id"):
                over["category_id"] = cat.id
            ids = list((item.get("same") or {}).get("ids") or []) if same_all else []
            if len(ids) > SAME_MAX:
                raise HTTPException(422, {"errors": [f"Same for all would change {len(ids)} entries; the connector "
                                                     f"stops at {SAME_MAX}. Use the app for this one."]})
            if ids:
                names.check(st, ids, name, cat.id)  # the checks apply makes, before anything is written
        plan_cat = over.get("category_id", cat.id if cat is not None else None)
        plan = log.plan_hash(bid, {**over, "category_id": plan_cat},
                             ids, item["amount"], log.last_touching(con, ids, bid))
        if dry_run:
            return _dry(st, bid, over, ids, plan, cat)
        if expect is not None and (expect != plan or log.hash_used(con, plan)):
            raise HTTPException(409, {"errors": ["That answer would now change something else than its dry run said "
                                                 "(the row or its past entries changed). Run the dry run again."]})
        try:  # one ledger transaction (entry, renames, action), then one bank transaction (the row's pairing)
            tid = api_bank._accept(b, service.load(con), r, over)
            made = _full(con, [tid])[0]
            before = names.apply(con, ids, made["what"], made["category_id"], commit=False, identify=True)["before"] if ids else []
            rows = _linked(b, tid)
            state = {"txn_id": tid, "row_id": bid, "entry": made, "bank_rows": rows, "before": before,
                     "after": {"what": made["what"], "category_id": made["category_id"]}, "plan_hash": plan}
            aid = log.record(con, "answer", state, "ask" if build is not None else "connector")
            con.commit()
        except BaseException:
            con.rollback()
            b.rollback()
            raise
        try:
            b.commit()
        except Exception as e:
            b.rollback()
            log.partial(con, aid)
            logger.error("connector answer %s: entry saved, bank row not marked (%s)", aid, type(e).__name__)
            raise HTTPException(503, {"errors": ["The entry was saved but its bank row wasn't marked. Check the "
                                                 "check-in in the app."]})
        logger.info("connector answer %s: entry added, %d past entries changed", aid, len(before))
        _after(b, con, aid, state)
        st = service.load(con)
        now = _full(con, [tid, *[x["id"] for x in before]])
    changed = _changed(st, sorted(now, key=lambda t: t["id"] != tid), {x["id"]: x for x in before})
    out = {"action_id": aid, "entry_id": tid, "changed": changed, "count": len(changed)}
    if lent_ref is not None:
        out["lent_to"] = st.acct[made["to_id"]].name
    return out


def _dry(st, bid: int, over: dict, ids: list[int], plan: str, cat) -> dict:
    """What an answer would do, without doing it: the past entries "same for all" would change, by id."""
    c = cat or st.cat.get(over.get("category_id"))
    return {"dry_run": True, "row_id": bid, "name": over["what"], "category": c.name if c else None,
            "entry_ids": sorted(set(ids)), "count": len(set(ids)), "plan_hash": plan}


def _linked(b, tid: int) -> list[int]:
    return [r[0] for r in b.execute("SELECT id FROM txns WHERE txn_id=? AND status='linked' ORDER BY id", (tid,))]


def _after(b, con, aid: str, state: dict) -> None:
    """The pass the check-in's Add runs after adding a row: pair what can be paired, then (on a ledger kept from the
    banks) add sure rows. The answer is already whole; a failure here is logged."""
    try:
        bank.link(b, service.load(con))
        api_bank._settle(b, con)
        rows = _linked(b, state["txn_id"])
        if rows != state["bank_rows"]:  # the pass paired another row with the entry: Undo puts it back too
            log.set_state(con, aid, {**state, "bank_rows": rows})
    except Exception as e:
        con.rollback()
        b.rollback()
        logger.warning("connector answer %s: the pairing pass after it failed (%s)", aid, type(e).__name__)


@router.post("/checkin/{row_id}/answer")
def answer(row_id: int, b: Body, con: Con):
    _only(b, {"name", "category", "same_for_all", "lent_to", "dry_run", "expect_hash"})
    dry = b.get("dry_run", False)
    if not isinstance(dry, bool):
        bad("dry_run is true or false.")
    expect = b.get("expect_hash")
    if expect is not None and (dry or not isinstance(expect, str) or len(expect) != 64
                               or not all(ch in "0123456789abcdef" for ch in expect)):
        bad("expect_hash is the plan_hash of a dry run (64 hex digits), sent without dry_run.")
    lent = b.get("lent_to")
    name = _str(b.get("name"), "name", NAME_MAX, required=lent is None)
    same_all = b.get("same_for_all", False)
    if not isinstance(same_all, bool):
        bad("same_for_all is true or false.")
    if lent is not None and (isinstance(lent, bool) or not isinstance(lent, (int, str))):
        bad("lent_to is an owes-me account's name.")
    if isinstance(lent, str):
        lent = _str(lent, "lent_to", CATEGORY_MAX, required=True)
    if not 1 <= row_id < 2 ** 53:
        raise HTTPException(404, {"errors": ["No such row."]})
    bcon = _bank()
    try:
        return _answer(bcon, con, row_id, name, b.get("category"), same_all, lent, dry, expect)
    finally:
        bcon.close()


# ---------- undo ----------

def _validate_undo(b, con, a: dict) -> None:
    s = a["state"]
    changed = HTTPException(409, {"errors": ["It changed since (in the app or the bank). Undo it in the app."]})
    if a["kind"] != "answer":
        raise changed  # an answer whose bank side never saved
    tid = s["txn_id"]
    cur = _full(con, [tid])
    if not cur or cur[0] != s["entry"]:
        raise changed
    for bid in s["bank_rows"]:
        r = b.execute("SELECT status, txn_id FROM txns WHERE id=?", (bid,)).fetchone()
        if r is None or r["status"] != "linked" or r["txn_id"] != tid:
            raise changed
    before = s["before"]
    if before:
        marks = ",".join("?" * len(before))
        now = {r["id"]: (r["what"], r["category_id"]) for r in con.execute(
            f"SELECT id, what, category_id FROM transactions WHERE id IN ({marks})", [x["id"] for x in before])}
        want = (s["after"]["what"], s["after"]["category_id"])
        if any(now.get(x["id"]) != want for x in before):
            raise changed


def _undo_answers(b, con, actions: list[dict]) -> list[dict]:
    """Validate the whole card under the writer locks before changing either database."""
    results = []
    try:
        con.execute("BEGIN IMMEDIATE")
        b.execute("BEGIN IMMEDIATE")
        for action in actions:
            _validate_undo(b, con, action)
        for action in actions:
            state = action["state"]
            tid, before = state["txn_id"], state["before"]
            restored = names.revert(con, before, commit=False, strict=True)["count"] if before else 0
            _remove(con, [tid], commit=False)
            log.undone(con, action["id"])
            for bid in state["bank_rows"]:
                api_bank.unlink(b, bid)
            results.append({"action_id": action["id"], "entry_id": tid, "entry_removed": True,
                            "restored": restored, "back_in_checkin": state["bank_rows"]})
        con.commit()
    except BaseException:
        con.rollback()
        b.rollback()
        raise
    try:
        b.commit()
    except Exception as exc:
        b.rollback()
        logger.error("connector undo: bank rows not reset (%s)", type(exc).__name__)
        raise HTTPException(503, {"errors": ["The entry was taken back but its bank row wasn't put back in the "
                                             "check-in. Check the app."]})
    for result in results:
        logger.info("connector undo %s: entry removed, %d past entries restored", result["action_id"], result["restored"])
    return results


def _undo(b, con, action_id: Optional[str]) -> dict:
    with bank.settling:
        a = log.find(con, action_id)
        if a is None:
            raise HTTPException(404, {"errors": ["Nothing to undo."]})
        if a["undone_at"]:
            raise HTTPException(409, {"errors": ["That was undone already."]})
        if a["kind"] == "fix":  # a fix of filed entries (api_connector_fix): names only, no bank side
            from .api_connector_fix import undo_fix
            return undo_fix(con, a)
        if b is None:
            raise HTTPException(404, {"errors": ["This server doesn't connect to banks."]})
        return {"undone": _undo_answers(b, con, [a])[0]}


@router.post("/undo")
def undo(b: Body, con: Con):
    _only(b, {"action_id"})
    aid = b.get("action_id")
    if aid is not None and (not isinstance(aid, str) or not aid.startswith("act_") or len(aid) != 20
                            or not all(ch in "0123456789abcdef" for ch in aid[4:])):
        bad("action_id is an id from an answer or a fix, or null for the last one.")
    bcon = bank.connect() if plaid.enabled() else None  # a fix's Undo doesn't need the bank
    try:
        return _undo(bcon, con, aid)
    finally:
        if bcon is not None:
            bcon.close()
