"""Explicit merchant rules and reversible, provenance-aware changes to existing entries."""
from dataclasses import replace

from fastapi import APIRouter, Depends, HTTPException, Request

from . import bank, names, provenance, rules, service
from .api import Body, Con
from .api_names import _with_bank
from .engine import validate
from .inputs import bad, body, flag

router = APIRouter(prefix="/api/rules")


async def optional(request: Request):
    return await body(request) if await request.body() else {}


def _history(b, st, owners=False):
    return names.linked(b, st)[1], provenance.by_owner(st.con, b) if owners else None


def _matches(st, rows, rule):
    return [t for t in st.txns if rules.match_txn(rule, t, rows.get(t.id, ()))]


@router.get("")
def index(con: Con):
    items = [dict(r) for r in con.execute("SELECT r.*, c.name category_name, a.name account_name "
                                         "FROM merchant_rules r LEFT JOIN categories c ON r.category_id=c.id "
                                         "LEFT JOIN accounts a ON r.account_id=a.id ORDER BY r.priority,r.id")]
    if items:
        st = service.load(con)
        rows, _ = _with_bank(_history, st)
        for item in items:
            item["match_count"] = len(_matches(st, rows, item))
    return items


@router.post("")
def create(con: Con, raw: Body):
    con.execute("BEGIN IMMEDIATE")
    result = rules.save(con, raw, create_only=True)
    con.commit()
    return result


@router.put("/{rule_id}")
def update(rule_id: int, con: Con, raw: Body):
    con.execute("BEGIN IMMEDIATE")
    result = rules.save(con, raw, rule_id)
    con.commit()
    return result


@router.delete("/{rule_id}")
def delete(rule_id: int, con: Con):
    if not con.execute("DELETE FROM merchant_rules WHERE id=?", (rule_id,)).rowcount:
        raise HTTPException(404)
    con.commit()
    return {"ok": True}


def _plan(con, rid, raw):
    rule = rules.get(con, rid)
    st = service.load(con)
    rows, owners = _with_bank(_history, st, True)
    include = flag(raw.get("include_manual", False), "Include manual entries")
    hits = _matches(st, rows, rule)
    changes = [t for t in hits if include or t.id not in owners]
    # Validate even name-only changes.
    for t in changes:
        cid = rule["category_id"] or t.category_id
        if cid not in st.cat:
            bad("Pick an available category.")
        if errors := validate(replace(t, category_id=cid), st.cat[cid].type, st.acct):
            bad(errors[0])
    ids = [t.id for t in changes]
    plan = names.digest(["backfill", rule, include, ids, names.snapshots(con, [t.id for t in hits])])
    return rule, changes, len(hits) - len(changes), plan


@router.post("/{rule_id}/preview")
def preview(rule_id: int, con: Con, raw: dict = Depends(optional)):
    with bank.settling, con:
        con.execute("BEGIN")
        rule, changes, kept, plan = _plan(con, rule_id, raw)
    return {"count": len(changes), "ids": [t.id for t in changes], "kept": kept, "plan_hash": plan,
            "samples": [{"id": t.id, "what": t.what, "amount": t.amount, "date": t.date,
                         "category_id": t.category_id, "from_id": t.from_id, "to_id": t.to_id,
                         "new_what": rule["what"] or t.what, "new_category_id": rule["category_id"] or t.category_id}
                        for t in changes]}


@router.post("/{rule_id}/backfill")
def backfill(rule_id: int, con: Con, raw: dict = Depends(optional)):
    with bank.settling, con:
        con.execute("BEGIN IMMEDIATE")
        rule, changes, _, plan = _plan(con, rule_id, raw)
        ids = [t.id for t in changes]
        if raw.get("plan_hash") != plan or raw.get("ids") != ids:
            raise HTTPException(409, {"errors": ["The rule or its matches changed. Preview again."]})
        if not ids:
            return {"count": 0, "before": []}
        return names.receipt(con, ids, rule["what"], rule["category_id"])


@router.post("/from-txn/{txn_id}")
def remember(txn_id: int, con: Con, raw: dict = Depends(optional)):
    with bank.settling, con:
        con.execute("BEGIN IMMEDIATE")
        return remember_txn(txn_id, con, raw, create_only=True)


def remember_txn(txn_id, con, raw, *, create_only=False):
    """Save a rule inside the caller's transaction. Editors retain the previous rule for Undo."""
    st = service.load(con)
    t = next((t for t in st.txns if t.id == txn_id), None)
    if t is None:
        raise HTTPException(404)
    linked = _with_bank(_history, st)[0].get(t.id, ())
    key = next((key for r in linked if (key := bank.merchant_key(r))), None)
    data = {"match_type": "key" if key else "contains", "pattern": key or raw.get("pattern", " ".join(t.what.lower().split())),
            "what": raw.get("what", t.what), "category_id": raw.get("category_id", t.category_id),
            "account_id": raw.get("account_id"), "auto_file": raw.get("auto_file", True)}
    return rules.save(con, data, create_only=create_only)
