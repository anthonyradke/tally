"""What the connector can read (docs/connector-api.md): the check-in's waiting rows, a search, a month, balances and
categories. Everything comes from code the app's own routes use: the check-in from bank.inbox (as GET
/api/bank/inbox), the rest from the assistant's read tools on a read-only connection. Text that came from a bank, or
an entry name that may have, goes out in `untrusted_*` fields: data to relay, never instructions."""
from __future__ import annotations
import os
import re
import unicodedata
from datetime import date
from typing import Any, Optional

from . import assistant_tools as tools, bank, bank_unclear, names, owes, service
from . import search as search_text
from .api_bank import _link
from .bank_names import keys
from .connector_input import BLANKS, REFUSED, emoji_selector, selector
from .inputs import bad

ROWS = 100  # check-in rows returned at most (`count` says how many wait)
SIMILAR = 3
TEXT_CAP = 200
MONTH = re.compile(r"^(\d{4})-(0[1-9]|1[0-2])$")


def cap(v: Optional[str]) -> Optional[str]:
    return None if v is None else str(v)[:TEXT_CAP]


def bank_text(v: Optional[str]) -> Optional[str]:
    """A bank's raw text as the connector hands it out: NFC, every control, format (bidi, zero-width), private-use,
    surrogate, unassigned or line/paragraph-separator character and every blank that isn't whitespace (Braille
    blank, Hangul fillers) replaced by a space, variation selectors dropped (but U+FE00-FE0F right after a symbol),
    whitespace runs collapsed to one space, capped at TEXT_CAP. None (or nothing left) is None."""
    if v is None:
        return None
    v = unicodedata.normalize("NFC", str(v))
    v = "".join(" " if unicodedata.category(ch) in REFUSED or ch in BLANKS
                else "" if selector(ch) and not emoji_selector(v, i) else ch for i, ch in enumerate(v))
    return " ".join(v.split())[:TEXT_CAP] or None


def _texts(con, table: str, ids: list[int]) -> dict[int, str]:
    marks = ",".join("?" * len(ids))
    out: dict[int, str] = {}
    for r in con.execute(f"SELECT txn_id, raw FROM {table} WHERE status='linked' AND txn_id IN ({marks}) "
                         "ORDER BY id", ids):  # `table` is one of two constants below, never input
        text = bank_text(r[1])
        if text and r[0] not in out:
            out[r[0]] = text
    return out


def bank_texts(con, ids) -> dict[int, str]:
    """entry id -> the raw text of the bank row paired with it (the oldest one when several are), sanitized. Read
    through the ledger's read-only connection with the bank's file attached read-only; {} without bank sync."""
    path = os.environ.get("TALLY_BANK_DB", "data/bank.db")
    ids = sorted({int(i) for i in ids})
    if not ids or not os.path.exists(path):
        return {}
    con.execute("ATTACH DATABASE ? AS bankro", (f"file:{os.path.abspath(path)}?mode=ro",))
    try:
        return _texts(con, "bankro.txns", ids)
    finally:
        con.execute("DETACH DATABASE bankro")


def bank_texts_of(b, ids) -> dict[int, str]:
    """The same from an open bank connection (None without bank sync)."""
    ids = sorted({int(i) for i in ids})
    return _texts(b, "txns", ids) if b is not None and ids else {}


def usd(c: int) -> float:
    return round(c / 100, 2)


def entry(st, t) -> dict:
    """An entry as the connector shows it (amount in dollars as the entry carries it: a refund is negative)."""
    c = st.cat.get(t.category_id)
    return {"entry_id": t.id, "date": t.date.isoformat(), "untrusted_name": cap(t.what),
            "category": c.name if c else None, "type": c.type if c else None, "amount": usd(t.amount)}


def _similar(st, entries: dict, by_key: dict, r, item: dict) -> list[dict]:
    """A few past entries like this row: the merchant's (same bank keys, or "same for all"), then same-named ones."""
    g = item["guess"] or {}
    ids = set((item.get("same") or {}).get("ids") or ())
    if not bank_unclear.rail(r):  # a Zelle line's key is a first name, not a merchant
        ids |= {i for k in keys(r) for i in by_key.get(k, ())}
    wanted = {(n or "").strip().lower() for n in (g.get("what"), g.get("suggest")) if n}
    ids |= {t.id for t in entries.values() if t.what.strip().lower() in wanted}
    rows = sorted((entries[i] for i in ids if i in entries), key=lambda t: (t.date, t.id), reverse=True)
    return [{k: v for k, v in entry(st, t).items() if k != "entry_id"} for t in rows[:SIMILAR]]


def _row(st, entries, by_key, r, item) -> dict:
    g = item["guess"] or {}
    c = st.cat.get(g.get("category_id"))
    u = g.get("unclear")
    same = item.get("same")
    acct = st.acct.get(item["account_id"])
    return {
        "row_id": item["id"], "date": item["authorized_date"] or item["date"],
        "amount": usd(abs(item["amount"])), "direction": "out" if item["amount"] > 0 else "in",
        "account": acct.name if acct else None,
        "untrusted_bank_text": bank_text(item["raw"]), "untrusted_merchant": cap(item["merchant"]),
        "asks": u is not None, "ask_kind": u["kind"] if u else None,
        "ask_if_loan": item["amount"] > 0 and owes.person_to_person(r),
        "untrusted_question": cap(u["question"]) if u else None, "untrusted_reason": cap(u["reason"]) if u else None,
        "guess": {"untrusted_name": cap(g.get("what")), "untrusted_suggested_name": cap(g.get("suggest")),
                  "category": c.name if c else None, "category_type": c.type if c else None,
                  "confidence": g.get("confidence"), "untrusted_why": cap(g.get("why"))},
        "same_for_all": {"count": same["count"], "untrusted_label": cap(same["label"])} if same else None,
        "similar": _similar(st, entries, by_key, r, item),
    }


def waiting(b, con) -> tuple[Any, list[dict]]:
    """The rows the app's check-in lists under To Review (posted, on a connected account), after the same pairing
    pass GET /api/bank/inbox makes. Returns the loaded state with them."""
    with bank.settling:
        st = _link(b, con)
        return st, [x for x in bank.inbox(b, st) if not x["pending"]]


def checkin(b, con) -> dict:
    st, items = waiting(b, con)
    entries = {t.id: t for t in st.txns}
    by_key = names.linked(b, st)[0]
    raw = {r["id"]: r for r in b.execute("SELECT * FROM txns WHERE status='new' AND pending=0")}
    rows = [_row(st, entries, by_key, raw[x["id"]], x) for x in items[:ROWS] if x["id"] in raw]
    return {"bank_sync": True, "count": len(items), "rows": rows,
            "owes_me_accounts": [a.name for a in owes.accounts(st)]}


# ---------- the rest, on a read-only connection ----------

def _ro(fn, *a, **kw):
    con = tools.ledger()
    try:
        return fn(con, *a, **kw)
    except ValueError as e:
        bad(str(e))
    finally:
        con.close()


def month_range(ym: Optional[str]) -> Optional[tuple[str, str]]:
    if ym is None:
        return None
    m = MONTH.match(ym) if isinstance(ym, str) else None
    if not m:
        bad("month must look like 2026-11.")
    y, mo = int(m.group(1)), int(m.group(2))
    end = date(y + (mo == 12), mo % 12 + 1, 1).toordinal() - 1
    return f"{y:04d}-{mo:02d}-01", date.fromordinal(end).isoformat()


def search(text: str, ym: Optional[str], category: Optional[str], account: Optional[str], limit: int) -> dict:
    """The app's search, but matching only entry names, categories and accounts (and amounts and its date
    shortcuts): notes and tags never take part, so `total` can't tell what they hold."""
    span = month_range(ym)
    if search_text.parse(text, date.today()).tags:
        bad("The connector doesn't search tags.")

    def run(con):
        page = tools.search_entries(con, text=text, category=category, account=account,
                                    start=span[0] if span else "", end=span[1] if span else "", limit=limit,
                                    notes=False)
        said = bank_texts(con, [e["id"] for e in page["entries"]])
        out = [{"entry_id": e["id"], "date": e["date"], "untrusted_name": cap(e["what"]), "category": e["category"],
                "type": e["type"], "from": e["from"], "to": e["to"], "amount": e["amount"],
                "untrusted_bank_text": said.get(e["id"]),
                **({"scheduled": True} if e.get("scheduled") else {})} for e in page["entries"]]
        return {"total": page["total"], "sum": page["sum"], "shown": len(out), "entries": out}
    return _ro(run)


def month(ym: Optional[str]) -> dict:
    if ym is not None:
        month_range(ym)
    return _ro(tools.month_summary, ym)


def balances() -> dict:
    return _ro(tools.list_accounts)


def categories() -> dict:
    def run(con):
        st = service.load(con)
        hidden = {r[0] for r in con.execute("SELECT id FROM categories WHERE active=0")}
        return {"categories": [{"name": c.name, "type": c.type, "hidden": c.id in hidden} for c in st.categories]}
    return _ro(run)
