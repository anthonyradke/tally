"""Transaction editor. The caller holds the bank decision lock and a ledger write transaction."""
from dataclasses import replace
from datetime import datetime, timedelta, timezone
from decimal import Decimal

from fastapi import HTTPException

from . import bank, connector_log, names, provenance, rules, service
from .entries import _full, _parse, _sent, _write, check_revision, linked_shares
from .inputs import bad, flag, ids, opt_id, text, whole


def _conflict():
    raise HTTPException(409, {"errors": ["The transaction or its related entries changed. Refresh and review them."]})


def _movement(con, original, t):
    if (original["amount"], original["from_id"], original["to_id"]) == (t.amount, t.from_id, t.to_id):
        return
    group = original["split_group"]
    if group and linked_shares(con, {group}):
        bad("Keep the amounts and accounts on a split bank purchase together.")
    bank.validate_edit(t)


def _similar(con, st, original, t, others):
    if not others:
        return []
    from .api_names import _with_bank
    similar = _with_bank(lambda b: names.same(con, b, st, t.id))["ids"]
    if len(others) != len(set(others)) or not set(others) <= set(similar):
        _conflict()
    name = t.what if original["what"] != t.what else None
    category = t.category_id if original["category_id"] != t.category_id else None
    return names.apply(con, others, name, category, commit=False)["before"]


def _cutoff():
    return (datetime.now(timezone.utc) - timedelta(days=1)).isoformat(timespec="seconds")


def edit(con, tid, body, *, reversible):
    rows = _full(con, [tid])
    if not rows:
        raise HTTPException(404)
    original = rows[0]
    check_revision(body, original)
    t, meta = _parse(body, tid)
    # A legacy request can omit split_group entirely. Never let the pre-split total
    # replace a personal share when the client can't show which version it edited.
    if (len(original["split_group"] or "") == 32 and original["amount"] != t.amount
            and not {"expected_revision", "expected_cents", "expected_split_group", "split_group"} & body.keys()):
        _conflict()
    st = service.load(con)
    _movement(con, original, t)
    if reversible:
        source = names.snapshots(con, [tid])[tid]["source"]
        others = _similar(con, st, original, t, ids(body.get("others", []), "Similar entries"))
    _write(st, t, _sent(body, meta))
    provenance.mark(con, [tid], provenance.OWNER)
    result = _full(con, [tid])[0]
    if not reversible:
        return result
    change = None
    if flag(body.get("remember", False), "Remember"):
        from .api_rules import remember_txn
        prior = rules.snapshot(con)
        rule = remember_txn(tid, con, {"pattern": " ".join((original["what"] or t.what).lower().split())})
        change = rules.change(con, prior, rule["id"])
    state = {"original": original, "source": source, "others": others, "rule": change,
             "category_type": st.cat[original["category_id"]].type,
             "applied": names.snapshots(con, [tid])[tid]["version"]}
    con.execute("DELETE FROM connector_actions WHERE source='editor' AND created_at < ?", (_cutoff(),))
    token = connector_log.record(con, "edit", state, source="editor")
    return {"entry": result, "count": 1 + len(others), "undo": token}


def undo(con, tid, body):
    token = text(body.get("undo"), "Undo token")
    action = connector_log.find(con, token, source="editor")
    if not action or action["undone_at"] or action["created_at"] < _cutoff():
        _conflict()
    state = action["state"]
    old = state["original"]
    if old["id"] != tid or names.snapshots(con, [tid]).get(tid, {}).get("version") != state["applied"]:
        _conflict()
    st = service.load(con)
    category = st.cat.get(old["category_id"])
    if not category or category.type != state["category_type"]:
        _conflict()
    t, meta = _parse({**old, "amount": str(Decimal(old["amount"]) / 100)}, tid)
    _movement(con, _full(con, [tid])[0], t)
    rules.restore(con, state["rule"])
    if state["others"]:
        names.revert(con, state["others"], commit=False, strict=True)
    _write(st, t, meta)
    if state["source"]:
        con.execute("INSERT OR REPLACE INTO entry_source(txn_id,source,at) VALUES(?,?,?)", (tid, *state["source"]))
    else:
        con.execute("DELETE FROM entry_source WHERE txn_id=?", (tid,))
    connector_log.undone(con, token)
    return {"entry": _full(con, [tid])[0], "count": 1 + len(state["others"])}


def check_accounts(con, raw, *, applied=False):
    """Check the proposed bulk routes (including Undo) in a single bank read."""
    if not isinstance(raw, list) or not all(isinstance(x, dict) for x in raw):
        bad("rows must be a list of entries.")
    changes = {whole(x.get("id"), "id"): x for x in raw if "from_id" in x or "to_id" in x}
    if not changes:
        return
    proposed = {}
    for t in service.load(con).txns:
        if t.id in changes:
            x = changes[t.id]
            new = replace(t, from_id=opt_id(x.get("from_id"), "From"), to_id=opt_id(x.get("to_id"), "To"))
            if t != new:
                proposed[t.id] = t if applied else new
    if not proposed:
        return
    groups = {r[1] for r in con.execute("SELECT id,split_group FROM transactions WHERE split_group IS NOT NULL")
              if r[0] in proposed}
    if linked_shares(con, groups):
        bad("Keep the accounts on a split bank purchase together.")
    b = names.bank_db()
    if b is None:
        return
    try:
        for tid, account, amount in b.execute("SELECT t.txn_id,a.tally_account_id,t.amount FROM txns t "
                                             "JOIN accounts a ON a.id=t.account_id WHERE t.status='linked'"):
            if tid in proposed and not bank.same_side(proposed[tid], account, amount):
                bad("Keep the bank account and direction on linked entries or unlink them first.")
    finally:
        b.close()
