"""First-time setup on an empty ledger. Reuse existing Plaid connections or start with manual tracking.
Choose a history window and categories before filing bank rows and initializing opening balances."""
from __future__ import annotations
import asyncio
import json
import re
import sqlite3
from datetime import date
from fastapi import APIRouter, HTTPException, Request
from . import bank, db, plaid, service, untrusted_text
from .api import Con
from .api_bank import Bank, _settle
from .api_cards import FINISH_CODES, set_finish
from .engine import month_of
from .inputs import bad, body, flag, opt_text, text, whole

router = APIRouter(prefix="/api/setup")
KIND = {"depository": "cash", "credit": "card", "loan": "loan", "investment": "investment"}
SHORT = {"american express": "Amex", "wells fargo": "Wells Fargo", "charles schwab": "Schwab",
         "jpmorgan chase": "Chase", "chase": "Chase", "bank of america": "Bank of America"}


def _brand(institution: str | None) -> str:
    """"JPMorgan Chase Bank, N.A." -> "Chase": the name people call the bank."""
    s = untrusted_text.clean(institution, 120) or ""
    low = s.lower()
    for k, v in SHORT.items():
        if k in low:
            return v
    return re.sub(r"\b(bank|n\.?a\.?|national association|financial|inc\.?|corp\.?|,)\b", "", s, flags=re.I).strip(" ,-") or s


def _title(s: str) -> str:
    return " ".join(w if any(c.islower() for c in w) or len(w) <= 3 else w.capitalize() for w in s.split())


def suggest(institution: str | None, a) -> str:
    """A name for the ledger account: the bank's own name for it, with the bank in front ("Chase Total Checking").
    The official name only when it's short; "Plaid Gold Standard 0% Interest Checking" is just "Plaid Checking"."""
    brand = _brand(institution)
    official = re.sub(r"[®™]", "", a["official_name"] or "").strip()
    own = _title(official if official and len(official) <= 26 else re.sub(r"[®™]", "", a["name"] or "Account")).strip()
    return own if not brand or brand.lower() in own.lower() else f"{brand} {own}"


def _unique(name: str, account, taken: set[str]) -> str:
    if name.lower() in taken:
        base = f"{name} {account['mask'] or account['id']}"
        name = base
        n = 2
        while name.lower() in taken:
            name = f"{base} ({n})"
            n += 1
    taken.add(name.lower())
    return name


def _needed(con) -> bool:
    return not con.execute("SELECT 1 FROM accounts UNION ALL SELECT 1 FROM transactions LIMIT 1").fetchone()


@router.get("")
def status(b: Bank, con: Con):
    """Whether this ledger still needs setting up, and the connected banks' accounts as setup would make them."""
    saved = con.execute("SELECT value FROM settings WHERE key='internal:bank_setup_receipt'").fetchone()
    info = {"needed": _needed(con), "reserved_names": [n for n, t in bank.DEFAULT_CATEGORIES if t in bank.MOVES],
            "receipt": json.loads(saved[0]) if saved and not _needed(con) else None}
    if not plaid.enabled():
        return {**info, "items": [], "linking": False}
    items = []
    for it in b.execute("SELECT * FROM items ORDER BY id"):
        accts = []
        for a in b.execute("SELECT * FROM accounts WHERE item_id=? ORDER BY id", (it["id"],)):
            kind = KIND.get(a["type"] or "")
            n = b.execute("SELECT COUNT(*), MIN(date) FROM txns WHERE account_id=? AND pending=0", (a["id"],)).fetchone()
            accts.append({"id": a["id"], "name": a["name"], "mask": a["mask"], "type": a["type"], "subtype": a["subtype"],
                          "kind": kind, "suggested": suggest(it["institution"], a), "include": kind is not None,
                          "current": a["current"], "rows": n[0], "first": n[1]})
        items.append({"id": it["id"], "institution": untrusted_text.clean(it["institution"], 120), "brand": _brand(it["institution"]),
                      "color": it["color"], "logo": bool(it["logo"] or it["website"]), "accounts": accts})
    return {**info, "linking": True, "env": plaid.env(), "items": items}


@router.post("")
async def finish(request: Request, b: Bank, con: Con):
    """Pick bank accounts or a manual cash account, history depth, finishes and optional starter categories.
    Bank accounts left out are marked not tracked. Returns what it made."""
    raw = await body(request)
    return await asyncio.to_thread(_finish_locked, b, con, raw)


def _finish_locked(b, con, raw: dict) -> dict:
    # An archived ledger can have stale bank feeds. Resume each existing cursor before mapping,
    # outside the decision lock. Do not exchange a token or create an item a second time.
    if (_needed(con) and plaid.enabled() and raw.get("accounts") and not raw.get("manual")
            and not bank.fresh(b, 300)):
        bank.sync_all(b)
    with bank.settling, con, b:  # one setup at a time, and no settle in between its writes
        return _finish(b, con, raw)


FINISHES = {"Titanium": "495566", "Emerald": "075344", "Cobalt": "173C85",
            "Champagne": "8D663E", "Obsidian": "212229", "Liquid Glass": None, "Foil": None, "Liquid Gold": None}


def _finish_name(value):
    finish = opt_text(value, "Finish")
    if finish and finish not in FINISHES:
        bad("Unknown card finish.")
    return finish


def _categories(con, raw):
    if "categories" not in raw:
        if not con.execute("SELECT 1 FROM categories LIMIT 1").fetchone():
            for i, (name, kind) in enumerate(bank.DEFAULT_CATEGORIES):
                con.execute("INSERT INTO categories(id,name,type,sort) VALUES(?,?,?,?)",
                            (db.next_id(con, "categories"), name, kind, i))
        return
    picks = raw["categories"]
    if not isinstance(picks, list) or not all(isinstance(p, dict) for p in picks):
        bad("Choose a list of categories.")
    fixed = [(n, t, None, None) for n, t in bank.DEFAULT_CATEGORIES if t in bank.MOVES]
    taken = {n.casefold() for n, *_ in fixed}
    selected = []
    for p in picks:
        name = text(p.get("name"), "Category")
        if not name or name.casefold() in taken or p.get("type") not in ("Spending", "Money in"):
            bad("Choose unique names and a Spending or Money in type.")
        taken.add(name.casefold())
        selected.append((name, p["type"], opt_text(p.get("icon"), "Icon"), opt_text(p.get("color"), "Color")))
    if not any(kind == "Money in" for _, kind, *_ in selected):
        bad("Keep at least one Money in category.")
    # Preserve ids referenced by existing favorites or budgets on an otherwise empty ledger.
    for name, kind, *_ in selected:
        existing = con.execute("SELECT type FROM categories WHERE name=?", (name,)).fetchone()
        if existing and existing[0] != kind:
            bad("That category already has a different type.")
    con.execute("UPDATE categories SET active=0 WHERE type IN ('Spending','Money in')")
    for i, values in enumerate(selected + fixed):
        con.execute("INSERT INTO categories(id,name,type,icon,color,sort) VALUES(?,?,?,?,?,?) ON CONFLICT(name) DO UPDATE "
                    "SET active=1,icon=excluded.icon,color=excluded.color,sort=excluded.sort,type=excluded.type",
                    (db.next_id(con, "categories"), *values, i))


def _finish(b, con, raw: dict) -> dict:
    if not _needed(con):
        raise HTTPException(409, {"errors": ["Tally is already set up."]})
    history = raw.get("history", "all")
    windows = {"month": 1, "3months": 3, "year": 12, "all": 0}
    if not isinstance(history, str) or history not in windows:
        bad("Choose this month, 3 months, a year or all available history.")
    manual = flag(raw.get("manual", False), "Manual tracking")
    if not manual and not plaid.enabled():
        raise HTTPException(404)
    picks = raw.get("accounts", [])
    if not isinstance(picks, list) or not all(isinstance(p, dict) for p in picks) or (not picks and not manual):
        bad("Pick the accounts to track.")
    today = service.load(con).today
    chosen: list[tuple[sqlite3.Row, str]] = []
    names: set[str] = set()
    finishes = {}
    if manual and picks:
        bad("Choose manual tracking or bank accounts.")
    if plaid.enabled():
        # On a manual start, a bank that finished connecting late still needs a choice.
        b.execute("UPDATE accounts SET skip=?, tally_account_id=NULL, anchor=0, since=NULL", (int(not manual),))
    for p in picks:
        aid = whole(p.get("id"), "Account")
        if aid in finishes:
            bad("Pick each account once.")
        finishes[aid] = _finish_name(p.get("finish"))
        a = b.execute("SELECT a.*, i.institution FROM accounts a JOIN items i ON i.id=a.item_id WHERE a.id=?",
                      (aid,)).fetchone()
        if not a:
            bad("Unknown bank account.")
        if not flag(p.get("include", True), "Track") or KIND.get(a["type"] or "") is None:
            continue
        name = text(p.get("name"), "Name") or suggest(a["institution"], a)
        chosen.append((a, _unique(name, a, names)))
    if not chosen and not manual:
        bad("Pick at least one account to track.")

    # Where counting starts: the month of the oldest posted row on an account that takes rows, or this month.
    synced = [a["id"] for a, _ in chosen if KIND[a["type"]] in bank.SYNCED_KINDS]
    first = None
    if history == "all" and synced:
        # The day each row's entry would carry: one authorized the day before the oldest posting still fits.
        first = b.execute("SELECT MIN(COALESCE(authorized_date, date)) FROM txns WHERE pending=0 AND account_id IN "
                          f"({','.join('?' * len(synced))})", synced).fetchone()[0]
    start = month_of(date.fromisoformat(first)) if first else today.replace(day=1)
    if windows[history]:
        year, month = divmod(today.year * 12 + today.month - windows[history], 12)
        start = date(year, month + 1, 1)
    db.set_setting(con, "start_month", start.isoformat())

    _categories(con, raw)
    if manual:
        name = text(raw.get("name"), "Name") or "Cash"
        finish = _finish_name(raw.get("finish"))
        tid = db.next_id(con, "accounts")
        con.execute("INSERT INTO accounts(id,name,kind,color) VALUES(?,?,'cash',?)", (tid, name, FINISHES.get(finish)))
        if finish in FINISH_CODES:
            set_finish(con, tid, finish)
        receipt = {"accounts": [{"id": tid, "name": name, "kind": "cash"}], "start": start.isoformat(),
                   "added": 0, "waiting": 0}
        db.set_setting(con, "internal:bank_setup_receipt", json.dumps(receipt))
        return receipt
    made = []
    for i, (a, name) in enumerate(chosen):
        finish = finishes[a["id"]]
        tid = db.next_id(con, "accounts")
        con.execute("INSERT INTO accounts(id,name,kind,bank,start_balance,sort,color) VALUES(?,?,?,?,0,?,?)",
                    (tid, name, KIND[a["type"]], _brand(a["institution"]), i, FINISHES.get(finish)))
        if finish in FINISH_CODES:
            set_finish(con, tid, finish)
        # All history: no start on the inbox, since the bank keeps sending older rows for a few minutes after
        # connecting, and the ledger's start month follows them back (api_bank._settle).
        b.execute("UPDATE accounts SET tally_account_id=?, since=?, skip=0, anchor=1 WHERE id=?",
                  (tid, None if history == "all" else start.isoformat(), a["id"]))
        made.append({"id": tid, "name": name, "kind": KIND[a["type"]]})
    db.set_setting(con, "bank_auto", "1")
    db.set_setting(con, "bank_history", history)
    st = initialize(b, con, made)
    receipt = {"accounts": made, "start": start.isoformat(), "added": 0, "waiting": bank.waiting(b, st)}
    # The opening snapshot must exist before even the first automatic filing. If settlement
    # is interrupted, setup is complete and a routine sync can safely resume it.
    db.set_setting(con, "internal:bank_setup_receipt", json.dumps(receipt))
    con.commit()
    b.commit()
    receipt["added"] = _settle(b, con)
    receipt["waiting"] = bank.waiting(b, st)
    db.set_setting(con, "internal:bank_setup_receipt", json.dumps(receipt))
    return receipt


def initialize(b, con, made: list[dict]) -> service.State:
    """Only newly created accounts get an opening balance. Reconnected accounts retain their history."""
    st = service.load(con)
    bank.anchor(b, con, st, {a["id"] for a in made}, initialize=True)
    return st


def reattach(b, con, iid: int) -> list[dict]:
    """A bank connected again after it was disconnected, on a ledger built from the banks: each of its accounts takes
    back the ledger account it was before (same bank and kind, and the name setup gave it or its last four digits).
    Its inbox starts a few days before
    that account's last entry, so history the ledger already has isn't offered or added a second time. Only where
    exactly one ledger account fits; the rest wait for an explicit choice."""
    st = service.load(con)
    rows = b.execute("SELECT a.*, i.institution FROM accounts a JOIN items i ON i.id=a.item_id "
                     "WHERE a.item_id=? AND a.tally_account_id IS NULL AND a.skip=0 ORDER BY a.id", (iid,)).fetchall()
    taken = {r[0] for r in b.execute("SELECT tally_account_id FROM accounts WHERE tally_account_id IS NOT NULL")}
    done = []
    for a in rows:
        kind = KIND.get(a["type"] or "")
        brand = _brand(a["institution"]).lower()
        same = [x for x in st.accounts if x.kind == kind and (x.bank or "").lower() == brand and brand
                and x.id not in taken and x.id not in st.hidden]
        name = suggest(a["institution"], a).lower()
        hits = [x for x in same if x.name.lower() in (name, f"{name} {a['mask']}".lower())
                or (a["mask"] and a["mask"] in x.name)]
        if kind is None or len(hits) != 1:
            continue
        x = hits[0]
        since = bank.start_for(st, x.id) if kind in bank.SYNCED_KINDS else None
        b.execute("UPDATE accounts SET tally_account_id=?, since=?, skip=0, anchor=1 WHERE id=?", (x.id, since, a["id"]))
        taken.add(x.id)
        done.append({"bank_account": a["name"], "account_id": x.id})
    b.commit()
    return done


def create_linked(b, con, a, name: str, since):
    """Create just the selected account. Other feeds remain available for review."""
    kind = KIND.get(a["type"])
    if not kind:
        bad("Unsupported bank account type.")
    taken = {r[0].lower() for r in con.execute("SELECT name FROM accounts")}
    name = _unique(name or suggest(a["institution"], a), a, taken)
    tid = db.next_id(con, "accounts")
    sort = (con.execute("SELECT MAX(sort) FROM accounts").fetchone()[0] or 0) + 1
    con.execute("INSERT INTO accounts(id,name,kind,bank,sort) VALUES(?,?,?,?,?)",
                (tid, name, kind, _brand(a["institution"]), sort))
    b.execute("UPDATE accounts SET tally_account_id=?, since=?, skip=0, anchor=1 WHERE id=?", (tid, since, a["id"]))
    initialize(b, con, [{"id": tid}])
    return tid
