"""JSON API core: bootstrap + transactions. Thin by design: rules live in engine/service; this shapes I/O.
Amounts are integer cents on the wire except request bodies, which carry dollars (see ios/Tally/Models.swift).
Companion routers: api_ops (reconcile, month end), api_admin (settings CRUD), api_recurring, api_files (receipts).
Every route takes `con: Con`, a connection that lives exactly as long as the request (db.session)."""
from __future__ import annotations
import json
import os
import sqlite3
import uuid
from collections import Counter
from dataclasses import replace
from datetime import date
from typing import Annotated, Optional
from fastapi import APIRouter, Depends, HTTPException
from . import bank, bank_offsets, bulk as bulk_edit, db, editor, notable, owes, provenance, recurring, recurring_detect, search, service
from .engine import validate
from .entries import _client_id, _full, _in_range, _landed, _parse, _remove, _txn, _write, check_revision, wire_row
from .inputs import bad, body, day, ids as id_list, money, opt_id, tag_set, whole

router = APIRouter(prefix="/api")
Con = Annotated[sqlite3.Connection, Depends(db.session)]
# A write route's JSON body, read on the event loop before the route runs. The routes themselves are plain `def`, so
# FastAPI runs them in its threadpool: an async route doing SQLite work held the whole server while it waited on a
# lock.
Body = Annotated[dict, Depends(body)]


def _acct(a, x: dict):
    return {"id": a.id, "name": a.name, "kind": a.kind, "bank": a.bank, "start_balance": a.start_balance,
            "apy": a.apy, "loan_rate": a.loan_rate, "ef": a.ef, "color": x.get("color"), "icon": x.get("icon"),
            "active": bool(x.get("active", 1)), "opened": a.opened.isoformat() if a.opened else None}


def _cat(c, x: dict):
    return {"id": c.id, "name": c.name, "type": c.type, "icon": x.get("icon"), "color": x.get("color"),
            "budget": x.get("budget"), "active": bool(x.get("active", 1))}


def _row(r):
    # Left over is money in less spending. The engine's own left_over (also less saving and loan payments) is the
    # spreadsheet's column, kept for the importer's check; months.csv exports this one too.
    return {"month": r.month.isoformat(), "money_in": r.money_in, "spent": r.spent, "loan": r.loan,
            "saving": r.saving, "left_over": r.money_in - r.spent, "by_category": r.by_category, "balances": r.balances,
            "cash": r.cash, "invested": r.invested, "cards": r.cards, "loans": r.loans, "net_worth": r.net_worth}


def _by_id(con, table: str) -> dict[int, dict]:
    return {r["id"]: dict(r) for r in con.execute(f"SELECT * FROM {table}")}


def _tags(con) -> list[dict]:
    """Every tag in use with how many entries carry it, most used first, for the app to suggest. A split purchase is
    one entry, however many lines it has."""
    seen: dict[str, set] = {}
    for r in con.execute("SELECT id, split_group, tags FROM transactions WHERE tags IS NOT NULL AND tags != ''"):
        for tg in r["tags"].split():
            seen.setdefault(tg, set()).add(r["split_group"] or r["id"])
    counts = {k: len(v) for k, v in seen.items()}
    return [{"tag": k, "count": n} for k, n in sorted(counts.items(), key=lambda x: (-x[1], x[0]))]


# ---------- read ----------
@router.get("/bootstrap")
def bootstrap(con: Con):
    """Materialize due rows only if the background worker has not caught up."""
    from . import plaid
    if recurring.due(con, date.today()):
        recurring.generate(con, date.today())
    st = service.load(con)
    goal, progress = st.ef()
    acc_x, cat_x = _by_id(con, "accounts"), _by_id(con, "categories")
    rows = lambda sql: [dict(r) for r in con.execute(sql)]
    settings = db.public_settings(con)
    refunds = {}
    for t in st.txns:
        if t.amount < 0 and st.start <= t.date <= st.today and st.cat[t.category_id].type in ("Spending", "Money in"):
            totals = refunds.setdefault(t.date.isoformat(), {})
            totals[t.category_id] = totals.get(t.category_id, 0) - t.amount
    return {"today": st.today.isoformat(), "start": st.start.isoformat(), "bank_enabled": plaid.enabled(),
            "accounts": [_acct(a, acc_x.get(a.id, {})) for a in st.accounts],
            "categories": [_cat(c, cat_x.get(c.id, {})) for c in st.categories],
            "favorites": rows("SELECT * FROM favorites ORDER BY sort, id"),
            "budgets": rows("SELECT * FROM budgets"),
            "recurring": rows("SELECT * FROM recurring WHERE active=1 ORDER BY next_date"),
            "saved_views": rows("SELECT * FROM saved_views ORDER BY sort, id"),
            "tags": _tags(con), "settings": settings, "daily": st.daily(), "daily_refunds": refunds,
            "months": [_row(r) for r in st.rows],
            "ef": {"goal": goal, "progress": progress},
            "roth": {"ytd": st.roth_ytd(), "limit": int(settings.get("roth_limit", 0)),
                     "category_id": st.category_for("roth_category", "Roth IRA")}}


@router.get("/insights/highlights")
def highlights(con: Con):
    """Native insights. Dates are ISO calendar days, amounts are integer cents."""
    st = service.load(con)
    series = [{"name": s.name, "category_id": s.category_id, "account_id": s.account_id,
               "cadence": s.cadence, "source": s.source, "status": s.status, "usual_amount": s.usual,
               "last_amount": s.amounts[-1], "last_date": s.dates[-1] if s.dates else None,
               "next_expected": s.next, "times_seen": len(s.dates)} for s in recurring_detect.everything(con, st)]
    findings = []
    for item in notable.large(st, days=14):
        t = item["txn"]
        findings.append({"kind": "large_charge", "entry_id": t.id, "date": t.date, "name": t.what,
                         "category_id": t.category_id, "account_id": t.from_id, "amount": t.amount,
                         "category_median": item["category_median"], "category_p90": item["category_p90"],
                         "times_median": item["times_median"], "compared_with": item["compared_with"]})
    findings.extend({"kind": "running_ahead", **item} for item in notable.ahead(st))
    owed = [{"account_id": x["account"].id, "name": x["account"].name, "balance": x["balance"],
             "hidden": x["hidden"], "last_lent": x["last_lent"], "last_repaid": x["last_repaid"],
             "recent": [_txn(t) for t in x["recent"]]} for x in owes.summary(st)]
    return {"recurring": series, "notable": findings, "owes": owed}


@router.get("/transactions")
def transactions(con: Con, q: str = "", category: Optional[int] = None, account: Optional[int] = None, type: str = "",
                 start: str = "", end: str = "", amount_min: Optional[float] = None,
                 amount_max: Optional[float] = None, tag: str = "", group: str = "",
                 sort: str = "date", dir: str = "desc", limit: int = 200, offset: int = 0,
                 what: Optional[str] = None, exact_first: int = 1, accounts: str = ""):
    with con:
        con.execute("BEGIN")  # page and aggregate queries see the same rows
        return listing(con, q, category, account, type, start, end, amount_min, amount_max, tag, group, sort, dir, limit,
                       offset, what, exact_first, accounts=accounts)


def listing(con, q: str = "", category: Optional[int] = None, account: Optional[int] = None, type: str = "",
            start: str = "", end: str = "", amount_min: Optional[float] = None, amount_max: Optional[float] = None,
            tag: str = "", group: str = "", sort: str = "date", dir: str = "desc", limit: int = 200, offset: int = 0,
            what: Optional[str] = None, exact_first: int = 1, notes: bool = True, accounts: str = ""):
    """Filtered list. Search matches description, note, tags, category, account names and the amount, and takes the
    shortcuts in search.py (>100, aug, last week, #trip). `by_type` sums the matches per category type, so the client
    can show a real net across types. `exact`: how many rows have the very amount the search typed; they come first
    unless `exact_first=0`, which keeps the plain sort.
    `what`: entries with exactly this description (any case), with `q` left out: the other times at one place. Search
    took "May Market" as May and a word. `type` takes one category type or several, comma separated.
    `notes=False` (the connector's search) leaves notes and tags out of the match entirely: words match only the
    name, category and account names (and the amount), and a `#tag` shortcut or `tag` filter is ignored.
    `accounts`: entries on any of these accounts (ids, comma separated), from or to; `account` is one."""
    s = search.parse(q, date.today()) if what is None else search.Query()
    clauses, args = [], []

    def add(clause, *values):
        clauses.append(clause)
        args.extend(values)

    if category:
        add("t.category_id=?", whole(category, "Category"))
    if account:
        add("(t.from_account_id=? OR t.to_account_id=?)", whole(account, "Account"), account)
    if accounts.strip():
        choices = [whole(x, "Account") for x in accounts.split(",") if x.strip()]
        if not choices:
            bad("accounts is a list of account ids.")
        add("(t.from_account_id IN (SELECT value FROM json_each(?)) OR "
            "t.to_account_id IN (SELECT value FROM json_each(?)))", json.dumps(choices), json.dumps(choices))
    if types := [x.strip() for x in type.split(",") if x.strip()]:
        add("c.type IN (SELECT value FROM json_each(?))", json.dumps(types))
    if group:
        add("t.split_group=?", group)
    if start:
        add("t.date>=?", day(start, "Start").isoformat())
    if end:
        add("t.date<=?", day(end, "End").isoformat())
    if s.first:
        add("t.date BETWEEN ? AND ?", s.first.isoformat(), s.last.isoformat())
    if s.min is not None:
        add("ABS(t.amount)>=?", s.min)
    if s.max is not None:
        add("ABS(t.amount)<=?", s.max)
    if amount_min is not None:
        add("ABS(t.amount)>=?", money(amount_min, "Minimum"))
    if amount_max is not None:
        add("ABS(t.amount)<=?", money(amount_max, "Maximum"))
    if notes:
        tags = set(s.tags)
        if tag:
            tags.add(tag.strip().lower().lstrip("#"))
        if len(tags) > 500:
            bad("Too many tags.")
        for tg in tags:
            add("instr(' ' || t.tags || ' ', ?)>0", f" {tg} ")

    source = " FROM transactions t JOIN categories c ON c.id=t.category_id"
    if clauses:
        source += " WHERE " + " AND ".join(clauses)
    direction = "ASC" if dir == "asc" else "DESC"
    columns = ["t.date", "t.id"]
    if sort == "amount":
        columns.insert(0, "ABS(t.amount)")
    order = " ORDER BY " + ", ".join(f"{col} {direction}" for col in columns)
    offset, limit = [min(2**63 - 1, max(0, x)) for x in (offset, limit)]
    query = "SELECT t.*, c.type, c.name AS category" + source + order
    if not s.text and what is None:
        # Ordinary Activity pages and shortcut searches only materialize the requested slice.
        totals = con.execute("SELECT c.type,COUNT(*),SUM(t.amount)" + source + " GROUP BY c.type", args).fetchall()
        items = con.execute(query + " LIMIT ? OFFSET ?", [*args, limit, offset])
        return {"total": sum(x[1] for x in totals), "sum": sum(x[2] for x in totals),
                "by_type": {x[0]: x[2] for x in totals}, "exact": 0, "items": [wire_row(r) for r in items]}

    # Only candidates inside the active filters participate in fuzzy matching. Exact
    # merchant names use Python lower() because SQLite's built-in lower is ASCII-only.
    rows = con.execute(query, args)
    exact = set()
    if what is not None:
        name = what.strip().lower()
        matches = [r for r in rows if r["what"].lower() == name]
    else:
        account_map = {a.id: a for a in db.load_accounts(con, active_only=False)}
        said = _bank_words() if notes else {}
        words = search.words(s.text)

        def names_of(r):
            out = [r["what"], r["category"], search.kind_words(r["type"], r["amount"])]
            if notes:
                out.extend([r["note"] or "", r["tags"] or "", said.get(r["id"], "")])
            for aid in (r["from_account_id"], r["to_account_id"]):
                if acc := account_map.get(aid):
                    out.extend([acc.name, acc.bank or "", search.KIND_WORDS.get(acc.kind, "")])
            return out

        candidates = [(r, names_of(r)) for r in rows]
        guess = search.unmatched(words, [(n, r["amount"]) for r, n in candidates])
        matches = []
        for r, names in candidates:
            if level := search.match(words, names, r["amount"], guess):
                matches.append(r)
                if level == search.EXACT:
                    exact.add(r["id"])
        if exact_first:
            matches.sort(key=lambda r: r["id"] not in exact)
    by_type = {}
    for r in matches:
        by_type[r["type"]] = by_type.get(r["type"], 0) + r["amount"]
    return {"total": len(matches), "sum": sum(by_type.values()), "by_type": by_type,
            "exact": len(exact), "items": [wire_row(r) for r in matches[offset:offset + limit]]}


def _bank_words() -> dict[int, str]:
    """The bank's text (raw line, merchant, counterparty) for every entry a bank row became; nothing without bank
    sync (the bank's database is never created just to search it)."""
    path = os.environ.get("TALLY_BANK_DB", "data/bank.db")
    if not os.path.exists(path):
        return {}
    try:
        b = bank.connect(path)
    except Exception:  # noqa: BLE001
        return {}
    try:
        out: dict[int, str] = {}
        for r in b.execute("SELECT txn_id, raw, merchant, counterparty FROM txns WHERE txn_id IS NOT NULL"):
            out[r[0]] = " ".join(x for x in (out.get(r[0]), r[1], r[2], r[3]) if x)
        return out
    finally:
        b.close()


# ---------- write (helpers in entries.py) ----------
@router.post("/transactions", status_code=201)
def create_txn(b: Body, con: Con):
    cid = _client_id(b)
    con.execute("BEGIN IMMEDIATE")
    if cid and (done := _landed(con, cid)):
        con.rollback()
        return done[0]
    st = service.load(con)
    t, meta = _parse(b)
    if meta["split_group"]:
        bad("Use the split action to create a split purchase.")
    try:
        tid = _write(st, t, {**meta, "client_id": cid})
        provenance.mark(con, [tid], provenance.OWNER)
    except sqlite3.IntegrityError:  # the same entry arrived twice at once and the other one won
        con.rollback()
        if cid and (done := _landed(con, cid)):
            return done[0]
        raise
    result = _full(con, [tid])[0]
    con.commit()
    return result


@router.post("/transactions/split", status_code=201)
def create_split(b: Body, con: Con):
    """Body: {"lines": [TxnInput, ...], "client_id"?: str}. All lines validate before any is written; they share one
    split_group. Line i stores client_id "<id>:<i>", so a retried split returns the rows already written."""
    cid = _client_id(b)
    con.execute("BEGIN IMMEDIATE")
    if cid and (done := _landed(con, f"{cid}:%")):
        con.rollback()
        return done
    st = service.load(con)
    if not isinstance(b.get("lines", []), list):
        raise HTTPException(422, {"errors": ["lines must be a list."]})
    lines = [_parse(x) for x in b.get("lines", [])]
    if len(lines) < 2:
        raise HTTPException(422, {"errors": ["A split needs at least two lines."]})
    if any(t.category_id not in st.cat for t, _ in lines):
        raise HTTPException(422, {"errors": ["Pick a category for every line."]})
    group = uuid.uuid4().hex[:12]
    errs = [e for t, _ in lines for e in validate(t, st.cat[t.category_id].type, st.acct)]
    if errs:
        raise HTTPException(422, {"errors": sorted(set(errs))})
    for t, _ in lines:
        _in_range(st, t.date)
    try:
        ids = [_write(st, t, {**m, "split_group": group, "client_id": f"{cid}:{i}" if cid else None})
               for i, (t, m) in enumerate(lines)]
        provenance.mark(con, ids, provenance.OWNER)
    except sqlite3.IntegrityError:  # the same split arrived twice at once and the other one won
        con.rollback()
        if cid and (done := _landed(con, f"{cid}:%")):
            return done
        raise
    rows = {r["id"]: r for r in _full(con, ids)}
    con.commit()
    return [rows[i] for i in ids]


@router.post("/transactions/{txn_id}/split")
def split_purchase(txn_id: int, b: Body, con: Con):
    """Keep the original id, metadata and bank link. Move only others' shares to receivables."""
    with bank.settling:
        return _split_purchase(txn_id, b, con)


def _split_purchase(txn_id, b, con):
    people = id_list(b.get("people"), "people")
    category = whole(b.get("category_id"), "Transfer category")
    expected = whole(b.get("expected_cents"), "Original cents")
    if not people or len(people) != len(set(people)):
        bad("Pick each person once.")
    con.execute("BEGIN IMMEDIATE")
    st = service.load(con)
    t = next((t for t in st.txns if t.id == txn_id), None)
    if not t:
        raise HTTPException(404)
    original = _full(con, [txn_id])[0]
    check_revision(b, original)
    if original["split_group"] or t.amount != expected:
        raise HTTPException(409, {"errors": ["Purchase changed. Refresh and check the split."]})
    if st.cat[t.category_id].type != "Spending" or t.amount < len(people) + 1:
        bad("Split a purchase with at least one cent per person.")
    if category in st.inactive_categories or not any(c.id == category and c.type == "Transfer" for c in st.categories):
        bad("Choose a transfer category.")
    allowed = {a.id for a in owes.accounts(st) if a.kind == "cash" and a.id != t.from_id}
    if not set(people) <= allowed:
        bad("Choose active owes-me cash accounts.")
    bank.validate_edit(t)
    group = uuid.uuid4().hex
    share, extra = divmod(t.amount, len(people) + 1)
    ids = [_write(st, replace(t, amount=share + int(extra > 0)), {"split_group": group})]
    for i, dest in enumerate(people, 1):
        line = replace(t, id=None, to_id=dest, category_id=category, amount=share + int(i < extra))
        ids.append(_write(st, line, {"split_group": group}))
    provenance.mark(con, ids, provenance.OWNER)
    rows = _full(con, ids)
    con.commit()
    return rows


@router.get("/transactions/{txn_id}")
def one_txn(txn_id: int, con: Con):
    """One entry, for the composer: editing an old entry no longer depends on it being among the newest few."""
    rows = _full(con, [txn_id])
    if not rows:
        raise HTTPException(404)
    return rows[0]


@router.put("/transactions/{txn_id}")
def update_txn(txn_id: int, b: Body, con: Con):
    with bank.settling, con:
        con.execute("BEGIN IMMEDIATE")
        return editor.edit(con, txn_id, b, reversible=False)


@router.post("/transactions/{txn_id}/edit")
def edit_txn(txn_id: int, b: Body, con: Con):
    with bank.settling, con:
        con.execute("BEGIN IMMEDIATE")
        return editor.edit(con, txn_id, b, reversible=True)


@router.post("/transactions/{txn_id}/undo-edit")
def undo_edit(txn_id: int, b: Body, con: Con):
    with bank.settling, con:
        con.execute("BEGIN IMMEDIATE")
        return editor.undo(con, txn_id, b)


@router.delete("/transactions/{txn_id}")
def delete_txn(txn_id: int, con: Con):
    with bank.settling:
        gone = _remove(con, [txn_id])
    if not gone:
        raise HTTPException(404)
    return gone[0]


@router.post("/transactions/restore", status_code=201)
def restore(b: Body, con: Con):
    """Undo for deletes. Body: {"rows": [Txn, ...]} as returned by a delete. Puts each row back exactly: same id
    (so it sorts where it was), note, tags, split, receipt and recurring link."""
    with bank.settling, con:
        con.execute("BEGIN IMMEDIATE")
        return _restore(b, con)


def _restore(b, con):
    from .api_files import has_receipt
    st = service.load(con)
    rows = b.get("rows", [])
    if not isinstance(rows, list) or not all(isinstance(r, dict) for r in rows):
        raise HTTPException(422, {"errors": ["rows must be a list of entries."]})
    ids = []
    shares = Counter()
    expected = {}
    clients = {int(r["value"]): r["key"].removeprefix("internal:deleted:") for r in con.execute(
        "SELECT key,value FROM settings WHERE key GLOB 'internal:deleted:*'")}
    for r in rows:
        t, meta = _parse(r, whole(r.get("id"), "id"))
        _in_range(st, t.date, restoring=True)
        if con.execute("SELECT 1 FROM transactions WHERE id=?", (t.id,)).fetchone():
            raise HTTPException(409, {"errors": ["That entry is already back."]})
        if t.category_id not in st.cat or any(a and a not in st.acct for a in (t.from_id, t.to_id)):
            raise HTTPException(422, {"errors": ["Its category or account no longer exists."]})
        if errs := validate(t, st.cat[t.category_id].type, st.acct):  # its category's type changed since
            raise HTTPException(422, {"errors": [f"It no longer fits {st.cat[t.category_id].name}.", *errs]})
        kept = con.execute("SELECT row FROM deleted WHERE txn_id=?", (t.id,)).fetchone()
        if not kept:
            if r.get("recurring_id") and con.execute(
                    "SELECT 1 FROM transactions WHERE recurring_id=? AND COALESCE(slot,date)=?",
                    (whole(r["recurring_id"], "Recurring"), t.date.isoformat())).fetchone():
                raise HTTPException(409, {"errors": [f"{t.what or 'That entry'} is already in for that date "
                                                    "and is no longer in Recently Deleted."]})
            raise HTTPException(409, {"errors": ["That entry is no longer in Recently Deleted."]})
        saved = json.loads(kept[0])
        refs = [st.cat[t.category_id].type, *(st.acct[a].kind if a else None for a in (t.from_id, t.to_id))]
        if saved.get("types", refs) != refs:
            bad("An account or category changed type after this entry was deleted.")
        if saved.get("bank_shares"):
            shares[saved["split_group"]] += 1
            expected[saved["split_group"]] = saved["bank_shares"]
        if (saved["amount"] != t.amount or saved["date"] != t.date.isoformat() or saved["category_id"] != t.category_id
                or saved.get("from_id") != t.from_id or saved.get("to_id") != t.to_id
                or saved.get("split_group") != meta["split_group"]
                or (r.get("revision") and saved.get("revision") != r["revision"])):
            raise HTTPException(409, {"errors": ["That entry changed. Refresh Recently Deleted."]})
        receipt = saved.get("receipt") if has_receipt(saved.get("receipt")) else None
        rid = opt_id(saved.get("recurring_id"), "recurring_id")
        if rid and not con.execute("SELECT 1 FROM recurring WHERE id=?", (rid,)).fetchone():
            rid = None
        slot = saved.get("slot") if rid else None
        if rid and con.execute("SELECT 1 FROM transactions WHERE recurring_id=? AND COALESCE(slot, date)=?",
                               (rid, slot or t.date.isoformat())).fetchone():
            raise HTTPException(409, {"errors": [f"{t.what or 'That entry'} is already in for that date."]})
        con.execute(
            "INSERT INTO transactions(id,date,what,category_id,from_account_id,to_account_id,amount,note,tags,"
            "split_group,receipt,recurring_id,slot,client_id) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)",
            (t.id, t.date.isoformat(), saved["what"], t.category_id, t.from_id, t.to_id, t.amount, saved["note"],
             " ".join(saved["tags"]), meta["split_group"], receipt, rid, slot, clients.get(t.id)))
        if t.id in clients:
            con.execute("DELETE FROM settings WHERE key=?", ("internal:deleted:" + clients[t.id],))
        if rid:  # back again: no longer a skipped date
            con.execute("DELETE FROM recurring_skips WHERE recurring_id=? AND date IN (?, ?)",
                        (rid, slot or t.date.isoformat(), t.date.isoformat()))
        ids.append(t.id)
    if shares != expected:
        raise HTTPException(409, {"errors": ["Restore the entire bank purchase together with its shares."]})
    if ids:
        bank_offsets.restore_offsets(con, ids)
        con.execute(f"DELETE FROM deleted WHERE txn_id IN ({','.join('?' * len(ids))})", ids)
    return _full(con, ids) if ids else []


@router.post("/transactions/bulk")
def bulk(b: Body, con: Con):
    with bank.settling:
        con.execute("BEGIN IMMEDIATE")
        return _bulk(b, con)


def _bulk(b, con):
    """Body: {"ids": [...], "action": "delete" | "recategorize" | "tag" | "account", "category_id"?: int,
    "tags"?: [..], "account_id"?: int, "side"?: "from" | "to" | "each" (see bulk.move)}, or {"action": "revert",
    "rows": before} to undo a recategorize, tag or account change. Delete returns the removed rows for Undo; the others return `before` (each
    row's category and tags as they were, and its accounts after an account change) for revert. Recategorize and
    account changes check every row against its category's From/To rules first: moving spending into an income
    category would count it as income. `count` is the rows that exist."""
    if b.get("action") == "revert":
        editor.check_accounts(con, b.get("rows"))
        return bulk_edit.revert(con, b.get("rows"))
    ids = id_list(b.get("ids", []))
    if not ids:
        raise HTTPException(422, {"errors": ["No rows selected."]})
    marks = ",".join("?" * len(ids))
    if b.get("action") == "delete":
        gone = _remove(con, ids)
        return {"ok": True, "count": len(gone), "deleted": gone}
    accounts = b.get("action") == "account"  # only then does `before` carry them: Undo leaves the rest alone
    before = [{"id": r["id"], "category_id": r["category_id"], "tags": (r["tags"] or "").split(),
               **({"from_id": r["from_account_id"], "to_id": r["to_account_id"]} if accounts else {})}
              for r in con.execute("SELECT id, category_id, tags, from_account_id, to_account_id FROM transactions "
                                   f"WHERE id IN ({marks})", ids)]
    if not before:
        raise HTTPException(404, {"errors": ["Those entries are gone. Pull to refresh."]})
    if accounts:
        bulk_edit.move(con, ids, b)
        editor.check_accounts(con, before, applied=True)
    elif b.get("action") == "recategorize":
        st = service.load(con)
        c = st.cat.get(opt_id(b.get("category_id"), "Category") or 0)
        if not c:
            raise HTTPException(422, {"errors": ["Pick a category."]})
        want = set(ids)  # once, not per row
        rows = [t for t in st.txns if t.id in want]
        errs = sorted({e for t in rows for e in validate(replace(t, category_id=c.id), c.type, st.acct)})
        if errs:
            raise HTTPException(422, {"errors": [f"Can't move {'that entry' if len(rows) == 1 else 'these'} to "
                                                 f"{c.name} ({c.type}).", *errs]})
        con.execute(f"UPDATE transactions SET category_id=? WHERE id IN ({marks})", [c.id, *ids])
        provenance.mark(con, [r["id"] for r in before], provenance.OWNER)
    elif b.get("action") == "tag":
        add = tag_set(b.get("tags"))
        if not add:
            raise HTTPException(422, {"errors": ["Type a tag."]})
        for r in before:
            con.execute("UPDATE transactions SET tags=? WHERE id=?", (" ".join(sorted(set(r["tags"]) | add)), r["id"]))
    else:
        raise HTTPException(422, {"errors": ["Unknown action."]})
    con.commit()
    return {"ok": True, "count": len(before), "before": before}
