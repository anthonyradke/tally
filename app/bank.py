"""Bank sync: transactions from Plaid, paired with the ledger's entries, and a best guess for the ones nobody has
entered yet.

The bank's rows live in their own database (TALLY_BANK_DB, default data/bank.db), not in tally.db. The ledger stays
exactly what it was, and copies of tally.db (the nightly snapshots, the Mac's iCloud copy) never carry the
connections' access tokens. A bank row points at the entry it stands for by id (`txn_id`); `link()` checks every
such pointer against the ledger and re-pairs rows whose entry has gone, so the ledger can be replaced (a fresh copy
of the real one, in Tally Lab) without the two drifting apart.

How a row becomes an entry, best first:
  1. It pairs with an entry already in the ledger: same account, same size, same direction, within WINDOW days.
  2. Explicit merchant rules take priority over history. Otherwise, guess the most common name and category from
     previously paired entries for the same merchant.
  3. A transfer: a row of the opposite sign and the same size on another connected account within a few days (a
     card payment shows on the checking account and on the card); see bank_moves. A merchant whose history is a
     transfer looks for its other side first, so both sides become one entry. Only an obvious pair (both rows say
     it's a move) is filed by itself; the rest are asked about (bank_unclear).
  4. Plaid's own category, mapped onto yours by what your history did with it, else by name.
"""
from __future__ import annotations
import logging
from contextlib import closing
import os
import re
import sqlite3
import threading
import weakref
from collections import Counter
from concurrent.futures import ThreadPoolExecutor
from dataclasses import dataclass, replace
from datetime import date, datetime, timedelta, timezone
from typing import Optional

from . import bank_offsets, names as naming, plaid, rules, untrusted_text
from .bank_moves import PAIR_DAYS, SURE_PFC, app, by_plaid, maybe, obvious, pairs
from .bank_nameless import nameless
from .bank_names import _generic, _title, clean, keys, name_for  # noqa: F401 - bank.clean, bank.keys, ... for callers
from .engine import Txn, balances, validate

log = logging.getLogger(__name__)

WINDOW = 3  # days between the bank's date and the entry's; PAIR_DAYS (bank_moves) for an entry with both sides
SYNCED_KINDS = ("cash", "card")  # loans and investments follow typed balances; only their balances come across
FRESH_DAYS = 30  # how far back the inbox starts on an account with no entries yet

SCHEMA = """
CREATE TABLE IF NOT EXISTS items(
  id INTEGER PRIMARY KEY, item_id TEXT UNIQUE NOT NULL, access_token TEXT NOT NULL, institution TEXT,
  cursor TEXT, error TEXT, created_at TEXT NOT NULL DEFAULT (datetime('now')), synced_at TEXT);
CREATE TABLE IF NOT EXISTS accounts(
  id INTEGER PRIMARY KEY, item_id INTEGER NOT NULL REFERENCES items(id) ON DELETE CASCADE,
  plaid_id TEXT UNIQUE NOT NULL, name TEXT NOT NULL, official_name TEXT, mask TEXT, type TEXT, subtype TEXT,
  tally_account_id INTEGER, current INTEGER, available INTEGER, balance_at TEXT);
CREATE TABLE IF NOT EXISTS txns(
  id INTEGER PRIMARY KEY AUTOINCREMENT, plaid_id TEXT UNIQUE NOT NULL,
  account_id INTEGER NOT NULL REFERENCES accounts(id) ON DELETE CASCADE,
  date TEXT NOT NULL, authorized_date TEXT, raw TEXT NOT NULL DEFAULT '', merchant TEXT, entity TEXT,
  counterparty TEXT, amount INTEGER NOT NULL, pending INTEGER NOT NULL DEFAULT 0, pending_id TEXT,
  pfc TEXT, pfc_detail TEXT, logo TEXT,
  status TEXT NOT NULL DEFAULT 'new' CHECK(status IN ('new','linked','ignored')),
  txn_id INTEGER, how TEXT, decided_at TEXT, created_at TEXT NOT NULL DEFAULT (datetime('now')));
CREATE TABLE IF NOT EXISTS meta(key TEXT PRIMARY KEY, value TEXT);
CREATE INDEX IF NOT EXISTS txns_account ON txns(account_id, date);
CREATE INDEX IF NOT EXISTS txns_txn ON txns(txn_id);
CREATE TABLE IF NOT EXISTS forgotten(account INTEGER NOT NULL, day TEXT NOT NULL, amount INTEGER NOT NULL,
  raw TEXT NOT NULL, PRIMARY KEY(account, day, amount, raw));
"""


# Added after the first tables (2026-11-24): where the inbox starts on an account, an answered "not one of mine", a
# ledger account made from the bank and initialized at the bank's balance (`anchor`), the institution's site, logo and
# color, and each row's merchant site and how sure Plaid is of its category.
MIGRATIONS = (("accounts", "since", "TEXT"), ("accounts", "skip", "INTEGER NOT NULL DEFAULT 0"),
              ("accounts", "anchor", "INTEGER NOT NULL DEFAULT 0"), ("items", "website", "TEXT"),
              ("items", "logo", "TEXT"), ("items", "color", "TEXT"), ("txns", "website", "TEXT"),
              ("txns", "pfc_conf", "TEXT"), ("items", "webhook", "TEXT"),
              # 2026-11-25: a paired row the bank changed (amount or date), as it was, until `follow` has looked
              ("txns", "was_amount", "INTEGER"), ("txns", "was_day", "TEXT"),
              # when a sync of the connection was last tried, worked or not (fresh())
              ("items", "tried_at", "TEXT"),
              # when Plaid was last asked to check the bank now (refresh())
              ("items", "refreshed_at", "TEXT"),
              # Plaid's id for the bank, to tell a bank connected a second time (bank_dupes)
              ("items", "institution_id", "TEXT"))
# Plaid's warnings that a connection will stop working soon: they stay until it's repaired, not just until the next
# sync that still works.
WARNINGS = ("PENDING_EXPIRATION", "PENDING_DISCONNECT")


_setup = threading.Lock()
_ready: set[str] = set()
# Serialize cursor reads through commits for one item. Other banks can use Plaid concurrently.
_sync_locks = weakref.WeakValueDictionary()
_lock_guard = threading.Lock()
# One writer of bank decisions at a time: storing a sync's rows, pairing, adding entries (by itself or on a tap),
# skipping and anchoring. Two settles at once both saw the same row waiting and both added it. Held only for the
# database work, so a tap doesn't wait for the banks to answer.
settling = threading.RLock()


def connect(path: Optional[str] = None) -> sqlite3.Connection:
    path = path or os.environ.get("TALLY_BANK_DB", "data/bank.db")
    if path != ":memory:" and not os.path.exists(path):
        with _setup:
            if not os.path.exists(path):
                os.makedirs(os.path.dirname(path) or ".", exist_ok=True)
                # Create with private permissions before SQLite can create WAL sidecars.
                os.close(os.open(path, os.O_CREAT | os.O_WRONLY, 0o600))
                _ready.discard(path)
    con = sqlite3.connect(path, check_same_thread=False)
    con.execute("PRAGMA busy_timeout=10000")
    con.row_factory = sqlite3.Row
    con.execute("PRAGMA foreign_keys=ON")
    if path == ":memory:" or path not in _ready:
        with _setup:
            if path == ":memory:" or path not in _ready:
                con.execute("PRAGMA journal_mode=WAL")
                con.executescript(SCHEMA)
                for table, col, decl in MIGRATIONS:
                    if col not in {r[1] for r in con.execute(f"PRAGMA table_info({table})")}:
                        con.execute(f"ALTER TABLE {table} ADD COLUMN {col} {decl}")
                con.commit()
                _ready.add(path)
    return con


def session():
    con = connect()
    try:
        yield con
    finally:
        con.close()


def get_meta(bcon, key: str) -> Optional[str]:
    r = bcon.execute("SELECT value FROM meta WHERE key=?", (key,)).fetchone()
    return r[0] if r else None


def set_meta(bcon, key: str, value: str) -> None:
    bcon.execute("INSERT INTO meta(key, value) VALUES(?,?) ON CONFLICT(key) DO UPDATE SET value=excluded.value",
                 (key, value))
    bcon.commit()


def plaid_user(bcon) -> Optional[str]:
    """The Plaid user that lets one Link session add several banks, made on first use. None when Plaid won't make
    one (Link then adds one bank at a time, as before)."""
    if uid := get_meta(bcon, "plaid_user_id"):
        return uid
    cut = (datetime.now(timezone.utc) - timedelta(days=1)).isoformat(timespec="seconds")
    if (get_meta(bcon, "plaid_user_failed") or "") > cut:
        return None
    try:
        uid = plaid.create_user("tally-" + os.urandom(6).hex())
    except plaid.PlaidError as exc:
        if exc.code in ("PRODUCT_NOT_ENABLED", "INVALID_REQUEST"):
            set_meta(bcon, "plaid_user_failed", _now())
        return None
    set_meta(bcon, "plaid_user_id", uid)
    return uid


def point_webhooks(bcon) -> int:
    """Tell Plaid where to report each connection's news (connections made before PLAID_WEBHOOK_URL was set, or
    after it changed). Returns how many changed."""
    url, n = plaid.webhook_url(), 0
    for it in bcon.execute("SELECT id, access_token, webhook FROM items").fetchall():
        if (it["webhook"] or None) == url:
            continue
        try:
            plaid.set_webhook(it["access_token"], url)
        except plaid.PlaidError:
            continue
        with settling, bcon:
            n += bcon.execute("UPDATE items SET webhook=? WHERE id=? AND access_token=?",
                              (url, it["id"], it["access_token"])).rowcount
    return n


def _now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds")


def _cents(v) -> Optional[int]:
    return None if v is None else int(round(float(v) * 100))


# ---------- connecting and syncing ----------

def add_item(bcon, access_token: str, item_id: str) -> int:
    """Store a new connection and its accounts. A connection repaired in update mode keeps its item_id: same row.
    The access token is saved before anything else is asked of Plaid: a failure after the exchange used to lose it,
    leaving a connection at Plaid that Tally could neither use nor remove. Such a connection is kept with its error,
    and the next sync fills in its accounts."""
    with settling:
        bcon.execute("INSERT INTO items(item_id, access_token, webhook) VALUES(?,?,?) ON CONFLICT(item_id) DO UPDATE "
                     "SET access_token=excluded.access_token, error=NULL", (item_id, access_token, plaid.webhook_url()))
        bcon.commit()
        iid = bcon.execute("SELECT id FROM items WHERE item_id=?", (item_id,)).fetchone()[0]
    info: dict = {}
    inst = None
    try:
        inst = plaid.item(access_token)["item"].get("institution_id")
        info = plaid.institution(inst) if inst else {}
    except plaid.PlaidError:
        pass
    if info or inst:
        with settling:
            bcon.execute("UPDATE items SET institution=COALESCE(?, institution), website=COALESCE(?, website), logo="
                         "COALESCE(?, logo), color=COALESCE(?, color), institution_id=? WHERE id=? AND access_token=?",
                         (untrusted_text.clean(info.get("name"), 120), info.get("url"), info.get("logo"), info.get("primary_color"),
                          inst, iid, access_token))
            bcon.commit()
    try:
        accounts = plaid.accounts(access_token)
    except plaid.PlaidError as e:
        with settling:
            bcon.execute("UPDATE items SET error=? WHERE id=? AND access_token=?", (e.code, iid, access_token))
            bcon.commit()
        raise
    with settling:
        if not _connected(bcon, iid, access_token):
            raise plaid.PlaidError("ITEM_NOT_FOUND", "The bank was disconnected.")
        _store_accounts(bcon, iid, accounts)
        bcon.commit()
    return iid


def _store_accounts(bcon, iid: int, accounts: list[dict]) -> None:
    for a in accounts:
        owner = bcon.execute("SELECT item_id FROM accounts WHERE plaid_id=?", (a["account_id"],)).fetchone()
        if owner and owner[0] != iid:
            # Never overwrite another connection's balances. Any transaction referring
            # to this foreign id will fail the per-item lookup and roll back the page.
            continue
        b = a.get("balances") or {}
        bcon.execute(
            "INSERT INTO accounts(item_id, plaid_id, name, official_name, mask, type, subtype, current, available,"
            " balance_at) VALUES(?,?,?,?,?,?,?,?,?,?) ON CONFLICT(plaid_id) DO UPDATE SET name=excluded.name,"
            " official_name=excluded.official_name, mask=excluded.mask, current=excluded.current,"
            " available=excluded.available, balance_at=excluded.balance_at",
            (iid, a["account_id"], a.get("name") or "Account", a.get("official_name"), a.get("mask"), a.get("type"),
             a.get("subtype"), _cents(b.get("current")), _cents(b.get("available")), _now()))


def _row(t: dict) -> tuple:
    pfc = t.get("personal_finance_category") or {}
    cps = [c for c in t.get("counterparties") or [] if c.get("name")]
    cp = cps[0]["name"] if cps else None
    site = t.get("website") or next((c.get("website") for c in cps if c.get("website")), None)
    logo = t.get("logo_url") or next((c.get("logo_url") for c in cps if c.get("logo_url")), None)
    return (t["transaction_id"], t.get("date"), t.get("authorized_date"),
            t.get("original_description") or t.get("name") or "", t.get("merchant_name"),
            t.get("merchant_entity_id"), cp, _cents(t.get("amount")) or 0, int(bool(t.get("pending"))),
            t.get("pending_transaction_id"), pfc.get("primary"), pfc.get("detailed"), logo, site,
            pfc.get("confidence_level"))


def _upsert(bcon, t: dict, accounts: dict[str, int]) -> None:
    aid = accounts.get(t.get("account_id"))
    if aid is None:
        raise plaid.PlaidError("ACCOUNTS_UNAVAILABLE", "Couldn't load a new account. Try again shortly.")
    r = _row(t)
    old = bcon.execute("SELECT * FROM txns WHERE plaid_id=?",
                       (t["transaction_id"],)).fetchone()
    if old and old["account_id"] != aid:
        raise plaid.PlaidError("ACCOUNT_CONFLICT", "A bank row changed accounts. Check this connection.")
    if old and old["how"] == "reversal":
        _reinstate(bcon, old, old["id"])
        old = bcon.execute("SELECT * FROM txns WHERE id=?", (old["id"],)).fetchone()
    bcon.execute(
        "INSERT INTO txns(plaid_id, date, authorized_date, raw, merchant, entity, counterparty, amount, pending,"
        " pending_id, pfc, pfc_detail, logo, website, pfc_conf, account_id) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)"
        " ON CONFLICT(plaid_id) DO UPDATE SET date=excluded.date, authorized_date=excluded.authorized_date,"
        " raw=excluded.raw, merchant=excluded.merchant, entity=excluded.entity, counterparty=excluded.counterparty,"
        " amount=excluded.amount, pending=excluded.pending, pfc=excluded.pfc, pfc_detail=excluded.pfc_detail,"
        " logo=excluded.logo, website=excluded.website, pfc_conf=excluded.pfc_conf", (*r, aid))
    if old and old["how"] == "zero" and r[7]:
        bcon.execute("UPDATE txns SET status='new', how=NULL, decided_at=NULL, txn_id=NULL "
                     "WHERE plaid_id=? AND how='zero'", (t["transaction_id"],))
    if old and old["status"] == "linked" and old["was_amount"] is None:
        was_day = old["authorized_date"] or old["date"]
        if old["amount"] != r[7] or was_day != (r[2] or r[1]):  # a tip added, a date corrected
            bcon.execute("UPDATE txns SET was_amount=?, was_day=? WHERE plaid_id=?",
                         (old["amount"], was_day, t["transaction_id"]))
    pend = t.get("pending_transaction_id")
    if pend and pend != t["transaction_id"] and not t.get("pending"):
        # The posted copy of a charge seen while pending: keep what was decided about it.
        old = bcon.execute("SELECT status, txn_id, how, decided_at FROM txns WHERE plaid_id=? AND account_id=? AND pending=1", (pend, aid)).fetchone()
        if old and old["status"] != "new" and not (old["how"] == "zero" and r[7]):
            bcon.execute("UPDATE txns SET status=?, txn_id=?, how=?, decided_at=? WHERE plaid_id=?",
                         (*old, t["transaction_id"]))
        bcon.execute("DELETE FROM txns WHERE plaid_id=? AND account_id=? AND pending=1", (pend, aid))


def _reinstate(bcon, old, bid):
    """Move the original decision to a unique replacement, retaining the ledger entry."""
    key = f"reversal:{old['id']}"
    how = get_meta(bcon, key) or "matched"
    bcon.execute("UPDATE txns SET status='linked', how=?, txn_id=?, decided_at=? WHERE id=?",
                 (how, old["txn_id"], old["decided_at"], bid))
    bcon.execute("DELETE FROM meta WHERE key=?", (key,))
    if old["id"] != bid:
        bcon.execute("DELETE FROM txns WHERE id=?", (old["id"],))


def _removed(bcon, iid, plaid_id):
    row = bcon.execute("SELECT t.* FROM txns t JOIN accounts a ON a.id=t.account_id "
                       "WHERE t.plaid_id=? AND a.item_id=?", (plaid_id, iid)).fetchone()
    if not row:
        return 0
    if row["pending"] or row["status"] == "new":
        bcon.execute("DELETE FROM txns WHERE id=?", (row["id"],))
    elif row["status"] == "linked":
        bcon.execute("INSERT OR REPLACE INTO meta VALUES(?,?)", (f"reversal:{row['id']}", row["how"]))
        bcon.execute("UPDATE txns SET status='ignored', how='reversal' WHERE id=?", (row["id"],))
    return 1


def _replacements(bcon, iid, incoming):
    """Reissues can arrive on a later page or sync. Hold ambiguous candidates for review."""
    if not incoming:
        return
    removed = bcon.execute("SELECT t.* FROM txns t JOIN accounts a ON a.id=t.account_id "
                           "WHERE a.item_id=? AND t.how='reversal'", (iid,)).fetchall()
    candidates = {}
    for old in removed:
        rows = bcon.execute("SELECT * FROM txns WHERE account_id=? AND pending=0 AND status='new' "
                            "AND how IS NULL", (old["account_id"],))
        for new in rows:
            if new["plaid_id"] not in incoming:
                continue
            if abs((_day(old) - _day(new)).days) > WINDOW or (old["amount"] > 0) != (new["amount"] > 0):
                continue
            same = (bool(old["raw"]) and old["raw"] == new["raw"]) or bool(set(keys(old)) & set(keys(new)))
            if old["amount"] == new["amount"] or same:
                candidates.setdefault(new["id"], []).append((old, same and old["amount"] == new["amount"]))
    totals = Counter(o["id"] for hits in candidates.values() for o, _ in hits)
    for bid, hits in candidates.items():
        old, exact = hits[0]
        if exact and len(hits) == totals[old["id"]] == 1:
            _reinstate(bcon, old, bid)
        else:
            bcon.execute("UPDATE txns SET how='possible_reissue' WHERE id=?", (bid,))


def _connected(bcon, iid: int, token: str) -> bool:
    # SQLite can reuse a disconnected item's integer id.
    return bool(bcon.execute("SELECT 1 FROM items WHERE id=? AND access_token=?", (iid, token)).fetchone())


def _sync_error(bcon, it, code: str) -> None:
    """A temporary failure should never replace an outstanding request to relink."""
    from .bank_status import RELINK
    with settling, bcon:
        current = bcon.execute("SELECT error FROM items WHERE id=? AND access_token=?",
                               (it["id"], it["access_token"])).fetchone()
        if current and (code in RELINK or current[0] not in RELINK):
            bcon.execute("UPDATE items SET error=? WHERE id=?", (code, it["id"]))


def sync_item(bcon, iid: int) -> dict:
    with _lock_guard:
        lock = _sync_locks.setdefault(iid, threading.Lock())
    with lock:
        it = bcon.execute("SELECT id, access_token FROM items WHERE id=?", (iid,)).fetchone()
        if not it:
            return {}
        try:
            return _sync_item(bcon, iid)
        except plaid.PlaidError as e:
            _sync_error(bcon, it, e.code)
            raise


def _sync_item(bcon, iid: int) -> dict:
    """Pull everything new for one connection. The cursor is saved only once a whole run of pages is in, and a run
    the bank changed under us starts over from the saved cursor, as Plaid asks."""
    with settling:
        it = bcon.execute("SELECT * FROM items WHERE id=?", (iid,)).fetchone()
        if not it:
            return {}
        bcon.execute("UPDATE items SET tried_at=? WHERE id=?", (_now(), iid))
        bcon.commit()
    counts = Counter()
    for _attempt in range(3):
        cursor, pages = it["cursor"], []
        try:
            while True:
                page = plaid.sync(it["access_token"], cursor)
                pages.append(page)
                cursor = page["next_cursor"]
                if not page.get("has_more"):
                    break
        except plaid.PlaidError as e:
            if e.code == "TRANSACTIONS_SYNC_MUTATION_DURING_PAGINATION":
                continue
            raise
        break
    else:
        raise plaid.PlaidError("SYNC_RETRIES", "The bank kept changing during sync; try again shortly.")
    account_error = None
    try:
        accounts = plaid.accounts(it["access_token"])
    except plaid.PlaidError as e:
        account_error = e
        accounts = None  # known accounts can still take transactions
    with settling, bcon:
        if not _connected(bcon, iid, it["access_token"]):
            return {}
        if accounts is not None:
            _store_accounts(bcon, iid, accounts)
        accts = {r["plaid_id"]: r["id"] for r in bcon.execute("SELECT id, plaid_id FROM accounts WHERE item_id=?",
                                                              (iid,))}
        for page in pages:
            for kind in ("added", "modified"):
                for t in page.get(kind, []):
                    _upsert(bcon, t, accts)
                    counts[kind] += 1
        for page in pages:
            for t in page.get("removed", []):
                counts["removed"] += _removed(bcon, iid, t["transaction_id"])
        _replacements(bcon, iid, {t["transaction_id"] for page in pages for t in page.get("added", [])})
        # A zero-dollar hold can post for a real amount. Only dismiss posted zeroes.
        bcon.execute("UPDATE txns SET status='ignored', how='zero', decided_at=? WHERE status='new' AND pending=0 AND amount=0",
                     (_now(),))
        # A row skipped (or whose entry was deleted) before its bank was disconnected stays skipped when it comes
        # back with the bank (forget()).
        bcon.execute("UPDATE txns SET status='ignored', how='removed', decided_at=? "
                     "WHERE status='new' AND pending=0 AND EXISTS("
                     "SELECT 1 FROM forgotten f JOIN accounts a ON a.tally_account_id=f.account WHERE a.id=txns.account_id"
                     " AND f.day=COALESCE(txns.authorized_date, txns.date) AND f.amount=txns.amount AND f.raw=txns.raw)",
                     (_now(),))
        repaired = get_meta(bcon, f"repair:{iid}") is not None  # update mode was opened for it since
        # Preserve a newer item error sent by a webhook while the network request was in flight.
        if account_error:
            bcon.execute("UPDATE items SET cursor=? WHERE id=?", (cursor, iid))
            from .bank_status import RELINK
            if it["error"] not in RELINK or account_error.code in RELINK:
                bcon.execute("UPDATE items SET error=? WHERE id=? AND error IS ?",
                             (account_error.code, iid, it["error"]))
            return {**counts, "error": account_error.code, "message": account_error.message}
        bcon.execute("UPDATE items SET cursor=?, synced_at=?, error=CASE WHEN error IS NOT ? OR "
                     f"(error IN ({','.join('?' * len(WARNINGS))}) AND NOT ?) THEN error END WHERE id=?",
                     (cursor, _now(), it["error"], *WARNINGS, repaired, iid))
        bcon.execute("DELETE FROM meta WHERE key=?", (f"repair:{iid}",))
    return dict(counts)


def fresh(bcon, max_age: int) -> bool:
    """Every connection was checked within the last `max_age` seconds. A connection requiring relink counts from when it was
    last tried, so a broken bank isn't asked again on every open of the app."""
    cut = (datetime.now(timezone.utc) - timedelta(seconds=max_age)).isoformat(timespec="seconds")
    from .bank_status import RELINK
    rows = bcon.execute("SELECT synced_at, tried_at, error FROM items")
    return all((r["synced_at"] or "") > cut or (r["error"] in RELINK and (r["tried_at"] or "") > cut)
               for r in rows)


def sync_all(bcon) -> dict:
    """Sync every connection; one that fails (Plaid's refusal, the network, anything else) is marked and the rest
    still run."""
    from . import sync_progress
    out = {}
    items = bcon.execute("SELECT id, access_token FROM items").fetchall()
    sync_progress.report(0, len(items))
    for it in items:
        try:
            out[it["id"]] = sync_item(bcon, it["id"])
        except plaid.PlaidError as e:
            out[it["id"]] = {"error": e.code, "message": e.message}
        except Exception:  # noqa: BLE001 - one bank's surprise mustn't stop the others
            log.exception("bank sync of connection %s failed", it["id"])
            bcon.rollback()
            _sync_error(bcon, it, "SYNC_FAILED")
            out[it["id"]] = {"error": "SYNC_FAILED", "message": "Syncing this bank failed; it will be tried again."}
        sync_progress.report(len(out), len(items))
    return out


# ---------- asking Plaid to check the banks now ----------
# Plaid checks a bank only 1-4 times a day by itself. /transactions/refresh asks it to check now; the news then comes
# through the webhook like any other. Each bank is asked at most once per REFRESH_PULL from a pull to refresh (and
# the schedule), once per REFRESH_OPEN from opening the app.
REFRESH_PULL = 600
REFRESH_OPEN = 3600
REFRESH_PAUSE = 86400  # after PRODUCT_NOT_ENABLED: the plan doesn't include refresh, so stop asking for a day


def refresh_paused(bcon) -> bool:
    since = get_meta(bcon, "refresh_paused")
    cut = (datetime.now(timezone.utc) - timedelta(seconds=REFRESH_PAUSE)).isoformat(timespec="seconds")
    return bool(since and since > cut)


def claim_refresh(bcon, min_age: int, skip_errors: bool = False) -> list[tuple[int, str]]:
    """The connections not asked to refresh within `min_age` seconds, as (id, access token), marked as asked now so
    a second caller doesn't ask again. `skip_errors`: leave out connections in error (a warning that one will expire
    soon isn't one; it still works)."""
    from .bank_status import RELINK
    if refresh_paused(bcon):
        return []
    cut = (datetime.now(timezone.utc) - timedelta(seconds=min_age)).isoformat(timespec="seconds")
    with settling:
        rows = bcon.execute("SELECT id, access_token, error, refreshed_at FROM items ORDER BY id").fetchall()
        due = [(r["id"], r["access_token"]) for r in rows if (r["refreshed_at"] or "") < cut
               and not (skip_errors and r["error"] in RELINK and r["error"] not in WARNINGS)]
        now = _now()
        bcon.executemany("UPDATE items SET refreshed_at=? WHERE id=?", [(now, iid) for iid, _ in due])
        bcon.commit()
    return due


def refresh(bcon, items: list[tuple[int, str]]) -> dict[int, str]:
    """Ask Plaid to check these connections' banks now, several at once. Returns "ok" or Plaid's error code per
    connection. Never raises: a refusal (a bank that needs signing in again, a rate limit, a plan without refresh)
    is logged and the sync goes on as before."""
    if not items:
        return {}

    def one(it: tuple[int, str]) -> tuple[int, str]:
        iid, token = it
        try:
            plaid.refresh(token)
            return iid, "ok"
        except plaid.PlaidError as e:
            log.warning("refresh of bank connection %s refused: %s", iid, e.code)
            return iid, e.code
        except Exception:  # noqa: BLE001 - a refresh is a bonus; nothing here may break a sync
            log.exception("refresh of bank connection %s failed", iid)
            return iid, "FAILED"

    with ThreadPoolExecutor(max_workers=min(4, len(items)), thread_name_prefix="tally-refresh") as ex:
        out = dict(ex.map(one, items))
    if "PRODUCT_NOT_ENABLED" in out.values():
        with settling:
            set_meta(bcon, "refresh_paused", _now())
    return out


# ---------- which ledger account each bank account is ----------

def kinds_for(a) -> tuple[str, ...]:
    """The ledger account kinds a bank account can be, by Plaid's type (an HSA is a depository at the bank and often
    an investment in Tally)."""
    if a["type"] == "credit":
        return ("card",)
    if a["type"] == "depository":
        return ("cash", "investment") if a["subtype"] == "hsa" else ("cash",)
    return (a["type"],) if a["type"] in ("loan", "investment") else ()


def start_for(st, acct_id: int) -> str:
    """Where the inbox starts on a newly connected account: a few days before its last entry, so a week not caught
    up yet comes in and the years before (the audit's business) don't. An account with no entries starts a month
    back."""
    last = max((t.date for t in st.txns if acct_id in (t.from_id, t.to_id) and t.date <= st.today), default=None)
    return ((last - timedelta(days=WINDOW)) if last else (st.today - timedelta(days=FRESH_DAYS))).isoformat()


def assign(bcon, st, aid: int, target: Optional[int]) -> None:
    """Make bank account `aid` the ledger account `target`, or none (`skip`: asked and answered, don't ask again)."""
    before = bcon.execute("SELECT * FROM accounts WHERE id=?", (aid,)).fetchone()
    if before["tally_account_id"] == target and (target is not None or before["skip"]):
        return
    since = before["since"] if before["tally_account_id"] or before["skip"] or before["since"] else (
        start_for(st, target) if target is not None else None)
    bcon.execute("UPDATE accounts SET tally_account_id=?, since=?, skip=?, anchor=0 WHERE id=?",
                 (target, since, int(target is None), aid))


_ALIAS = {"american": "amex", "express": "amex", "cc": "card", "credit": "card", "savings": "saving",
          "hysa": "saving", "loans": "loan"}
_STOP = {"bank", "account", "plaid", "the", "of", "na", "fsb", "n"}
# Words that say what kind of account it is, which every bank shares: never enough on their own to match.
_KIND_WORDS = {"checking", "saving", "card", "loan", "cash", "debit", "money", "market", "share", "ira", "hsa",
               "brokerage", "investment", "k", "401k", "roth", "student", "auto", "mortgage", "personal", "business",
               "total", "everyday", "rewards", "premier", "plus", "high", "yield", "interest"}


def _tokens(*texts) -> set[str]:
    out = set()
    for t in texts:
        for w in re.split(r"[^a-z0-9]+", (t or "").lower().replace("(k)", "k")):
            w = _ALIAS.get(w, w)
            if w and w not in _STOP:
                out.add(w)
    return out


def _own(name: set[str], words: set[str]) -> bool:
    """A ledger account's name shares more than a kind word ("checking", "card") with a bank account: the bank's
    name, the account's own words or its last four digits. A plain "Checking" with nothing else in its name is
    fine; "Chase Checking" isn't another bank's checking."""
    rest = name - _KIND_WORDS
    return bool(rest & words) or not rest


def automap(bcon, st, iid: int) -> list[dict]:
    """Match a new connection's accounts to ledger accounts by kind and shared words (Chase + checking is Chase
    Checking, American Express is Amex CC), only where one account clearly wins. The rest wait for an answer."""
    inst = (bcon.execute("SELECT institution FROM items WHERE id=?", (iid,)).fetchone() or [None])[0]
    taken = {r[0] for r in bcon.execute("SELECT tally_account_id FROM accounts WHERE tally_account_id IS NOT NULL")}
    names = {x.id: _tokens(x.name) for x in st.accounts}
    done = []
    for a in bcon.execute("SELECT * FROM accounts WHERE item_id=? AND tally_account_id IS NULL AND skip=0 ORDER BY id",
                          (iid,)).fetchall():
        # The last four digits in a ledger account's name count as a shared word.
        words = _tokens(inst, a["name"], a["official_name"], a["subtype"]) | ({a["mask"]} if a["mask"] else set())
        scored = sorted(((len(words & names[x.id]), x.id) for x in st.accounts
                         if x.kind in kinds_for(a) and x.id not in taken and x.id not in st.hidden), reverse=True)
        if (scored and scored[0][0] > 0 and (len(scored) == 1 or scored[0][0] > scored[1][0])
                and _own(names[scored[0][1]], words)):
            assign(bcon, st, a["id"], scored[0][1])
            taken.add(scored[0][1])
            done.append({"bank_account": a["name"], "account_id": scored[0][1]})
    bcon.commit()
    return done


def forget(bcon, iid: int) -> None:
    """Before a connection goes: remember its skipped rows by ledger account, day, amount and description, so the
    same bank connected again doesn't offer (or add) them a second time. Paired rows need nothing: they pair with
    their entries again."""
    bcon.execute("INSERT OR IGNORE INTO forgotten(account, day, amount, raw) SELECT a.tally_account_id, "
                 "COALESCE(t.authorized_date, t.date), t.amount, t.raw FROM txns t JOIN accounts a ON a.id=t.account_id "
                 "WHERE a.item_id=? AND a.tally_account_id IS NOT NULL AND t.status='ignored' AND t.how IS NOT 'reversal' AND t.pending=0 AND t.amount!=0", (iid,))


def ask(bcon) -> list[dict]:
    """Eligible accounts still awaiting a tracking choice."""
    return [{"id": r["id"], "name": r["name"], "mask": r["mask"], "institution": untrusted_text.clean(r["institution"], 120),
             "kinds": list(kinds_for(r))}
            for r in bcon.execute(
                "SELECT a.*, i.institution FROM accounts a JOIN items i ON i.id=a.item_id WHERE a.tally_account_id IS "
                "NULL AND a.skip=0 AND a.type IN ('credit','depository','loan','investment') ORDER BY a.id")]


# ---------- pairing with the ledger ----------

def _mapped(bcon, st) -> dict[int, int]:
    """bank account id -> ledger account id, for connected accounts whose ledger account takes transactions."""
    return {r["id"]: r["tally_account_id"] for r in bcon.execute(
        "SELECT * FROM accounts WHERE tally_account_id IS NOT NULL")
        if r["tally_account_id"] in st.acct and st.acct[r["tally_account_id"]].kind in SYNCED_KINDS
        and st.acct[r["tally_account_id"]].kind in kinds_for(r)}


def _out(t: Txn, acct: int) -> bool:
    """Whether an entry takes money out of the account (as Plaid would sign it positive)."""
    return (t.from_id == acct) == (t.amount > 0)


def same_side(t, acct, amount):
    return bool(acct and amount and acct in (t.from_id, t.to_id) and _out(t, acct) == (amount > 0))


def validate_edit(t):
    """Called under the decision lock before an edit. Tips may change the amount."""
    if not t.id or not os.path.exists(os.environ.get("TALLY_BANK_DB", "data/bank.db")):
        return
    from .inputs import bad
    with closing(connect()) as b:
        for r in b.execute("SELECT a.tally_account_id, t.amount FROM txns t JOIN accounts a ON a.id=t.account_id "
                           "WHERE t.status='linked' AND t.txn_id=?", (t.id,)):
            if not same_side(t, r[0], r[1]):
                bad("Keep the bank account and direction on this entry or unlink it first.")


def fits(t: Txn, acct: int, plaid_amount: int) -> bool:
    """Whether a bank row on ledger account `acct` can stand for entry `t`: the entry uses the account, on the side
    the row's sign says, for the same size."""
    return acct in (t.from_id, t.to_id) and abs(t.amount) == abs(plaid_amount) and _out(t, acct) == (plaid_amount > 0)


def _day(r) -> date:
    return date.fromisoformat(r["authorized_date"] or r["date"])


def link(bcon, st) -> int:
    """Check every pairing against the ledger and pair new rows with entries already there. Returns how many rows
    were newly paired."""
    entries = {t.id: t for t in st.txns}
    # The first share retains the original purchase's link. Siblings are never extra purchases.
    for group in st.con.execute("SELECT MIN(id), SUM(amount), GROUP_CONCAT(id) FROM transactions "
                                "WHERE length(split_group)=32 "
                                "GROUP BY split_group, from_account_id HAVING COUNT(*)>1 AND SUM(to_account_id IS NULL)=1"):
        if group[0] in entries:
            entries[group[0]] = replace(entries[group[0]], amount=group[1])
            for tid in map(int, group[2].split(",")):
                if tid != group[0]:
                    entries.pop(tid, None)
    mapped = _mapped(bcon, st)
    # An entry put back (Undo of a delete) takes back the rows set aside when it went.
    back = [r["id"] for r in bcon.execute(
        "SELECT * FROM txns WHERE (status='ignored' AND how IS NOT 'reversal' OR status='new' AND how='deleted') "
        "AND txn_id IS NOT NULL")
            if r["txn_id"] in entries and r["account_id"] in mapped
            and fits(entries[r["txn_id"]], mapped[r["account_id"]], r["amount"])]
    bcon.executemany("UPDATE txns SET status='linked' WHERE id=?", [(i,) for i in back])
    gone = [r for r in bcon.execute("SELECT id, txn_id, how FROM txns WHERE status='linked'")
            if r["txn_id"] not in entries]
    # An entry Tally added by itself and you deleted: every row it stood for (both sides of a transfer) stays out, or
    # the next settle would add it straight back. They keep pointing at it, so restoring the entry brings them back.
    auto = {r["txn_id"] for r in gone if r["how"] in ("auto", "rule")}
    bcon.executemany("UPDATE txns SET status='ignored', decided_at=? WHERE id=?",
                     [(_now(), r["id"]) for r in gone if r["txn_id"] in auto])
    # Any other entry deleted (or a fresh copy of the ledger without it): its rows wait in the inbox again, marked
    # `deleted` so nothing adds them by itself; a copy's own entries pair with them again just below.
    bcon.executemany("UPDATE txns SET status='new', how='deleted', decided_at=? WHERE id=?",
                     [(_now(), r["id"]) for r in gone if r["txn_id"] not in auto])
    # A changed account or sign cannot keep a link. Leave the entry alone and require manual review.
    broken = [r for r in bcon.execute("SELECT * FROM txns WHERE status='linked'")
              if not same_side(entries[r["txn_id"]], mapped.get(r["account_id"]), r["amount"])]
    bcon.executemany("UPDATE txns SET status='new', txn_id=NULL, how='review' WHERE id=?",
                     [(r["id"],) for r in broken])
    # Reserve a removed leg until a replacement is confirmed. Ordinary date/amount matching
    # must not fill that slot from an unrelated charge already in the inbox.
    taken: set[tuple[int, int]] = {(mapped.get(r["account_id"]), r["txn_id"]) for r in bcon.execute(
        "SELECT account_id, txn_id FROM txns WHERE status='linked' OR how='reversal'")}
    fresh = [r for r in bcon.execute("SELECT * FROM txns WHERE status='new' AND pending=0 ORDER BY date, id")
             if r["account_id"] in mapped and r["how"] not in ("review", "possible_reissue")]
    # Entries by (account, size), oldest first: each row looks only at the few entries of its own size.
    index: dict[tuple[int, int], list[Txn]] = {}
    if fresh:
        for t in sorted(entries.values(), key=lambda t: (t.date, t.id)):
            for a in {t.from_id, t.to_id} - {None}:
                index.setdefault((a, abs(t.amount)), []).append(t)
    connected = set(mapped.values())

    def mine(r, t: Txn) -> bool:
        """Text that names no one, or a payment app, never stands for a move between two connected accounts: money
        from a person isn't the transfer from savings that happens to be the same size."""
        return not (t.from_id in connected and t.to_id in connected and (app(r) or nameless(r)))

    n, done = 0, set()
    # Exact dates first, so a daily $4.50 coffee pairs with its own day. A transfer's two sides can post up to
    # PAIR_DAYS apart, so an entry with both accounts waits that long for its other side.
    for gap in range(PAIR_DAYS + 1):
        for r in fresh:
            if r["id"] in done:
                continue
            acct, day = mapped[r["account_id"]], _day(r)
            candidates = [t for t in index.get((acct, abs(r["amount"])), ())
                        if (acct, t.id) not in taken and fits(t, acct, r["amount"]) and mine(r, t)
                        and abs((t.date - day).days) == gap and (gap <= WINDOW or (t.from_id and t.to_id))]
            if candidates:
                # Keep date/id ordering on a tie, but prefer the merchant when equal charges share a day.
                words = _tokens(r["merchant"], r["counterparty"], r["raw"])
                hit = max(candidates, key=lambda t: len(words & _tokens(t.what)))
                bcon.execute("UPDATE txns SET status='linked', txn_id=?, how='matched', decided_at=? WHERE id=?",
                             (hit.id, _now(), r["id"]))
                taken.add((acct, hit.id))
                done.add(r["id"])
                n += 1
    bcon.commit()
    return n


# ---------- guessing ----------

@dataclass
class Guess:
    what: str
    category_id: Optional[int]
    from_id: Optional[int]
    to_id: Optional[int]
    amount: int  # cents, as the entry would carry it
    confidence: str  # sure, likely, guess, unknown
    source: str  # rule, history, transfer, plaid, default, none
    why: str
    pair_id: Optional[int] = None  # the other side of a transfer, still waiting: one entry stands for both
    # Set when Tally should ask instead of filing it by itself (bank_unclear.mark): {kind, reason, question}.
    unclear: Optional[dict] = None
    suggest: Optional[str] = None  # a cleaner name than `what`, when one can be worked out


# Plaid's categories (https://plaid.com/documents/pfc-taxonomy-all.csv) to words likely in a category's name,
# used only until the history has seen the category.
HINTS = {
    "FOOD_AND_DRINK_GROCERIES": ("grocer",), "FOOD_AND_DRINK": ("dining", "restaurant", "food", "eating"),
    "TRANSPORTATION_GAS": ("gas", "fuel"), "TRANSPORTATION": ("car", "transport"),
    "GENERAL_MERCHANDISE": ("shopping",), "ENTERTAINMENT": ("entertainment", "fun"),
    "RENT_AND_UTILITIES": ("utilit", "home", "rent"), "MEDICAL": ("health", "medical"),
    "PERSONAL_CARE": ("health", "personal"), "INCOME_WAGES": ("paycheck", "salary", "pay"),
    "INCOME_INTEREST_EARNED": ("interest",), "INCOME": ("income",),
    "ENTERTAINMENT_CASINOS_AND_GAMBLING": ("gambling",), "GENERAL_SERVICES": ("subscription", "service"),
    "LOAN_PAYMENTS_CREDIT_CARD_PAYMENT": ("credit card payment", "card payment"),
    "LOAN_PAYMENTS_CAR_PAYMENT": ("car loan",), "LOAN_PAYMENTS_STUDENT_LOAN_PAYMENT": ("student loan",),
    "TRANSFER_IN": ("between accounts", "transfer"), "TRANSFER_OUT": ("between accounts", "transfer"),
}


# A new ledger's categories (setup), and which of Plaid's categories each one takes. Detailed codes first, then the
# primary one. Transfers and card payments are left out: they need the other account, which only a matching row on
# another connected account gives.
DEFAULT_CATEGORIES = (
    ("Groceries", "Spending"), ("Dining", "Spending"), ("Transportation", "Spending"), ("Shopping", "Spending"),
    ("Bills & Utilities", "Spending"), ("Entertainment", "Spending"), ("Health & Fitness", "Spending"),
    ("Travel", "Spending"), ("Services", "Spending"), ("Fees", "Spending"), ("Gifts & Donations", "Spending"),
    ("Subscriptions", "Spending"), ("Insurance", "Spending"), ("Auto & Maintenance", "Spending"),
    ("Other", "Spending"), ("Paycheck", "Money in"), ("Interest", "Money in"), ("Other Income", "Money in"),
    ("Between Accounts", "Transfer"), ("Credit Card Payment", "Transfer"), ("Loan Payment", "Loan"),
    ("Investing", "Saving"),
)
PFC_DEFAULT = {
    "INCOME_WAGES": "Paycheck", "INCOME_SALARY": "Paycheck", "INCOME_INTEREST_EARNED": "Interest", "INCOME_DIVIDENDS": "Interest",
    "INCOME": "Other Income", "FOOD_AND_DRINK_GROCERIES": "Groceries", "FOOD_AND_DRINK": "Dining",
    "TRANSPORTATION": "Transportation", "GENERAL_MERCHANDISE": "Shopping", "HOME_IMPROVEMENT": "Shopping",
    "RENT_AND_UTILITIES": "Bills & Utilities", "GENERAL_SERVICES_INSURANCE": "Bills & Utilities",
    "ENTERTAINMENT": "Entertainment", "MEDICAL": "Health & Fitness", "PERSONAL_CARE": "Health & Fitness",
    "TRAVEL": "Travel", "GENERAL_SERVICES": "Services", "GOVERNMENT_AND_NON_PROFIT_DONATIONS": "Gifts & Donations",
    "GOVERNMENT_AND_NON_PROFIT": "Services", "BANK_FEES": "Fees", "LOAN_PAYMENTS_CAR_PAYMENT": "Loan Payment",
    "LOAN_PAYMENTS_STUDENT_LOAN_PAYMENT": "Loan Payment", "LOAN_PAYMENTS_MORTGAGE_PAYMENT": "Loan Payment",
    "LOAN_PAYMENTS_PERSONAL_LOAN_PAYMENT": "Loan Payment", "LOAN_PAYMENTS_OTHER_PAYMENT": "Loan Payment",
    "TRANSFER_OUT_INVESTMENT_AND_RETIREMENT_FUNDS": "Investing",
}
MOVES = ("Transfer", "Loan", "Saving")  # category types that move money to another account


def _by_default(st, r) -> Optional[int]:
    """The setup category Plaid's category goes to, when the ledger has a category of that name."""
    names = {c.name.lower(): c.id for c in st.categories if c.id not in st.inactive_categories}
    # Keep the previous fallback for ledgers that omit the more specific categories.
    detail = r["pfc_detail"]
    if detail == "GENERAL_SERVICES_INSURANCE" and "insurance" in names:
        return names["insurance"]
    if detail == "GENERAL_SERVICES_AUTOMOTIVE" and "auto & maintenance" in names:
        return names["auto & maintenance"]
    for code in (r["pfc_detail"], r["pfc"]):
        parts = (code or "").split("_")
        for n in range(len(parts), 0, -1):  # TRANSPORTATION_GAS, then TRANSPORTATION
            if (hit := names.get(PFC_DEFAULT.get("_".join(parts[:n]), "").lower())):
                return hit
    return None


MANUAL = ("deleted", "review", "possible_reissue")


def auto_ok(g: "Guess", r) -> bool:
    """Whether a guess is safe to add without asking: filed the same way every time before, both sides of a move
    between your own accounts that the bank (or your history) says are a move, or a named merchant Plaid is sure of
    (by its category, or as you filed it last). Anything else waits for an answer."""
    if g.category_id is None or g.unclear or ("how" in r.keys() and r["how"] in MANUAL):
        return False
    if g.source == "rule":
        return g.confidence == "sure"
    if g.source == "transfer":
        return g.confidence in ("sure", "likely")  # a "guess" is two rows that only happen to match
    if g.source == "history" and g.confidence == "sure":
        return True
    bank_sure = bool(r["merchant"]) and "pfc_conf" in r.keys() and r["pfc_conf"] in SURE_PFC
    # A merchant the bank is sure of, filed by Plaid's category or the way you filed it the last time.
    return bank_sure and (g.source == "default" or (g.source == "history" and g.confidence == "likely"))


def _by_name(st, r) -> Optional[int]:
    for code in (r["pfc_detail"], r["pfc"]):
        for hint in HINTS.get(code or "", ()):
            hit = next((c.id for c in st.categories if c.id not in st.inactive_categories and hint in c.name.lower()), None)
            if hit:
                return hit
    return None


def history(bcon, st) -> tuple[dict[str, Counter], dict[str, Counter]]:
    """From every paired row: merchant key -> Counter of (name, category, other account), and Plaid category ->
    Counter of category ids."""
    entries = {t.id: t for t in st.txns}
    mapped = _mapped(bcon, st)
    seen: dict[str, Counter] = {}
    pfc: dict[str, Counter] = {}
    for r in bcon.execute("SELECT * FROM txns WHERE status='linked'"):
        t = entries.get(r["txn_id"])
        if not t or r["account_id"] not in mapped:
            continue
        acct = mapped[r["account_id"]]
        other = t.to_id if t.from_id == acct else t.from_id
        for k in keys(r):
            seen.setdefault(k, Counter())[(t.what, t.category_id, other)] += 1
        for code in (r["pfc_detail"], r["pfc"]):
            if code:
                pfc.setdefault(code, Counter())[t.category_id] += 1
    return seen, pfc


def shape(st, cat_id: Optional[int], acct: int, other: Optional[int], plaid_amount: int) -> tuple:
    """(from, to, amount) for an entry on `acct` in category `cat_id` that moved `plaid_amount` (Plaid's sign)."""
    kind = st.cat[cat_id].type if cat_id in st.cat else "Spending"
    if kind == "Spending":
        return acct, None, plaid_amount  # a refund is a negative charge
    if kind == "Money in":
        return None, acct, -plaid_amount
    if plaid_amount > 0:
        return acct, other, plaid_amount
    return other, acct, -plaid_amount


def banks(bcon) -> dict[int, str]:
    """bank account id -> its institution's name, for telling which bank a transfer's text names."""
    return {r[0]: r[1] or "" for r in bcon.execute(
        "SELECT a.id, i.institution FROM accounts a JOIN items i ON i.id=a.item_id")}


def moves(bcon, st, mapped=None) -> dict:
    """Each waiting posted row -> the waiting row on the other side of the same move (bank_moves.pairs)."""
    mapped = mapped if mapped is not None else _mapped(bcon, st)
    rows = bcon.execute("SELECT t.* FROM txns t JOIN accounts a ON a.id=t.account_id "
                        "WHERE status='new' AND pending=0 AND (a.since IS NULL OR COALESCE(t.authorized_date,t.date)"
                        ">=a.since) ORDER BY date,t.id").fetchall()
    return pairs(rows, mapped, {a.id: a.kind for a in st.accounts}, banks(bcon))


def taught(seen, st, row, other: int) -> bool:
    """Your history files this row's text the same way every time (twice or more) as a move with ledger account
    `other`: the text names that account as plainly as a bank's name would ("CROSS RIVER BANK" on savings is always
    the transfer from the X Money card's bank)."""
    for k in keys(row):
        if c := seen.get(k):
            total = sum(c.values())
            (_, cat, acct), n = c.most_common(1)[0]
            return (total >= 2 and n / total >= 0.8 and acct == other and cat in st.cat
                    and st.cat[cat].type in MOVES)
    return False


def _move(st, r, pair, mapped, learned=None, inst=None, seen=None) -> Optional[Guess]:
    """The guess for one side of a move whose other side `pair` is waiting too. `learned`: (what, category, other
    account, times) when your history files this merchant as a transfer. "likely" (filed by itself) only when the
    pair is obvious (bank_moves.obvious, where text your history always files as this very move counts as saying
    so); a pair that only matches by size is a "guess" the check-in asks about."""
    acct, other = mapped[r["account_id"]], mapped[pair["account_id"]]
    why = f"Matches {abs(r['amount']) / 100:,.2f} on {st.acct[other].name}"
    if learned and learned[2] == other and learned[1] in st.cat:
        what, cat = learned[0], learned[1]
        why = f"Seen {learned[3]} time{'s' * (learned[3] > 1)} before as {what}; {why[0].lower()}{why[1:]}"
    else:
        cat = _transfer_category(st, acct, other)
        if cat is None:
            return None
        what = st.cat[cat].name
    told = {x["id"] for x, y in ((r, other), (pair, acct)) if taught(seen or {}, st, x, y)}
    sure = obvious(r, pair, inst, told)
    f, t, amt = shape(st, cat, acct, other, r["amount"])
    return Guess(what, cat, f, t, amt, "likely" if sure else "guess", "transfer", why, pair["id"])


def guess(bcon, st, r, seen=None, pfc=None, mapped=None, paired=None, ctx=None) -> Guess:
    """The entry a waiting row most likely is, marked unclear where Tally should ask (bank_unclear). `ctx`: the
    inbox's bank_unclear.Context, for towns learned from the bank's lines, the entries each merchant has and the
    transfer a payment-app row could have been."""
    from . import bank_unclear
    g = _guess(bcon, st, r, seen, pfc, mapped, paired, ctx.banks if ctx is not None else None)
    if g.source != "rule":
        g = bank_unclear.mark(g, r, st, ctx)
    if g.category_id in st.cat and not g.pair_id and st.cat[g.category_id].type in MOVES:
        # Keep descriptive hints such as "Credit Card Payment", but never a learned
        # account. A bank leg or the owner's explicit selection must confirm that.
        if g.source == "history" and g.from_id and g.to_id:
            if r["amount"] > 0:
                g.to_id = None
            else:
                g.from_id = None
            g.confidence = "guess"
            g.unclear = {"kind": "move", "reason": "Only one side of this payment is available.",
                         "question": "Which other account was involved?"}
        if st.cat[g.category_id].type == "Transfer" and not g.unclear:
            g.unclear = {"kind": "move", "reason": "No matching bank row confirms the other account.",
                         "question": "Which other account was involved?"}
    if "how" in r.keys() and r["how"] in MANUAL:
        g.unclear = {"kind": "review", "reason": "This row needs manual review.",
                     "question": "Is this a replacement?" if r["how"] == "possible_reissue" else "How should this be filed?"}
    return g


def _guess(bcon, st, r, seen=None, pfc=None, mapped=None, paired=None, inst=None) -> Guess:
    mapped = mapped if mapped is not None else _mapped(bcon, st)
    acct = mapped.get(r["account_id"])
    paired = paired if paired is not None else moves(bcon, st, mapped)
    # A rule can override even unanimous history, but cannot turn one side of a move into a purchase.
    rule = rules.best_rule(st.con, r, acct, r["amount"]) if acct and merchant_key(r) else None
    if rule and r["id"] not in paired and not by_plaid(r):
        cat = rule["category_id"]
        what = rule["what"] or name_for(r)
        if cat is None:
            prior = _implicit(bcon, st, r, seen, pfc, mapped, paired, inst)
            cat = prior.category_id
        c = st.cat.get(cat)
        if not c or cat in st.inactive_categories or c.type in MOVES or (c.type == "Money in" and r["amount"] > 0):
            cat = None
        f, t, amount = shape(st, cat, acct, None, r["amount"])
        valid = cat is not None and not validate(Txn(None, _day(r), what, cat, f, t, amount), c.type, st.acct)
        auto = valid and rule["auto_file"]
        g = Guess(what, cat, f, t, amount, "sure" if auto else "guess", "rule", "Your merchant rule")
        if not auto:
            g.unclear = {"kind": "rule", "reason": "Your merchant rule needs review.",
                         "question": f"How should {what} be filed?"}
        return g
    return _implicit(bcon, st, r, seen, pfc, mapped, paired, inst)


def _implicit(bcon, st, r, seen, pfc, mapped, paired, inst):
    if seen is None:
        seen, pfc = history(bcon, st)
    inst = inst if inst is not None else banks(bcon)
    acct = mapped.get(r["account_id"])
    pair = paired.get(r["id"]) if acct else None
    name = name_for(r)
    for k in keys(r):
        c = seen.get(k)
        if not c:
            continue
        total = sum(c.values())
        (what, cat, other), top = c.most_common(1)[0]
        cats = Counter()
        for (_, cid, _), n in c.items():
            cats[cid] += n
        share = cats[cat] / total
        conf = "sure" if total >= 2 and share >= 0.8 else "likely" if share >= 0.6 else "guess"
        if pair is not None and cat in st.cat and st.cat[cat].type in MOVES:
            # A transfer you've filed before, with its other side waiting: one entry for both.
            if (g := _move(st, r, pair, mapped, (what, cat, other, total), inst, seen)) is not None:
                return g
        f, t, amt = shape(st, cat, acct, other, r["amount"])
        return Guess(what, cat, f, t, amt, conf, "history",
                     f"Seen {total} time{'s' * (total > 1)} before as {what} ({st.cat[cat].name})"
                     if cat in st.cat else f"Seen {total} times before")
    if pair is not None and (g := _move(st, r, pair, mapped, None, inst, seen)) is not None:
        return g
    for code in (r["pfc_detail"], r["pfc"]):
        c = (pfc or {}).get(code or "")
        if c:
            cat = c.most_common(1)[0][0]
            f, t, amt = shape(st, cat, acct, None, r["amount"])
            return Guess(name, cat, f, t, amt, "guess", "plaid",
                         f"Your other {_pfc_words(code)} entries are mostly {st.cat[cat].name}")
    cat = _by_default(st, r)
    if cat is not None:
        f, t, amt = shape(st, cat, acct, None, r["amount"])
        sure = "pfc_conf" in r.keys() and r["pfc_conf"] in SURE_PFC
        return Guess(name, cat, f, t, amt, "likely" if sure else "guess", "default",
                     f"The bank calls it {_pfc_words(r['pfc_detail'] or r['pfc'])}")
    cat = _by_name(st, r)
    if cat is not None:
        f, t, amt = shape(st, cat, acct, None, r["amount"])
        return Guess(name, cat, f, t, amt, "guess", "plaid", f"The bank calls it {_pfc_words(r['pfc_detail'] or r['pfc'])}")
    f, t, amt = shape(st, None, acct, None, r["amount"])
    return Guess(name, None, f, t, amt, "unknown", "none", "Nothing like it in your history yet")


def _pfc_words(code: Optional[str]) -> str:
    return (code or "uncategorized").replace("_", " ").lower()


def _transfer_category(st, a: int, b: int) -> Optional[int]:
    """The category your entries between these two accounts use most, else one named for the kind of transfer."""
    c = Counter(t.category_id for t in st.txns if {t.from_id, t.to_id} == {a, b} and t.category_id in st.cat
                and st.cat[t.category_id].type in ("Transfer", "Loan", "Saving"))
    if c:
        return c.most_common(1)[0][0]
    card = "card" in (st.acct[a].kind, st.acct[b].kind)
    for hint in (("credit card payment", "card payment") if card else ()) + ("between accounts", "transfer"):
        hit = next((x.id for x in st.categories if x.type == "Transfer" and hint in x.name.lower()), None)
        if hit:
            return hit
    return next((x.id for x in st.categories if x.type == "Transfer"), None)


# ---------- the inbox ----------

def inbox(bcon, st) -> list[dict]:
    """Posted rows on connected accounts that no entry stands for yet, each with its guess; pending ones follow
    without a guess (the bank can still change them)."""
    from . import bank_unclear
    seen, pfc = history(bcon, st)
    mapped = _mapped(bcon, st)
    ctx = bank_unclear.context(bcon, st, mapped)
    names = {r["id"]: r for r in bcon.execute("SELECT id, name, mask, tally_account_id, since FROM accounts")}
    opened = bank_offsets.openings(st.con)
    prior = naming.snapshots(st.con, ctx.entries) if seen else {}
    rules_version = naming.digest(rules.snapshot(st.con))
    from .inputs import far
    rows = bcon.execute("SELECT * FROM txns WHERE status='new' ORDER BY pending, date DESC, id DESC").fetchall()
    posted = [r for r in rows if not r["pending"] and not _before(r, names[r["account_id"]]["since"])]
    kinds = {a.id: a.kind for a in st.accounts}
    paired = pairs(posted, mapped, kinds, ctx.banks)
    ctx.maybe = maybe(posted, mapped, kinds)
    out = []
    for r in rows:
        if r["account_id"] not in mapped or _before(r, names[r["account_id"]]["since"]):
            continue
        item = {"id": r["id"], "date": r["date"], "authorized_date": r["authorized_date"], "raw": r["raw"],
                "merchant": r["merchant"], "logo": r["logo"], "amount": r["amount"], "pending": bool(r["pending"]),
                "account_id": mapped[r["account_id"]], "bank_account": names[r["account_id"]]["name"],
                "mask": names[r["account_id"]]["mask"], "institution": untrusted_text.clean(ctx.banks.get(r["account_id"]), 120),
                "opening": bank_offsets.key(mapped[r["account_id"]], r) in opened,
                "guess": None, "same": None, "eligible": False}
        if not r["pending"]:
            g = guess(bcon, st, r, seen, pfc, mapped, paired, ctx)
            item["guess"] = g.__dict__
            item["same"] = bank_unclear.same(ctx, r, g)
            pair = paired.get(r["id"]) if g.pair_id else None
            when = min(_day(r), _day(pair)) if pair else _day(r)
            t = Txn(None, when, g.what, g.category_id, g.from_id, g.to_id, g.amount)
            item["eligible"] = bool(g.what and not g.unclear and g.category_id in st.cat
                                    and g.category_id not in st.inactive_categories
                                    and not any(a in st.hidden for a in (t.from_id, t.to_id))
                                    and st.start <= when <= far(st.today)
                                    and not (pair and pair["how"] in MANUAL)
                                    and not (st.cat[g.category_id].type == "Money in" and r["amount"] > 0)
                                    and not validate(t, st.cat[g.category_id].type, st.acct)
                                    and fits(t, item["account_id"], r["amount"]))
        past = [prior.get(tid) for tid in (item["same"] or {}).get("ids", [])]
        other = paired.get(r["id"])
        item["version"] = naming.digest([item, dict(r), dict(other) if other else None, past, rules_version])
        out.append(item)
    return out


def merchant_key(row):
    """Only a named merchant may identify a batch or be learned from a payment."""
    from .bank_unclear import rail
    ks = keys(row)
    return ks[0] if ks and ks[0][2:] and not rail(row) else None


def groups(bcon, st):
    rows = {r["id"]: r for r in bcon.execute("SELECT * FROM txns WHERE status='new' AND pending=0")}
    result = {}
    for item in inbox(bcon, st):
        if item["pending"]:
            continue
        g = item["guess"]
        kind = "outflow" if item["amount"] > 0 else "inflow"
        key = merchant_key(rows[item["id"]])
        if g["pair_id"] or by_plaid(rows[item["id"]]) or (g["category_id"] in st.cat and st.cat[g["category_id"]].type in MOVES):
            key = None
        group = f"{kind}:{key}" if key else f"row:{item['id']}"
        batch = result.setdefault(group, {
            "group_key": group, "label": item["merchant"] or g["what"], "count": 0, "total_cents": 0,
            "ids": [], "sample_raw": item["raw"], "suggested_what": g["suggest"] or g["what"],
            "suggested_category_id": g["category_id"], "kind": kind, "account_id": item["account_id"],
            "latest_date": item["date"], "question": (g["unclear"] or {}).get("question"), "rows": []})
        batch["count"] += 1
        batch["total_cents"] += abs(item["amount"])
        batch["ids"].append(item["id"])
        batch["rows"].append(item)
        if g["unclear"] and not batch["question"]:
            batch["question"] = g["unclear"].get("question")
        if batch["account_id"] != item["account_id"]:
            batch["account_id"] = None
        if batch["suggested_category_id"] != g["category_id"]:
            batch["suggested_category_id"] = None
    return list(result.values())


def _before(r, since: Optional[str]) -> bool:
    """A row from before the inbox starts on its account: the audit shows it, the inbox doesn't."""
    return bool(since) and (r["authorized_date"] or r["date"]) < since


def waiting(bcon, st) -> int:
    """Posted rows the inbox would show."""
    mapped = _mapped(bcon, st)
    since = {r["id"]: r["since"] for r in bcon.execute("SELECT id, since FROM accounts")}
    return sum(1 for r in bcon.execute("SELECT account_id, date, authorized_date FROM txns WHERE status='new' AND "
                                       "pending=0") if r["account_id"] in mapped and not _before(r, since[r["account_id"]]))


def follow(bcon, con, st) -> int:
    """Carry the bank's changes to a posted row (a $40 charge that becomes $45 once the tip settles, a corrected
    date) to the entry Tally made from it: one it added by itself or you added from the inbox, that stands for that
    row alone and still has the amount and date the row had. Anything else (an entry you typed or edited, a transfer)
    is left as it is. Returns how many entries changed."""
    entries = {t.id: t for t in st.txns}
    n = 0
    for r in bcon.execute("SELECT * FROM txns WHERE was_amount IS NOT NULL").fetchall():
        bcon.execute("UPDATE txns SET was_amount=NULL, was_day=NULL WHERE id=?", (r["id"],))
        t = entries.get(r["txn_id"])
        if r["status"] != "linked" or r["how"] not in ("auto", "rule", "added") or t is None or not r["amount"]:
            continue
        if bcon.execute("SELECT COUNT(*) FROM txns WHERE txn_id=? AND status='linked'", (t.id,)).fetchone()[0] > 1:
            continue
        sign = 1 if t.amount == r["was_amount"] else -1 if t.amount == -r["was_amount"] else 0
        if (t.from_id and t.to_id) or r["amount"] * r["was_amount"] <= 0 or con.execute(
                "SELECT 1 FROM transactions WHERE id=? AND split_group IS NOT NULL", (t.id,)).fetchone():
            continue
        if not sign or t.date.isoformat() != r["was_day"]:
            continue  # edited since: yours now
        day = _day(r)
        when = day if day >= st.start else t.date
        con.execute("UPDATE transactions SET amount=?, date=? WHERE id=?", (sign * r["amount"], when.isoformat(), t.id))
        n += 1
    con.commit()
    bcon.commit()
    return n


def reconciliation(bcon, st) -> dict[int, dict]:
    """Per bank account, in cents. Totals use Plaid signs and the same cutoff as Check-In."""
    result = {}
    opened = bank_offsets.openings(st.con)
    counts, amounts = Counter(), Counter()
    if opened:
        for r in bcon.execute("SELECT t.*,a.tally_account_id FROM txns t JOIN accounts a ON a.id=t.account_id "
                              "WHERE status='new' AND pending=0 AND (a.since IS NULL OR COALESCE(t.authorized_date,t.date)>=a.since)"):
            mark = bank_offsets.key(r["tally_account_id"], r)
            if mark in opened:
                counts[r["account_id"]] += 1
                amounts[r["account_id"]] += opened[mark]
    reversed_counts = dict(bcon.execute("SELECT account_id,COUNT(*) FROM txns WHERE how='reversal' GROUP BY account_id"))
    for a in bcon.execute("""
        SELECT a.id, a.tally_account_id, a.current, a.balance_at,
               SUM(CASE WHEN t.pending=1 THEN t.amount ELSE 0 END) pending_total,
               COUNT(CASE WHEN t.pending=0 THEN 1 END) unreviewed_count,
               SUM(CASE WHEN t.pending=0 THEN t.amount ELSE 0 END) unreviewed_total
        FROM accounts a LEFT JOIN txns t ON a.id=t.account_id AND t.status='new'
          AND (a.since IS NULL OR COALESCE(t.authorized_date,t.date)>=a.since)
        WHERE a.tally_account_id IS NOT NULL GROUP BY a.id
    """):
        acct = st.acct.get(a["tally_account_id"])
        if acct:
            balance = st.current.balances.get(acct.id, acct.start_balance)
            delta = (a["unreviewed_total"] - amounts[a["id"]]) * (1 if acct.kind == "card" else -1)
            result[a["id"]] = {"opening_count": counts[a["id"]], "reversals": reversed_counts.get(a["id"], 0),
                               "projected_balance": balance + delta if acct.kind in SYNCED_KINDS else balance,
                               "bank_current": a["current"], "balance_at": a["balance_at"],
                               "ledger_balance": st.current.balances.get(acct.id, acct.start_balance),
                               **{k: a[k] if acct.kind in SYNCED_KINDS else 0
                                  for k in ("pending_total", "unreviewed_count", "unreviewed_total")}}
    return result


def anchor(bcon, con, st, account_ids: set[int] | None = None, *, initialize=False) -> int:
    """Initialize or explicitly reconcile selected accounts. Never called by routine settlement."""
    row = next((r for r in st.rows if r.month == st.today.replace(day=1)), st.rows[-1] if st.rows else None)
    if row is None:
        return 0
    n = 0
    for a in bcon.execute("SELECT id, tally_account_id, current FROM accounts WHERE anchor=1 AND current IS NOT NULL "
                          "AND tally_account_id IS NOT NULL"):
        acct = st.acct.get(a["tally_account_id"])
        if account_ids is not None and a["tally_account_id"] not in account_ids:
            continue
        if initialize and acct and acct.kind in SYNCED_KINDS:
            bank_offsets.capture(bcon, con, acct.id, a["id"], st.today)
        if not acct or acct.id not in row.balances or a["current"] == row.balances[acct.id]:
            continue
        # A balance typed at a month end (investments, loans) is what the month carries from then on: the starting
        # balance no longer reaches today, and moving it only rewrote the months before the typed one, every sync.
        if any(aid == acct.id and m <= row.month for aid, m in st.typed):
            continue
        start = _solve(acct, [t for t in st.txns if t.date <= st.today and acct.id in (t.from_id, t.to_id)],
                       st.typed, [m for m in st.months if m <= row.month], a["current"])
        if start != acct.start_balance:
            con.execute("UPDATE accounts SET start_balance=? WHERE id=?", (start, acct.id))
            n += 1
    if not initialize:
        con.commit()
    return n


def _solve(acct, txns: list, typed: dict, months: list, target: int, passes: int = 12) -> int:
    """The starting balance that brings `acct` to `target` in the last of `months`, worked out by the engine. Cash
    and cards move one for one, so one step lands; a loan accrues interest every month and never goes below zero,
    so it takes a few steps (each scaled by how far the last one moved it). Returns the closest one found."""
    def balance(start: int) -> int:
        return balances([replace(acct, start_balance=start)], txns, typed, months)[months[-1]][acct.id]

    x = acct.start_balance
    gap = target - balance(x)
    best, slope = (abs(gap), x), 1.0
    for _ in range(passes):
        if gap == 0:
            break
        nx = x + (round(gap / slope) or (1 if gap > 0 else -1))
        ngap = target - balance(nx)
        if (step := (gap - ngap) / (nx - x)) > 0:  # flat where a loan sits at zero: keep the last slope
            slope = step
        x, gap = nx, ngap
        best = min(best, (abs(gap), x))
    return best[1]


def decide(bcon, bank_id: int, txn_id: Optional[int], how: str) -> None:
    status = "ignored" if how == "ignored" else "linked"
    bcon.execute("UPDATE txns SET status=?, txn_id=?, how=?, decided_at=? WHERE id=?",
                 (status, txn_id, how, _now(), bank_id))


# ---------- checking the ledger against the bank ----------

def audit(bcon, st, bank_account_id: int) -> dict:
    """For one connected account: the bank's balance against the ledger's, rows the ledger lacks, and entries in
    the bank's date range that no bank row stands for."""
    a = bcon.execute("SELECT * FROM accounts WHERE id=?", (bank_account_id,)).fetchone()
    acct = st.acct.get(a["tally_account_id"]) if a and a["tally_account_id"] else None
    if acct is None:
        return {"error": "Pick the Tally account this bank account is first."}
    rows = bcon.execute("SELECT * FROM txns WHERE account_id=? ORDER BY date", (a["id"],)).fetchall()
    reversals = [{"id": r["id"], "date": r["date"], "amount": r["amount"], "raw": r["raw"], "txn_id": r["txn_id"]}
                 for r in rows if r["how"] == "reversal"]
    posted = [r for r in rows if not r["pending"] and r["how"] != "reversal"]
    first = max(st.start, min((date.fromisoformat(r["date"]) for r in posted), default=st.today))
    linked = {r["txn_id"] for r in posted if r["status"] == "linked"}
    extra = [t for t in st.txns if acct.id in (t.from_id, t.to_id) and first <= t.date <= st.today
             and t.id not in linked]
    missing = [r for r in posted if r["status"] == "new" and date.fromisoformat(r["date"]) >= st.start]
    pending = sum(r["amount"] for r in rows if r["pending"])
    tally = st.expected(acct)
    return {"reversals": reversals, "account_id": acct.id, "bank_account": a["name"], "first": first.isoformat(),
            "bank_balance": a["current"], "tally_balance": tally,
            "gap": (a["current"] - tally) if a["current"] is not None and tally is not None else None,
            "pending": pending, "balance_at": a["balance_at"],
            "matched": len([r for r in posted if r["status"] == "linked"]),
            "missing": [{"id": r["id"], "date": r["date"], "raw": r["raw"], "merchant": r["merchant"],
                         "amount": r["amount"]} for r in missing],
            "extra": [{"id": t.id, "date": t.date.isoformat(), "what": t.what, "amount": t.amount} for t in extra]}
