"""JSON API core: bootstrap + transactions. Thin by design: rules live in engine/service; this shapes I/O.
Amounts are integer cents on the wire except request bodies, which carry dollars (see ios/Tally/Models.swift).
Companion routers: api_ops (reconcile, month end), api_admin (settings CRUD), api_recurring, api_files (receipts).
Every route takes `con: Con`, a connection that lives exactly as long as the request (db.session)."""
from __future__ import annotations
import os
import sqlite3
import uuid
from dataclasses import replace
from datetime import date
from typing import Annotated, Optional
from fastapi import APIRouter, Depends, HTTPException
from . import bank, bulk as bulk_edit, db, notable, owes, provenance, recurring, recurring_detect, search, service
from .engine import validate
from .entries import META_COLS, _client_id, _full, _in_range, _landed, _parse, _remove, _sent, _txn, _write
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


def _meta(con) -> dict[int, dict]:
    return {r["id"]: dict(r) for r in con.execute(f"SELECT id,{','.join(META_COLS)} FROM transactions")}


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
    if recurring.due(con, date.today()):
        recurring.generate(con, date.today())
    st = service.load(con)
    goal, progress = st.ef()
    acc_x, cat_x = _by_id(con, "accounts"), _by_id(con, "categories")
    rows = lambda sql: [dict(r) for r in con.execute(sql)]
    settings = {r["key"]: r["value"] for r in con.execute("SELECT * FROM settings")}
    return {"today": st.today.isoformat(), "start": st.start.isoformat(),
            "accounts": [_acct(a, acc_x.get(a.id, {})) for a in st.accounts],
            "categories": [_cat(c, cat_x.get(c.id, {})) for c in st.categories],
            "favorites": rows("SELECT * FROM favorites ORDER BY sort, id"),
            "budgets": rows("SELECT * FROM budgets"),
            "recurring": rows("SELECT * FROM recurring WHERE active=1 ORDER BY next_date"),
            "saved_views": rows("SELECT * FROM saved_views ORDER BY sort, id"),
            "tags": _tags(con), "settings": settings, "daily": st.daily(), "months": [_row(r) for r in st.rows],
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
    first, last = day(start, "Start") if start else None, day(end, "End") if end else None
    categories = {c.id: c for c in db.load_categories(con, active_only=False)}
    account_map = {a.id: a for a in db.load_accounts(con, active_only=False)}
    meta = _meta(con)
    items = db.load_txns(con)
    if what is not None:
        name = what.strip().lower()
        items = [t for t in items if t.what.lower() == name]
    s = search.parse(q, date.today()) if what is None else search.Query()
    if s.min is not None:
        items = [t for t in items if abs(t.amount) >= s.min]
    if s.max is not None:
        items = [t for t in items if abs(t.amount) <= s.max]
    if s.first:
        items = [t for t in items if s.first <= t.date <= s.last]
    for tg in (s.tags if notes else ()):
        items = [t for t in items if tg in (meta.get(t.id, {}).get("tags") or "").split()]
    exact: set[int] = set()
    if s.text:
        # Every word has to match somewhere, not necessarily in the same field: "trader groceries" finds Trader
        # Joe's in Groceries. Rows whose amount is the number typed come first.
        # Besides its own words: what kind of entry it is, its accounts' banks and kinds, and (for the app's search,
        # not the connector's) the bank's own text for the row it came from.
        ws, kept = search.words(s.text), []
        said = _bank_words() if notes else {}

        def names_of(t) -> list[str]:
            m = meta.get(t.id, {})
            out = [t.what, *((m.get("note") or "", m.get("tags") or "") if notes else ()), categories[t.category_id].name,
                   search.kind_words(categories[t.category_id].type, t.amount), said.get(t.id or 0, "")]
            for a in (t.from_id, t.to_id):
                if a in account_map:
                    acc = account_map[a]
                    out += [acc.name, acc.bank or "", search.KIND_WORDS.get(acc.kind, "")]
            return out
        rows = [(t, names_of(t)) for t in items]
        guess = search.unmatched(ws, [(n, t.amount) for t, n in rows])
        for t, names in rows:
            if level := search.match(ws, names, t.amount, guess):
                kept.append(t)
                if level == search.EXACT:
                    exact.add(t.id)
        items = kept
    if category:
        items = [t for t in items if t.category_id == category]
    if account:
        items = [t for t in items if account in (t.from_id, t.to_id)]
    if accounts.strip():
        try:
            ids = {int(x) for x in accounts.split(",") if x.strip()}
        except ValueError:
            bad("accounts is a list of account ids.")
        items = [t for t in items if t.from_id in ids or t.to_id in ids]
    if types := {x.strip() for x in type.split(",") if x.strip()}:
        items = [t for t in items if categories[t.category_id].type in types]
    if first:
        items = [t for t in items if t.date >= first]
    if last:
        items = [t for t in items if t.date <= last]
    if amount_min is not None:
        items = [t for t in items if abs(t.amount) >= money(amount_min, "Minimum")]
    if amount_max is not None:
        items = [t for t in items if abs(t.amount) <= money(amount_max, "Maximum")]
    if tag and notes:
        items = [t for t in items if tag.lower().lstrip("#") in (meta.get(t.id, {}).get("tags") or "").split()]
    if group:
        items = [t for t in items if meta.get(t.id, {}).get("split_group") == group]
    key = (lambda t: (abs(t.amount), t.id or 0)) if sort == "amount" else (lambda t: (t.date, t.id or 0))
    items.sort(key=key, reverse=(dir != "asc"))
    if exact_first:
        items.sort(key=lambda t: t.id not in exact)  # stable: each part keeps its order
    by_type: dict[str, int] = {}
    for t in items:
        ty = categories[t.category_id].type
        by_type[ty] = by_type.get(ty, 0) + t.amount
    offset, limit = max(0, offset), max(0, limit)  # a negative one sliced from the end
    return {"total": len(items), "sum": sum(t.amount for t in items), "by_type": by_type,
            "exact": sum(t.id in exact for t in items),
            "items": [_txn(t, meta.get(t.id)) for t in items[offset:offset + limit]]}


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
    if cid and (done := _landed(con, cid)):
        return done[0]
    st = service.load(con)
    t, meta = _parse(b)
    try:
        tid = _write(st, t, {**meta, "client_id": cid})
        provenance.mark(con, [tid], provenance.OWNER)
    except sqlite3.IntegrityError:  # the same entry arrived twice at once and the other one won
        con.rollback()
        if cid and (done := _landed(con, cid)):
            return done[0]
        raise
    con.commit()
    return _full(con, [tid])[0]


@router.post("/transactions/split", status_code=201)
def create_split(b: Body, con: Con):
    """Body: {"lines": [TxnInput, ...], "client_id"?: str}. All lines validate before any is written; they share one
    split_group. Line i stores client_id "<id>:<i>", so a retried split returns the rows already written."""
    cid = _client_id(b)
    if cid and (done := _landed(con, f"{cid}:%")):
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
    con.commit()
    rows = {r["id"]: r for r in _full(con, ids)}
    return [rows[i] for i in ids]


@router.post("/transactions/{txn_id}/split")
def split_purchase(txn_id: int, b: Body, con: Con):
    """Keep the original id, metadata and bank link. Move only others' shares to receivables."""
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
    if original["split_group"] or t.amount != expected:
        raise HTTPException(409, {"errors": ["Purchase changed. Refresh and check the split."]})
    if st.cat[t.category_id].type != "Spending" or t.amount < len(people) + 1:
        bad("Split a purchase with at least one cent per person.")
    if not any(c.id == category and c.type == "Transfer" for c in st.categories):
        bad("Choose a transfer category.")
    allowed = {a.id for a in owes.accounts(st) if a.kind == "cash" and a.id != t.from_id}
    if not set(people) <= allowed:
        bad("Choose active owes-me cash accounts.")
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
    st = service.load(con)
    if not any(t.id == txn_id for t in st.txns):
        raise HTTPException(404)
    t, meta = _parse(b, txn_id)
    _write(st, t, _sent(b, meta))
    provenance.mark(con, [txn_id], provenance.OWNER)
    con.commit()
    return _full(con, [txn_id])[0]


@router.delete("/transactions/{txn_id}")
def delete_txn(txn_id: int, con: Con):
    gone = _remove(con, [txn_id])
    if not gone:
        raise HTTPException(404)
    return gone[0]


@router.post("/transactions/restore", status_code=201)
def restore(b: Body, con: Con):
    """Undo for deletes. Body: {"rows": [Txn, ...]} as returned by a delete. Puts each row back exactly: same id
    (so it sorts where it was), note, tags, split, receipt and recurring link."""
    from .api_files import has_receipt
    st = service.load(con)
    rows = b.get("rows", [])
    if not isinstance(rows, list) or not all(isinstance(r, dict) for r in rows):
        raise HTTPException(422, {"errors": ["rows must be a list of entries."]})
    ids = []
    for r in rows:
        t, meta = _parse(r, whole(r.get("id"), "id"))
        _in_range(st, t.date, restoring=True)
        if con.execute("SELECT 1 FROM transactions WHERE id=?", (t.id,)).fetchone():
            raise HTTPException(409, {"errors": ["That entry is already back."]})
        if t.category_id not in st.cat or any(a and a not in st.acct for a in (t.from_id, t.to_id)):
            raise HTTPException(422, {"errors": ["Its category or account no longer exists."]})
        if errs := validate(t, st.cat[t.category_id].type, st.acct):  # its category's type changed since
            raise HTTPException(422, {"errors": [f"It no longer fits {st.cat[t.category_id].name}.", *errs]})
        receipt = r.get("receipt") if isinstance(r.get("receipt"), str) and has_receipt(r["receipt"]) else None
        rid = opt_id(r.get("recurring_id"), "recurring_id")
        if rid and not con.execute("SELECT 1 FROM recurring WHERE id=?", (rid,)).fetchone():
            rid = None
        kept = con.execute("SELECT json_extract(row, '$.slot') FROM deleted WHERE txn_id=?", (t.id,)).fetchone()
        slot = kept[0] if kept and rid else None  # the date its template posted it for, kept server-side
        if rid and con.execute("SELECT 1 FROM transactions WHERE recurring_id=? AND COALESCE(slot, date)=?",
                               (rid, slot or t.date.isoformat())).fetchone():
            raise HTTPException(409, {"errors": [f"{t.what or 'That entry'} is already in for that date."]})
        con.execute(
            "INSERT INTO transactions(id,date,what,category_id,from_account_id,to_account_id,amount,note,tags,"
            "split_group,receipt,recurring_id,slot) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
            (t.id, t.date.isoformat(), t.what, t.category_id, t.from_id, t.to_id, t.amount, meta["note"],
             meta["tags"], meta["split_group"], receipt, rid, slot))
        if rid:  # back again: no longer a skipped date
            con.execute("DELETE FROM recurring_skips WHERE recurring_id=? AND date IN (?, ?)",
                        (rid, slot or t.date.isoformat(), t.date.isoformat()))
        ids.append(t.id)
    if ids:
        con.execute(f"DELETE FROM deleted WHERE txn_id IN ({','.join('?' * len(ids))})", ids)
    con.commit()
    return _full(con, ids) if ids else []


@router.post("/transactions/bulk")
def bulk(b: Body, con: Con):
    """Body: {"ids": [...], "action": "delete" | "recategorize" | "tag" | "account", "category_id"?: int,
    "tags"?: [..], "account_id"?: int, "side"?: "from" | "to" | "each" (see bulk.move)}, or {"action": "revert",
    "rows": before} to undo a recategorize, tag or account change. Delete returns the removed rows for Undo; the others return `before` (each
    row's category and tags as they were, and its accounts after an account change) for revert. Recategorize and
    account changes check every row against its category's From/To rules first: moving spending into an income
    category would count it as income. `count` is the rows that exist."""
    if b.get("action") == "revert":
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
