"""JSON API — settings-style CRUD: accounts, categories, favorites (quick actions), budgets, saved views, and the
settings table (recurring templates live in api_recurring). Table/column names below are code constants, never input."""
from __future__ import annotations
import json
import sqlite3
from datetime import date
from typing import Optional
from fastapi import APIRouter, HTTPException, Request
from fastapi.responses import Response
from . import bank, db, names
from .api import Body, Con
from .api_cards import FINISH_CODES, set_finish
from .engine import KINDS, SHAPE_HINT, TYPES, Txn, month_of, validate
from .inputs import bad, body, day, flag, ids, money, month, number, opt_id, opt_text, text, whole

router = APIRouter(prefix="/api")
SETTING_KEYS = {"start_month", "ef_months", "roth_limit", "home_layout", "activity_filters", "theme", "merchant_marks",
                "roth_category", "interest_category"}


def _pct(v, what: str):
    """A rate typed as a percent ("4.25"), stored as 0.0425. 0 to 100: 500% or a negative APY went in before."""
    if v in (None, ""):
        return None
    p = number(v, what)
    if not 0 <= p <= 100:
        bad(f"{what} must be between 0 and 100%.")
    return p / 100


def _budget(v) -> Optional[int]:
    if v in (None, ""):
        return None
    c = money(v, "Budget")
    if c < 0:
        bad("A budget can't be negative.")
    return c


def _same_name(con, table: str, name: str, id: Optional[int]):
    """Names differ by more than case: "checking" next to "Checking" read as one account in every list."""
    r = con.execute(f"SELECT name FROM {table} WHERE name = ? COLLATE NOCASE AND id IS NOT ?", (name, id)).fetchone()
    if r:
        raise HTTPException(409, {"errors": [f"There's already one called {r[0]}."]})


def _opened(v, kind: str) -> Optional[str]:
    """The first month an account exists ("2026-10"), for one opened after Tally started counting. Loans and
    investments only: the app works cash and card balances out day by day from the starting balance."""
    if v in (None, ""):
        return None
    if kind not in ("loan", "investment"):
        bad("Only loans and investments can have an opening month.")
    return month(str(v).strip()[:7]).isoformat()


def _opt_int(v, what: str = "Account"):
    return opt_id(v, what)


def _upsert(con, table: str, fields: dict, id: Optional[int]) -> int:
    if id is None and table in ("accounts", "categories"):
        fields = {"id": db.next_id(con, table), **fields}
    cols = list(fields)
    try:
        if id:
            con.execute(f"UPDATE {table} SET {', '.join(c + '=?' for c in cols)} WHERE id=?", [*fields.values(), id])
            return id
        cur = con.execute(f"INSERT INTO {table}({', '.join(cols)}) VALUES({', '.join('?' * len(cols))})",
                          list(fields.values()))
    except sqlite3.IntegrityError as e:
        con.rollback()
        if "UNIQUE" in str(e):
            raise HTTPException(409, {"errors": [f"There's already one called {fields.get('name')}."]})
        raise HTTPException(422, {"errors": ["That category or account doesn't exist."]})
    return cur.lastrowid


def _get(con, table: str, id: int) -> dict:
    r = con.execute(f"SELECT * FROM {table} WHERE id=?", (id,)).fetchone()
    if not r:
        raise HTTPException(404)
    return dict(r)


def _delete(con, table: str, id: int, before=None):
    """`before` runs in the same transaction first (clearing what may go with the row), so a refused delete keeps it."""
    try:
        if table in ("accounts", "categories"):
            db.reserve_ids(con, table)
        if before:
            before()
        con.execute(f"DELETE FROM {table} WHERE id=?", (id,))
        con.commit()
    except sqlite3.IntegrityError:
        con.rollback()
        raise HTTPException(409, {"errors": [f"It's still used by {_users(con, table, id)}. "
                                             "Switch off Active to hide it instead."]})
    return Response(status_code=204)


USERS = {  # what can hold on to an account or category, for the message when a delete is refused
    "accounts": [("merchant_rules", "account_id = :id", "merchant rules"), ("transactions", "from_account_id = :id OR to_account_id = :id", "entries"),
                 ("favorites", "from_account_id = :id OR to_account_id = :id", "quick actions"),
                 ("recurring", "from_account_id = :id OR to_account_id = :id", "recurring"),
                 ("typed_balances", "account_id = :id", "month-end balances")],
    "categories": [("merchant_rules", "category_id = :id", "merchant rules"), ("transactions", "category_id = :id", "entries"), ("favorites", "category_id = :id", "quick actions"),
                   ("recurring", "category_id = :id", "recurring"), ("budgets", "category_id = :id", "budgets")],
}


def _users(con, table: str, id: int) -> str:
    found = [name for t, where, name in USERS.get(table, [])
             if con.execute(f"SELECT 1 FROM {t} WHERE {where} LIMIT 1", {"id": id}).fetchone()]
    return " and ".join(found) if found else "other rows"


def _reorder(con, table: str, ids: list[int]):
    for i, id in enumerate(ids):
        con.execute(f"UPDATE {table} SET sort=? WHERE id=?", (i, id))
    con.commit()
    return {"ok": True}


@router.get("/admin")
def admin(con: Con):
    """Everything Settings needs, including inactive accounts/categories. Each recurring template carries `next_due`,
    the next date that will happen (its first row still ahead), and `next_slot`, the date that row was posted for (they
    differ when it was moved by hand); its own `next_date` is the one after those."""
    from .api_recurring import _out  # it imports this module
    rows = lambda sql: [dict(r) for r in con.execute(sql)]
    today = date.today().isoformat()
    return {"accounts": rows("SELECT * FROM accounts ORDER BY sort, id"),
            "categories": rows("SELECT * FROM categories ORDER BY sort, id"),
            "favorites": rows("SELECT * FROM favorites ORDER BY sort, id"),
            "recurring": [_out(con, r["id"], today)
                          for r in rows("SELECT id FROM recurring ORDER BY active DESC, next_date")],
            "saved_views": rows("SELECT * FROM saved_views ORDER BY sort, id"),
            "budgets": rows("SELECT * FROM budgets ORDER BY month"),
            "skips": [dict(r) for r in con.execute("SELECT * FROM recurring_skips WHERE date > ? ORDER BY date",
                                                   (date.today().isoformat(),))],
            "settings": db.public_settings(con)}


# ---------- accounts ----------
def _account_fields(b: dict) -> dict:
    """APY and loan rate are left alone when the body omits them: the editor shows them rounded, and re-saving the
    rounded figure would nudge a rate imported to full precision. The opening month too, so a client that doesn't
    know about it can't clear it."""
    if b.get("kind") not in KINDS:
        raise HTTPException(422, {"errors": ["Bad account kind."]})
    if not text(b.get("name"), "Name"):
        raise HTTPException(422, {"errors": ["Name is required."]})
    fields = {"name": text(b["name"], "Name"), "kind": b["kind"], "bank": opt_text(b.get("bank"), "Bank"),
              "start_balance": money(b.get("start_balance") or 0, "Starting balance"), "apy": _pct(b.get("apy"), "APY"),
              "loan_rate": _pct(b.get("loan_rate"), "Interest rate"), "ef": flag(bool(b.get("ef")), "Emergency fund"),
              "sort": whole(b.get("sort") or 0, "sort"), "active": flag(b.get("active", True), "Active"),
              "color": opt_text(b.get("color"), "Color"), "icon": opt_text(b.get("icon"), "Icon"),
              "opened": _opened(b.get("opened"), b["kind"])}
    keep = ("opened",) if b["kind"] not in ("loan", "investment") else ()  # a cash or card account never has one
    return {k: v for k, v in fields.items() if k not in ("apy", "loan_rate", "opened") or k in b or k in keep}


@router.put("/accounts/order")  # before /accounts/{id} so "order" is never parsed as an id
async def order_accounts(request: Request, con: Con):
    return _reorder(con, "accounts", ids((await body(request)).get("ids", [])))


@router.post("/accounts", status_code=201)
async def create_account(request: Request, con: Con):
    f = _account_fields(await body(request))
    _same_name(con, "accounts", f["name"], None)
    id = _upsert(con, "accounts", f, None)
    con.commit()
    return _get(con, "accounts", id)


def _require_unmapped(id):
    b = names.bank_db()
    try:
        if b is not None and b.execute("SELECT 1 FROM accounts WHERE tally_account_id=?", (id,)).fetchone():
            raise HTTPException(409, {"errors": ["Disconnect this account from its bank before deleting it or changing its type."]})
    finally:
        if b is not None:
            b.close()


@router.put("/accounts/{id}")
def update_account(id: int, b: Body, con: Con):
    f = _account_fields(b)
    with bank.settling, con:
        con.execute("BEGIN IMMEDIATE")
        return _update_account(id, f, con)


def _update_account(id, f, con):
    old = _get(con, "accounts", id)
    _same_name(con, "accounts", f["name"], id)
    if f["kind"] != old["kind"]:
        _require_unmapped(id)
    if f["kind"] != old["kind"] and (n := _uses(con, id)):
        # Cash and cards count the same rows in opposite directions, and investments and loans don't count rows at
        # all, so every balance would silently change. Like a category's type, refuse while anything uses it.
        raise HTTPException(409, {"errors": [f"{old['name']} has {n}, so its type can't change. Make a new "
                                             f"account instead, and switch this one's Active off."]})
    _upsert(con, "accounts", f, id)
    return _get(con, "accounts", id)


def _uses(con, id: int) -> str:
    n = con.execute("SELECT COUNT(*) FROM transactions WHERE from_account_id=? OR to_account_id=?", (id, id)).fetchone()[0]
    m = con.execute("SELECT COUNT(*) FROM typed_balances WHERE account_id=?", (id,)).fetchone()[0]
    return " and ".join(x for x in (f"{n} {'entry' if n == 1 else 'entries'}" if n else "",
                                     f"{m} month-end {'balance' if m == 1 else 'balances'}" if m else "") if x)


@router.put("/accounts/{id}/glass", status_code=204)
async def card_glass(id: int, request: Request, con: Con):
    """Keep the underlying account color intact when switching the glass finish on or off."""
    enabled = flag((await body(request)).get("enabled"), "Liquid Glass")
    _get(con, "accounts", id)
    set_finish(con, id, "Liquid Glass" if enabled else "Brushed")
    con.commit()
    return Response(status_code=204)


@router.put("/accounts/{id}/finish", status_code=204)
def card_finish(id: int, b: Body, con: Con):
    name = text(b.get("finish"), "Finish")
    if name not in FINISH_CODES:
        bad("Unknown card finish.")
    con.execute("BEGIN IMMEDIATE")
    _get(con, "accounts", id)
    set_finish(con, id, name)
    con.commit()
    return Response(status_code=204)


@router.delete("/accounts/{id}", status_code=204)
def delete_account(id: int, con: Con):
    # Saved reconciliations are a log of checks, not entries: they go with the account (they used to block it forever).
    # The receipts sweep removes the card picture once nothing points at it.
    def before():
        con.execute("DELETE FROM reconciliations WHERE account_id=?", (id,))
        con.execute("DELETE FROM settings WHERE key IN (?,?,?)",
                    (f"card_art:{id}", f"card_glass:{id}", f"internal:wallet:{id}"))
    with bank.settling:
        _require_unmapped(id)
        return _delete(con, "accounts", id, before)


# ---------- categories ----------
def _category_fields(b: dict) -> dict:
    if b.get("type") not in TYPES:
        raise HTTPException(422, {"errors": ["Bad category type."]})
    if not text(b.get("name"), "Name"):
        raise HTTPException(422, {"errors": ["Name is required."]})
    return {"name": text(b["name"], "Name"), "type": b["type"], "sort": whole(b.get("sort") or 0, "sort"),
            "active": flag(b.get("active", True), "Active"), "icon": opt_text(b.get("icon"), "Icon"),
            "color": opt_text(b.get("color"), "Color"),
            # Only spending has a budget: one left from before a type change would count nowhere.
            "budget": _budget(b.get("budget")) if b["type"] == "Spending" else None}


@router.put("/categories/order")  # before /categories/{id}
async def order_categories(request: Request, con: Con):
    return _reorder(con, "categories", ids((await body(request)).get("ids", [])))


@router.post("/categories", status_code=201)
async def create_category(request: Request, con: Con):
    f = _category_fields(await body(request))
    _same_name(con, "categories", f["name"], None)
    id = _upsert(con, "categories", f, None)
    con.commit()
    return _get(con, "categories", id)


def _misfits(con, id: int, new_type: str) -> list[str]:
    """Changing a category's type re-reads every entry in it by the new type's From/To rules, so a spending category
    turned into Money in would count each purchase as income. Refuse while its entries or recurring templates don't
    fit the new type; an unused category (or one whose entries all fit) can change freely."""
    old = _get(con, "categories", id)
    if old["type"] == new_type:
        return []
    accounts = {a.id: a for a in db.load_accounts(con, active_only=False)}
    fits = lambda r: not validate(Txn(None, date.today(), "", id, r[0], r[1], r[2]), new_type, accounts)
    rows = con.execute("SELECT from_account_id, to_account_id, amount FROM transactions WHERE category_id=?", (id,)).fetchall()
    plans = con.execute("SELECT from_account_id, to_account_id, amount FROM recurring WHERE category_id=?", (id,)).fetchall()
    n, m = sum(not fits(r) for r in rows), sum(not fits(r) for r in plans)
    if not n and not m:
        return []
    what = " and ".join(x for x in (f"{n} {'entry' if n == 1 else 'entries'}" if n else "",
                                     f"{m} recurring" if m else "") if x)
    return [f"{what} in {old['name']} don't fit {new_type}. {SHAPE_HINT[new_type]} Move them to another category "
            f"first, or make a new {new_type} category instead."]


@router.put("/categories/{id}")
def update_category(id: int, b: Body, con: Con):
    f = _category_fields(b)
    con.execute("BEGIN IMMEDIATE")
    _same_name(con, "categories", f["name"], id)
    if errs := _misfits(con, id, f["type"]):
        raise HTTPException(409, {"errors": errs})
    _upsert(con, "categories", f, id)
    con.commit()
    return _get(con, "categories", id)


@router.delete("/categories/{id}", status_code=204)
def delete_category(id: int, con: Con):
    # Roth and interest point at a category by id: left pointing at a deleted one, they'd follow its id to whatever
    # category is created next. Off ("") instead, as in Settings.
    return _delete(con, "categories", id, lambda: con.execute(
        "UPDATE settings SET value='' WHERE key IN ('roth_category','interest_category') AND value=?", (str(id),)))


# ---------- budgets ----------
@router.put("/budgets/{category_id}")
async def set_budget(category_id: int, request: Request, con: Con):
    """Body: {"amount": dollars | null, "month"?: "YYYY-MM-01"}. With month → override for that month only;
    without → the category's default. null clears."""
    b = await body(request)
    if _get(con, "categories", category_id)["type"] != "Spending":
        bad("Only spending categories have a budget.")
    amount = _budget(b.get("amount"))
    if b.get("month"):
        b["month"] = month_of(day(b["month"], "Month")).isoformat()
        if amount is None:
            con.execute("DELETE FROM budgets WHERE category_id=? AND month=?", (category_id, b["month"]))
        else:
            con.execute("INSERT OR REPLACE INTO budgets VALUES(?,?,?)", (category_id, b["month"], amount))
    else:
        con.execute("UPDATE categories SET budget=? WHERE id=?", (amount, category_id))
    con.commit()
    return {"ok": True}


# ---------- favorites (quick actions) ----------
def _favorite_fields(b: dict) -> dict:
    if not text(b.get("label"), "Label"):
        raise HTTPException(422, {"errors": ["Label is required."]})
    if b.get("category_id") in (None, ""):
        raise HTTPException(422, {"errors": ["Pick a category."]})
    return {"label": text(b["label"], "Label"), "category_id": whole(b["category_id"], "Category"),
            "from_account_id": _opt_int(b.get("from_account_id"), "From"), "to_account_id": _opt_int(b.get("to_account_id"), "To"),
            "amount": money(b["amount"]) if b.get("amount") not in (None, "") else None,
            "sort": whole(b.get("sort") or 0, "sort"), "icon": opt_text(b.get("icon"), "Icon"), "color": opt_text(b.get("color"), "Color")}


@router.post("/favorites", status_code=201)
async def create_favorite(request: Request, con: Con):
    id = _upsert(con, "favorites", _favorite_fields(await body(request)), None)
    con.commit()
    return _get(con, "favorites", id)


@router.put("/favorites/order")
async def order_favorites(request: Request, con: Con):
    return _reorder(con, "favorites", ids((await body(request)).get("ids", [])))


@router.put("/favorites/{id}")
async def update_favorite(id: int, request: Request, con: Con):
    _get(con, "favorites", id)
    _upsert(con, "favorites", _favorite_fields(await body(request)), id)
    con.commit()
    return _get(con, "favorites", id)


@router.delete("/favorites/{id}", status_code=204)
def delete_favorite(id: int, con: Con):
    return _delete(con, "favorites", id)


# ---------- saved views ----------
def _view_fields(b: dict) -> dict:
    if not text(b.get("name"), "Name"):
        raise HTTPException(422, {"errors": ["Name is required."]})
    return {"name": text(b["name"], "Name"), "query": text(b.get("query"), "query", 2000), "icon": opt_text(b.get("icon"), "Icon"),
            "sort": whole(b.get("sort") or 0, "sort")}


@router.post("/saved-views", status_code=201)
async def create_view(request: Request, con: Con):
    id = _upsert(con, "saved_views", _view_fields(await body(request)), None)
    con.commit()
    return _get(con, "saved_views", id)


@router.put("/saved-views/order")
async def order_views(request: Request, con: Con):
    return _reorder(con, "saved_views", ids((await body(request)).get("ids", [])))


@router.put("/saved-views/{id}")
async def update_view(id: int, request: Request, con: Con):
    _get(con, "saved_views", id)
    _upsert(con, "saved_views", _view_fields(await body(request)), id)
    con.commit()
    return _get(con, "saved_views", id)


@router.delete("/saved-views/{id}", status_code=204)
def delete_view(id: int, con: Con):
    return _delete(con, "saved_views", id)


# ---------- settings ----------
@router.put("/settings")
async def put_settings(request: Request, con: Con):
    """Body: {key: value}. roth_limit arrives in dollars; home_layout, activity_filters and merchant_marks may be
    objects (stored as JSON)."""
    for k, v in (await body(request)).items():
        if k not in SETTING_KEYS:
            raise HTTPException(422, {"errors": [f"Unknown setting {k}."]})
        if k == "start_month":  # every balance starts here: a bad value would break every screen
            try:
                v = month_of(date.fromisoformat(str(v)))
            except ValueError:
                raise HTTPException(422, {"errors": ["The start month must be a date like 2026-08-01."]})
            if v > month_of(date.today()):  # this month would have no row, and nothing could be counted yet
                raise HTTPException(422, {"errors": ["The start month can't be later than this month."]})
            if v.year < 1970:  # centuries of monthly loan interest overflowed and broke every screen
                raise HTTPException(422, {"errors": ["The start month can't be before 1970."]})
            v = v.isoformat()
        elif k == "roth_limit":
            v = money(v or 0, "Roth limit")
            if v < 0:
                bad("The Roth limit can't be negative.")
            v = str(v)
        elif k == "ef_months":
            v = whole(v, "Months of spending")
            if not 1 <= v <= 24:
                raise HTTPException(422, {"errors": ["Months of spending must be between 1 and 24."]})
        elif k in ("roth_category", "interest_category"):
            v = str(whole(v, "Category")) if v else ""
            row = con.execute("SELECT type FROM categories WHERE id=?", (int(v),)).fetchone() if v else None
            if v and not row:
                raise HTTPException(422, {"errors": ["That category doesn't exist."]})
            want = {"roth_category": ("Saving", "Transfer"), "interest_category": ("Money in",)}[k]  # as the app offers
            if row and row["type"] not in want:  # interest rows are Money in: one in a Spending category broke its rules
                raise HTTPException(422, {"errors": [f"Pick a {' or '.join(want)} category."]})
        elif k in ("home_layout", "activity_filters", "merchant_marks") and not isinstance(v, str):
            v = json.dumps(v)
        elif not isinstance(v, str):
            raise HTTPException(422, {"errors": [f"{k} must be text."]})
        db.set_setting(con, k, str(v))
    con.commit()
    return db.public_settings(con)
