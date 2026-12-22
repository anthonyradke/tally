"""JSON API for bank sync (bank.py, plaid.py). Every route answers 404 unless Plaid keys are configured, so a server
without them (the real Tally, for now) looks exactly as it did. Same conventions as api.py: cents on the wire,
dollars in request bodies."""
from __future__ import annotations
import asyncio, hmac, json, logging, os, sqlite3, threading, time
from datetime import date, datetime, timedelta, timezone
from typing import Annotated, Optional
from uuid import UUID
from . import sync_progress
from fastapi import APIRouter, BackgroundTasks, Depends, HTTPException, Request
from . import bank, bank_dupes, bank_offsets, bank_pending, bank_review, db, names, plaid, provenance, rules, service, untrusted_text
from .api import Body, Con
from .engine import Txn, month_of
from .entries import _full, _write
from .inputs import bad, body, day, flag, money, opt_id, text, whole


log = logging.getLogger(__name__)


def _on():
    if not plaid.enabled():
        raise HTTPException(404)


router = APIRouter(prefix="/api/bank", dependencies=[Depends(_on)])
Bank = Annotated[sqlite3.Connection, Depends(bank.session)]


def _plaid(fn, *a):
    """Plaid's refusals come back as 424, not 502: the app treats 502 and up as "Tally unreachable" and would queue or
    retry instead of showing Plaid's message."""
    try:
        return fn(*a)
    except plaid.PlaidError as e:
        raise HTTPException(424, {"errors": [e.message], "code": e.code})


@router.get("")
def status(b: Bank, con: Con):
    from .api_setup import suggest
    items = []
    st = service.load(con)
    balances = bank.reconciliation(b, st)
    for it in b.execute("SELECT id, institution, error, synced_at, created_at FROM items ORDER BY id"):
        accts = [{**dict(a), **balances.get(a["id"], {}), "kinds": bank.kinds_for(a),
                  "suggested": suggest(it["institution"], a),
                  "orphaned": a["tally_account_id"] is not None and a["tally_account_id"] not in st.acct} for a in b.execute(
            "SELECT id, name, official_name, mask, type, subtype, tally_account_id, current, available, balance_at, since, skip"
            " FROM accounts WHERE item_id=? ORDER BY id", (it["id"],))]
        items.append({**dict(it), "institution": untrusted_text.clean(it["institution"], 120), "accounts": accts})
    suggestions = {a["id"]: a["suggested"] for item in items for a in item["accounts"]}
    ask = [{**a, "suggested": suggestions.get(a["id"])} for a in bank.ask(b)]
    return {"env": plaid.env(), "items": items, "waiting": bank.waiting(b, st), "ask": ask, "auto": _auto(con)}


@router.post("/link-token")
async def link_token(request: Request, b: Bank):
    """Body: {"item_id"?: id} to repair that connection in place instead of adding one. A new connection's token lets
    one session add several banks where Plaid allows it (`multi`); the phone then hands the token back to /connect."""
    raw = await body(request)
    return await asyncio.to_thread(_link_token, b, opt_id(raw.get("item_id"), "Connection"))


def _link_token(b, iid: Optional[int]) -> dict:
    token = None
    if iid is not None:
        row = b.execute("SELECT access_token FROM items WHERE id=?", (iid,)).fetchone()
        if not row:
            raise HTTPException(404)
        token = row[0]
    user = None if token else bank.plaid_user(b)
    try:
        lt = plaid.link_token(token, user)
    except plaid.PlaidError as e:
        if not user:
            raise HTTPException(424, {"errors": [e.message], "code": e.code})
        user, lt = None, _plaid(plaid.link_token, token)  # Multi-Item Link refused: one bank per session
    return {"link_token": lt, "multi": bool(user)}


def _auto(con) -> bool:
    """Whether this ledger adds the rows it's sure about by itself (one set up from the banks)."""
    row = con.execute("SELECT value FROM settings WHERE key='bank_auto'").fetchone()
    return bool(row and row[0] == "1")


def auto_add(b, con, passes: int = 2, *, rules_only: bool = False) -> int:
    """Add every waiting row that `bank.auto_ok` passes, as its own entry. A move between your own accounts is one
    entry for both sides: the other side is paired with it at once. A second pass picks up merchants the first one
    taught. Returns how many entries were added."""
    added = 0
    for _ in range(passes):
        st = service.load(con)
        bank.link(b, st)
        n = 0
        for item in bank.inbox(b, st):
            if not item["guess"] or (rules_only and item["guess"]["source"] != "rule"):
                continue
            r = b.execute("SELECT * FROM txns WHERE id=?", (item["id"],)).fetchone()
            g = bank.Guess(**item["guess"])
            if r["status"] != "new" or not item["eligible"] or not bank.auto_ok(g, r):
                continue  # decided already, its entry deleted by you before, or not sure enough
            pair = b.execute("SELECT * FROM txns WHERE id=?", (g.pair_id,)).fetchone() if g.pair_id else None
            if g.pair_id and (not pair or pair["status"] != "new" or pair["how"] in bank.MANUAL):
                continue  # its other side was decided meanwhile: guess again next time
            when = min(bank._day(r), bank._day(pair)) if pair else bank._day(r)  # a move happens when money leaves
            t = Txn(None, when, g.what, g.category_id, g.from_id, g.to_id, g.amount)
            try:
                tid = _write(st, t, {})
            except HTTPException:
                continue  # doesn't fit (a date before the ledger starts, a shape the category refuses): it waits
            bank_offsets.apply(con, st.acct[item["account_id"]], r, tid)
            bank.decide(b, r["id"], tid, "rule" if g.source == "rule" else "auto")
            provenance.mark(con, [tid], provenance.AUTO)
            _claim(b, st, pair, t, tid)
            n += 1
        con.commit()
        b.commit()
        added += n
        if not n:
            break
    bank.link(b, service.load(con))
    return added


def _claim(b, st, pair, t: Txn, tid: int, *, attached=False) -> None:
    """The other side of a move (still waiting) stands for the same entry, when the entry has its account on the
    right side."""
    acct = bank._mapped(b, st).get(pair["account_id"]) if pair else None
    if acct and pair["status"] == "new" and bank.fits(t, acct, pair["amount"]):
        bank_offsets.apply(st.con, st.acct[acct], pair, tid)
        if attached:
            bank_review.decide(st.con, pair["id"], tid, "matched")
        else:
            bank.decide(b, pair["id"], tid, "matched")


def _reach_back(b, con) -> None:
    """A ledger set up with all its history starts at the month of the oldest bank row, including rows the bank sent
    after setup (the first sync has only recent ones; the rest follow within minutes)."""
    row = con.execute("SELECT value FROM settings WHERE key='bank_history'").fetchone()
    if not row or row[0] != "all":
        return
    # By the day an entry would carry (authorized, else posted), so the oldest row's entry is never before the start.
    first = b.execute("SELECT MIN(COALESCE(t.authorized_date, t.date)) FROM txns t JOIN accounts a ON a.id=t.account_id"
                      " WHERE a.anchor=1 AND t.pending=0").fetchone()[0]
    start = con.execute("SELECT value FROM settings WHERE key='start_month'").fetchone()[0]
    if first and month_of(date.fromisoformat(first)).isoformat() < start:
        db.set_setting(con, "start_month", month_of(date.fromisoformat(first)).isoformat())
        con.commit()


def _settle(b, con) -> int:
    """Auto-file confident matches. Balance discrepancies stay visible for review."""
    implicit = _auto(con)
    if not implicit and not con.execute("SELECT 1 FROM merchant_rules WHERE enabled=1 AND auto_file=1 LIMIT 1").fetchone():
        return 0
    with bank.settling:  # a sync, a tap and setup can all get here at once
        if implicit:
            _reach_back(b, con)
        return auto_add(b, con, rules_only=not implicit)


def _link(b, con):
    """Pair what can be paired, under the lock every writer of bank decisions takes. Returns the loaded state."""
    with bank.settling:
        st = service.load(con)
        bank.link(b, st)
    return st


def _refresh(b, con, items: Optional[list[int]] = None) -> dict:
    if items is None:
        counts = bank.sync_all(b)
    else:
        counts = {}
        for iid in items:
            try:
                counts[iid] = bank.sync_item(b, iid)
            except plaid.PlaidError as e:
                counts[iid] = {"error": e.code, "message": e.message}
    with bank.settling:
        bank.follow(b, con, service.load(con))  # the bank changed a row Tally made an entry from
        paired = bank.link(b, service.load(con))
        return {"synced": counts, "paired": paired, "added": _settle(b, con)}


def _connected(b, con, access: str, item_id: str) -> dict:
    """A new connection: store it, match its accounts to the ledger's where that's clear, then pull its history."""
    iid = _plaid(bank.add_item, b, access, item_id)
    with bank.settling:
        from .api_setup import reattach
        # A new bank does not grant consent to track every eligible account.
        if _auto(con):
            matched = reattach(b, con, iid)
        elif con.execute("SELECT 1 FROM settings WHERE key='internal:bank_setup_receipt'").fetchone():
            matched = []  # manual setup leaves every new feed for the account picker
        else:
            matched = bank.automap(b, service.load(con), iid)
    return {"item_id": iid, "matched": matched, "made": [], **_refresh(b, con, [iid])}


# Both delivery paths share the result for the lifetime of a Link session.
_used: dict[str, tuple[float, int, bool]] = {}
_connecting = threading.Lock()
_TOKEN_TTL = 6 * 3600
_TOKEN_LIMIT = 512


def _remember(pt: str, iid: int, duplicate: bool = False) -> None:
    if len(_used) >= _TOKEN_LIMIT:
        del _used[next(iter(_used))]
    _used[pt] = (time.monotonic() + _TOKEN_TTL, iid, duplicate)


def connect_tokens(b, con, tokens: list) -> tuple[list[dict], list[dict]]:
    """Each bank of a Link session: a public token, or a session result with its institution and accounts
    (plaid.session_results). A bank that is already connected is left out (bank_dupes): with a session result its
    token is never exchanged; a bare token is exchanged, found to repeat a connection, and removed at Plaid again.
    Returns (connected, already connected)."""
    out, already = [], []
    with _connecting:
        now = time.monotonic()
        for key in [key for key, (until, _, _) in _used.items() if until <= now]:
            del _used[key]
        for x in tokens:
            meta = x if isinstance(x, dict) else None
            pt = meta["public_token"] if meta else x
            if pt in _used:
                _, iid, duplicate = _used[pt]
                it = b.execute("SELECT institution FROM items WHERE id=?", (iid,)).fetchone()
                if it and duplicate:
                    already.append({"item_id": iid, "institution": it[0]})
                elif it:
                    out.append({"item_id": iid, "matched": [], "made": [], "synced": {}, "paired": 0, "added": 0})
                continue
            if meta and (dup := bank_dupes.check_session(b, meta)):
                _remember(pt, dup["item_id"], True)
                log.warning("left out a second connection to %s (connection %s): not exchanged",
                            dup["institution"], dup["item_id"])
                already.append(dup)
                continue
            try:
                access, item_id = plaid.exchange(pt)
            except plaid.PlaidError as e:
                if e.code == "INVALID_PUBLIC_TOKEN":  # exchanged already (by the other path, before a restart)
                    continue
                raise HTTPException(424, {"errors": [e.message], "code": e.code})
            if not meta and (dup := bank_dupes.check_new(b, access, item_id)) and _drop(access):
                _remember(pt, dup["item_id"], True)
                log.warning("removed a second connection to %s (connection %s)", dup["institution"], dup["item_id"])
                already.append(dup)
                continue
            try:
                out.append(_connected(b, con, access, item_id))
            finally:
                # add_item persists the token even if the first accounts request fails.
                saved = b.execute("SELECT id FROM items WHERE item_id=?", (item_id,)).fetchone()
                if saved:
                    _remember(pt, saved[0])
    return out, already


def _drop(access: str) -> bool:
    """Remove a just-made repeat connection at Plaid. If Plaid refuses, it's kept like any other (so it can still be
    disconnected from Settings) rather than lost with its token."""
    try:
        plaid.remove(access)
        return True
    except plaid.PlaidError as e:
        log.warning("could not remove a repeat connection: %s", e.code)
        return False


@router.post("/connect", status_code=201)
async def connect(request: Request, b: Bank, con: Con):
    """Body: {"public_token": from Plaid Link} for one bank, or {"link_token": the session's} after a session that
    could add several. Stores each connection, then pulls its history. `already`: banks signed in to again that were
    connected before, left out."""
    raw = await body(request)
    pt = text(raw.get("public_token"), "Public token", 200)
    lt = text(raw.get("link_token"), "Link token", 200)
    if not pt and not lt:
        bad("Missing public_token.")
    tokens = [pt] if pt else await asyncio.to_thread(_plaid, plaid.session_results, lt)
    made, already = await asyncio.to_thread(connect_tokens, b, con, tokens)
    if pt and not made:
        bad(f"{already[0]['institution'] or 'That bank'} is already connected." if already
            else "That bank is already connected.")
    first = made[0] if made else {"item_id": None, "matched": [], "synced": {}, "paired": 0, "added": 0}
    synced = {iid: result for m in made for iid, result in m["synced"].items()}
    return {**first, "items": [m["item_id"] for m in made], "already": already, "synced": synced}


@router.delete("/items/{iid}", status_code=204)
def disconnect(iid: int, b: Bank):
    row = b.execute("SELECT access_token FROM items WHERE id=?", (iid,)).fetchone()
    if not row:
        raise HTTPException(404)
    try:
        plaid.remove(row[0])
    except plaid.PlaidError as e:
        if e.code not in ("ITEM_NOT_FOUND", "INVALID_ACCESS_TOKEN"):
            raise HTTPException(424, {"errors": [e.message], "code": e.code})
    with _connecting, bank.settling:
        if not bank._connected(b, iid, row[0]):
            return
        for pt in [pt for pt, (_, saved, _) in _used.items() if saved == iid]:
            del _used[pt]
        bank.forget(b, iid)
        b.execute("DELETE FROM items WHERE id=?", (iid,))
        b.execute("DELETE FROM meta WHERE key=?", (f"repair:{iid}",))
        b.commit()


@router.put("/accounts/{aid}")
async def map_account(aid: int, request: Request, b: Bank, con: Con):
    """Body: {"tally_account_id": id or null}: which ledger account this bank account is (null: not tracked, don't
    ask again). {"tally_account_id": null, "ask": true} puts it back among the accounts to ask about (the Undo of
    "Not Tracked")."""
    raw = await body(request)
    target = opt_id(raw.get("tally_account_id"), "Account")
    if raw.get("ask") is not None and not isinstance(raw.get("ask"), bool):
        bad("ask is true or false.")
    if "tally_account_id" not in raw and not raw.get("create"):
        bad("Choose an account or create one.")
    return await asyncio.to_thread(_map_account, b, con, aid, target, raw.get("ask") is True, raw)


def _map_account(b, con, aid: int, target: Optional[int], ask: bool = False, raw=None) -> dict:
    from .api_setup import create_linked
    raw = raw or {}
    create = flag(raw.get("create", False), "Create")
    preview = flag(raw.get("preview", False), "Preview")
    with bank.settling, con, b:
        con.execute("BEGIN IMMEDIATE")
        st = service.load(con)
        a = b.execute("SELECT a.*,i.institution FROM accounts a JOIN items i ON a.item_id=i.id WHERE a.id=?",
                      (aid,)).fetchone()
        if not a:
            raise HTTPException(404)
        if create and (target is not None or a["tally_account_id"] is not None or ask):
            bad("Create an account only for an unassigned feed.")
        if target is not None:
            if target not in st.acct or target in st.hidden or st.acct[target].kind not in bank.kinds_for(a):
                bad("Choose an active account of the same kind.")
            if b.execute("SELECT 1 FROM accounts WHERE tally_account_id=? AND id!=?", (target, aid)).fetchone():
                bad(f"Another bank account is already {st.acct[target].name}.")
        unchanged = (not create and target == a["tally_account_id"]
                     and (target is not None or bool(a["skip"]) != ask))
        since = a["since"]
        if create:
            hist = con.execute("SELECT value FROM settings WHERE key='bank_history'").fetchone()
            since = None if hist and hist[0] == "all" else st.start.isoformat()
        elif target and not a["tally_account_id"] and not a["skip"] and since is None:
            since = bank.start_for(st, target)
        rows = [dict(r) for r in b.execute("SELECT * FROM txns WHERE account_id=? ORDER BY id", (aid,))]
        linked = sum(r["status"] == "linked" or r["how"] == "reversal" for r in rows)
        count = sum(r["status"] == "new" and not r["pending"] and not bank._before(r, since) for r in rows)
        version = names.digest([dict(a), rows, since, target, create, ask, raw.get("name"),
                                st.acct[target].name if target else None])
        plan = {"since": since, "affected": 0 if unchanged else count, "linked": linked, "version": version,
                "paired": 0, "tally_account_id": target}
        if preview or unchanged:
            return plan
        if linked:
            raise HTTPException(409, {"errors": ["This feed has linked entries. Review its links before remapping."]})
        if ("version" in raw or (a["tally_account_id"] and count)) and raw.get("version") != version:
            raise HTTPException(409, {"errors": ["Preview the affected bank rows before changing this mapping."]})
        if create:
            plan["tally_account_id"] = create_linked(b, con, a, text(raw.get("name"), "Name"), since)
            if since is None:
                _reach_back(b, con)
        elif ask and target is None:
            b.execute("UPDATE accounts SET tally_account_id=NULL,anchor=0,skip=0 WHERE id=?", (aid,))
        else:
            bank.assign(b, st, aid, target)
        plan["paired"] = bank.link(b, service.load(con))
        return plan


@router.get("/sync-progress/{key}")
def sync_counts(key: UUID):
    return sync_progress.snapshot(key)


@router.post("/sync")
def sync(b: Bank, con: Con, max_age: Optional[int] = None, repaired: Optional[int] = None,
         progress_id: Optional[UUID] = None):
    """`max_age` (seconds): skip asking the banks when every connection was checked more recently than that (the app
    asks on every open; the banks only change a few times a day). `repaired`: a connection the phone just signed in
    again through update mode (Link finished, not cancelled): this sync clears its expiry warning.

    Plaid is also asked to check the banks themselves now (bank.refresh); what they have arrives minutes later
    through the webhook. A pull to refresh (no `max_age`) asks every bank not asked in the last 10 minutes before it
    syncs; opening the app asks those not asked within the hour, without waiting for the answer. `refreshing` is how
    many banks were asked."""
    if repaired is not None:
        if not b.execute("SELECT 1 FROM items WHERE id=?", (repaired,)).fetchone():
            raise HTTPException(404)
        with bank.settling:
            bank.set_meta(b, f"repair:{repaired}", bank._now())
        return {**_refresh(b, con, [repaired]), "refreshing": 0}
    if max_age is None:
        asked = bank.claim_refresh(b, bank.REFRESH_PULL)
        refreshed = bank.refresh(b, asked)
        with sync_progress.track(progress_id):
            return {**_refresh(b, con), "refreshing": len(asked), "refresh_results": refreshed}
    asked = bank.claim_refresh(b, bank.REFRESH_OPEN, skip_errors=True)
    refresh_later(asked)
    if bank.fresh(b, max_age):
        with bank.settling:
            return {"synced": {}, "paired": bank.link(b, service.load(con)), "refreshing": len(asked)}
    return {**_refresh(b, con), "refreshing": len(asked)}


def refresh_later(items: list[tuple[int, str]]) -> Optional[threading.Thread]:
    """bank.refresh on its own thread and database connection, so the caller doesn't wait for Plaid."""
    if not items:
        return None
    path = os.environ.get("TALLY_BANK_DB")  # the request's database, even if the setting changes meanwhile

    def run():
        try:
            b = bank.connect(path)
            try:
                bank.refresh(b, items)
            finally:
                b.close()
        except Exception:  # noqa: BLE001
            log.exception("bank refresh failed")
    t = threading.Thread(target=run, name="tally-refresh-later", daemon=True)
    t.start()
    return t


SYNC_HOURS = float(os.environ.get("TALLY_BANK_SYNC_HOURS", "4"))


def sync_now(items: Optional[list[int]] = None) -> None:
    """One background check of the banks (all, or these connections), on its own database connections."""
    b, con = bank.connect(), db.connect()
    try:
        _refresh(b, con, items)
    finally:
        b.close()
        con.close()


# Plaid is asked to check every bank every REFRESH_HOURS from REFRESH_FROM to REFRESH_UNTIL, server local time
# (TZ=America/Denver on x1): 07:00, 09:00, ... 23:00. 0 turns it off.
REFRESH_HOURS = float(os.environ.get("TALLY_BANK_REFRESH_HOURS", "2"))
REFRESH_FROM, REFRESH_UNTIL = 7, 23


def next_refresh(now: datetime) -> datetime:
    """The first scheduled refresh after `now` (naive local time)."""
    first = now.replace(hour=REFRESH_FROM, minute=0, second=0, microsecond=0)
    last = now.replace(hour=REFRESH_UNTIL, minute=0, second=0, microsecond=0)
    t = first
    while t <= last:
        if t > now:
            return t
        t += timedelta(hours=REFRESH_HOURS)
    return first + timedelta(days=1)


def refresh_now() -> dict[int, str]:
    """One scheduled ask of every working bank (not those in error, not one asked in the last 10 minutes)."""
    b = bank.connect()
    try:
        return bank.refresh(b, bank.claim_refresh(b, bank.REFRESH_PULL, skip_errors=True))
    finally:
        b.close()


async def refresh_loop() -> None:
    while REFRESH_HOURS > 0:
        at = next_refresh(datetime.now())
        # In steps, so a suspended machine or a changed clock doesn't oversleep by much.
        while (left := (at - datetime.now()).total_seconds()) > 0:
            await asyncio.sleep(min(left, 900))
        try:
            await asyncio.to_thread(refresh_now)
        except Exception:
            log.exception("bank refresh failed")


async def _sync_every() -> None:
    while SYNC_HOURS > 0:
        await asyncio.sleep(SYNC_HOURS * 3600)
        try:
            await asyncio.to_thread(sync_now)
        except Exception:
            log.exception("bank sync failed")


async def sync_loop() -> None:
    """Points every connection at the webhook, then checks the banks every SYNC_HOURS while the server runs (the
    webhook brings news sooner; this catches anything it missed), and asks Plaid to check them on the
    refresh schedule."""
    if not plaid.enabled():
        return
    try:
        b = bank.connect()
        try:
            await asyncio.to_thread(bank.point_webhooks, b)
        finally:
            b.close()
    except Exception:
        log.exception("couldn't point the connections at the webhook")
    await asyncio.gather(_sync_every(), refresh_loop())


# ---------- Plaid's webhook ----------
# Public, through its own Tailscale Funnel path, so it skips the login (auth.refuse) and proves itself instead: the
# URL carries a secret (the last part of PLAID_WEBHOOK_URL), and Plaid signs every message (plaid.verify_webhook).
hook = APIRouter()
SYNC_CODES = {"SYNC_UPDATES_AVAILABLE", "DEFAULT_UPDATE", "INITIAL_UPDATE", "HISTORICAL_UPDATE", "TRANSACTIONS_REMOVED"}
ITEM_TROUBLE = {"PENDING_EXPIRATION", "PENDING_DISCONNECT", "USER_PERMISSION_REVOKED", "USER_ACCOUNT_REVOKED"}


def _hook_key() -> str:
    return (plaid.webhook_url() or "").rstrip("/").rsplit("/", 1)[-1]


def handle(msg: dict) -> None:
    """What a verified webhook asks for, run after the answer has gone back to Plaid."""
    kind, code = msg.get("webhook_type"), msg.get("webhook_code")
    b, con = bank.connect(), db.connect()
    try:
        if kind == "LINK" and code in ("SESSION_FINISHED", "ITEM_ADD_RESULT"):
            tokens = msg.get("public_tokens") or ([msg["public_token"]] if msg.get("public_token") else [])
            if tokens and msg.get("link_token"):  # read the session for each bank's institution and accounts
                try:
                    tokens = plaid.session_results(msg["link_token"]) or tokens
                except plaid.PlaidError:
                    pass
            connect_tokens(b, con, tokens)
            return
        row = b.execute("SELECT id FROM items WHERE item_id=?", (msg.get("item_id") or "",)).fetchone()
        if not row:
            return
        if kind == "TRANSACTIONS" and code in SYNC_CODES:
            _refresh(b, con, [row["id"]])
        elif kind == "ITEM" and code in ITEM_TROUBLE | {"ERROR", "LOGIN_REPAIRED"}:
            error = None if code == "LOGIN_REPAIRED" else code
            if code == "ERROR":
                error = (msg.get("error") or {}).get("error_code") or "ERROR"
            with bank.settling, b:
                b.execute("UPDATE items SET error=? WHERE id=? AND item_id=?", (error, row["id"], msg["item_id"]))
            if code == "LOGIN_REPAIRED":
                _refresh(b, con, [row["id"]])
    except Exception:
        log.exception("webhook %s %s failed", kind, code)
    finally:
        b.close()
        con.close()


@hook.post("/api/bank/webhook/{key}")
async def webhook(key: str, request: Request, tasks: BackgroundTasks):
    want = _hook_key()
    if not plaid.enabled() or not want or not hmac.compare_digest(key.encode(), want.encode()):
        raise HTTPException(404)
    raw = await request.body()
    if not await asyncio.to_thread(plaid.verify_webhook, raw, request.headers.get("plaid-verification")):
        raise HTTPException(401)
    try:
        msg = json.loads(raw)
    except ValueError:
        raise HTTPException(400)
    tasks.add_task(asyncio.to_thread, handle, msg)
    return {"ok": True}


@router.get("/inbox")
def inbox(b: Bank, con: Con):
    with bank.settling:
        return bank.inbox(b, _link(b, con))


@router.get("/inbox/groups")
def groups(b: Bank, con: Con):
    with bank.settling:
        return bank.groups(b, _link(b, con))


_DECIDED_IMPORTS = """
    SELECT t.*,a.since,a.mask,i.institution FROM txns t JOIN accounts a ON a.id=t.account_id
    JOIN items i ON i.id=a.item_id WHERE t.pending=0 AND t.status!='new'
    AND t.how IS NOT 'reversal' AND t.how IS NOT 'zero'
"""


@router.get("/imports")
def imports(b: Bank, con: Con):
    """One snapshot of posted bank rows in tracked history. Count transfer legs separately.

    The phone counts these arrays directly, including decisions older than /recent's window.
    A matched leg of a transfer is a match even if its other leg created the entry.
    """
    with bank.settling:
        st = _link(b, con)
        mapped = bank._mapped(b, st)
        entries = {t.id: t for t in st.txns}
        result = {"matched": [], "auto": [], "added": [], "skipped": [],
                  "waiting": [item for item in bank.inbox(b, st) if not item["pending"]]}
        for r in b.execute(_DECIDED_IMPORTS + " ORDER BY t.date DESC,t.id DESC"):
            acct = mapped.get(r["account_id"])
            if acct is None or bank._before(r, r["since"]):
                continue
            item = {"id": r["id"], "date": r["date"], "amount": r["amount"], "raw": r["raw"],
                    "merchant": r["merchant"], "account_id": acct, "mask": r["mask"],
                    "institution": untrusted_text.clean(r["institution"], 120)}
            if r["status"] == "ignored":
                # Deleted automatic entries can retain a transaction id. Never offer a link to it.
                item["version"] = names.digest([dict(r), acct])
                result["skipped"].append(item)
            else:
                t = entries[r["txn_id"]]
                item.update(txn_id=t.id, what=t.what, category_id=t.category_id)
                branch = {"auto": "auto", "rule": "auto", "added": "added"}.get(r["how"], "matched")
                result[branch].append(item)
        return result


@router.post("/imports/{bid}/reopen")
def reopen_import(bid: int, raw: Body, b: Bank, con: Con):
    """Return only the exact set-aside row shown in Imports to manual review."""
    with bank.settling, b:
        r = b.execute(_DECIDED_IMPORTS + " AND t.id=? AND t.status='ignored'", (bid,)).fetchone()
        acct = bank._mapped(b, service.load(con)).get(r["account_id"]) if r else None
        if acct is None or bank._before(r, r["since"]) or raw.get("version") != names.digest([dict(r), acct]):
            bank_review.conflict()
        unlink(b, bid)
    return {"ok": True}


@router.post("/inbox/batch")
def batch(b: Bank, con: Con, raw: Body):
    ids = bank_review.row_ids(raw)
    action = raw.get("action")
    if action not in ("add", "skip"):
        bad("Choose rows to add or skip.")
    remember = flag(raw.get("save_rule", False), "Save rule")
    reviewed = flag(raw.get("reviewed", False), "Reviewed")
    auto_file = flag(raw.get("auto_file", True), "Auto file")
    with bank_review.writing(b, con):
        prior = rules.snapshot(con) if remember else {}
        st = service.load(con)
        requested = set(ids)
        group = next((g for g in bank.groups(b, st) if requested.issubset(g["ids"])), None)
        if group is None:
            raise HTTPException(409, {"errors": ["These rows no longer belong to one waiting group."]})
        items = {r["id"]: r for r in group["rows"]}
        for bid in ids:
            if "versions" in raw:
                bank_review.check(raw["versions"], items[bid])
            if (action == "add" and items[bid]["guess"]["unclear"] and not reviewed
                    and not ("category_id" in raw and "versions" not in raw)):
                bad("Review the questions before adding these rows.")
        mapped = bank._mapped(b, st)
        created, rid = [], None
        for bid in ids:
            row = _bank_row(b, bid)
            tid = None
            if action == "add":
                g = items[bid]["guess"]
                cat = whole(raw["category_id"], "Category") if raw.get("category_id") is not None else g["category_id"]
                what = text(raw.get("what", g["what"]), "Name")
                if not what or cat not in st.cat or cat in st.inactive_categories or st.cat[cat].type in bank.MOVES or g["pair_id"]:
                    bad("Check the name, category and transfer accounts individually.")
                if st.cat[cat].type == "Money in" and row["amount"] > 0:
                    bad("Choose a spending category for a charge.")
                acct = mapped[row["account_id"]]
                if acct in st.hidden:
                    bad("Choose an active account.")
                f, t, amt = bank.shape(st, cat, acct, None, row["amount"])
                tid = _write(st, Txn(None, bank._day(row), what, cat, f, t, amt), {})
                bank_offsets.apply(con, st.acct[acct], row, tid)
                created.append(tid)
                provenance.mark(con, [tid], provenance.OWNER if "what" in raw or "category_id" in raw
                                else provenance.ACCEPTED)
                if remember and not group["group_key"].startswith("row:") and (key := bank.merchant_key(row)) and rid is None:
                    rid = rules.save(con, {"match_type": "key", "pattern": key, "what": what,
                                           "category_id": cat, "auto_file": bool(auto_file), "enabled": True})["id"]
            bank_review.decide(con, bid, tid, "added" if tid else "ignored")
        op = bank_review.receipt(con, ids, created, rules.change(con, prior, rid))
    return {"count": len(ids), "created_ids": created, "rule_id": rid, "operation_id": op}


@router.post("/inbox/undo")
def undo_review(b: Bank, con: Con, raw: Body):
    with bank_review.writing(b, con):
        return bank_review.undo(con, text(raw.get("operation_id"), "Operation"))


@router.get("/pending")
def pending(b: Bank, con: Con):
    """Pending rows on tracked accounts, each shaped like the entry it would become (bank_pending). Read only: Activity
    shows them dimmed until the bank posts them."""
    return bank_pending.pending(b, service.load(con))


def _bank_row(b, bid: int):
    r = b.execute("SELECT * FROM txns WHERE id=?", (bid,)).fetchone()
    if not r:
        raise HTTPException(404)
    if r["status"] != "new":
        raise HTTPException(409, {"errors": ["That one is already done."]})
    if r["pending"]:
        bad("It's still pending at the bank; it can change until it posts.")
    return r


def _accept(b, st, r, over: dict, g: Optional[bank.Guess] = None, *, attached=False) -> int:
    """Write the entry a bank row stands for (the guess, with anything the body sends instead), and pair the other
    side of a move with it. Doesn't commit the ledger."""
    g = g or bank.guess(b, st, r)
    cat = whole(over["category_id"], "Category") if over.get("category_id") not in (None, "") else g.category_id
    acct = bank._mapped(b, st).get(r["account_id"])
    if not acct:
        bank_review.conflict()
    if cat not in st.cat or cat in st.inactive_categories:
        bad("Pick a category.")
    if st.cat[cat].type == "Money in" and r["amount"] > 0:
        bad("A withdrawal cannot be filed as income.")
    if "from_id" in over or "to_id" in over or cat != g.category_id:
        other = g.to_id if g.from_id == acct else g.from_id if g.to_id == acct else None
        f, t, amt = bank.shape(st, cat, acct, other, r["amount"])
        f = opt_id(over["from_id"], "From") if "from_id" in over else f
        t = opt_id(over["to_id"], "To") if "to_id" in over else t
    else:
        f, t, amt = g.from_id, g.to_id, g.amount
    if "amount" in over:
        amt = money(over["amount"])
    when = day(over["date"]) if over.get("date") else date.fromisoformat(r["authorized_date"] or r["date"])
    what = text(over["what"], "Description") if "what" in over else g.what
    meta = {"note": text(over.get("note"), "Note", 2000)}
    entry = Txn(None, when, what, cat, f, t, amt)
    if not bank.fits(entry, acct, r["amount"]):
        bad("Keep the bank account, amount and direction. Choose only the other side of a transfer.")
    if any(a in st.hidden for a in (f, t)):
        bad("Choose an active account.")
    tid = _write(st, entry, meta)
    bank_offsets.apply(st.con, st.acct[acct], r, tid)
    if attached:
        bank_review.decide(st.con, r["id"], tid, "added")
    else:
        bank.decide(b, r["id"], tid, "added")
    # Tally's guess added as it was is yours to keep but still Tally's wording; any change makes it your answer.
    changed = any(k in over for k in ("what", "category_id", "from_id", "to_id", "amount"))
    provenance.mark(st.con, [tid], provenance.OWNER if changed else provenance.ACCEPTED)
    if g.pair_id:
        _claim(b, st, b.execute("SELECT * FROM txns WHERE id=?", (g.pair_id,)).fetchone(), entry, tid, attached=attached)
    return tid


@router.post("/inbox/{bid}/accept", status_code=201)
async def accept(bid: int, request: Request, b: Bank, con: Con):
    """Body (all optional): what, category_id, from_id, to_id, amount (dollars), date, note."""
    over = await body(request)
    return await asyncio.to_thread(_accept_one, b, con, bid, over)


def _accept_one(b, con, bid: int, over: dict) -> dict:
    with bank.settling:
        with bank_review.writing(b, con):
            r = _bank_row(b, bid)
            st = service.load(con)
            item = _reviewed(b, st, bid, over.get("version"))
            g = bank.Guess(**item["guess"])
            past = None
            if over.get("past_ids"):
                ids = bank_review.row_ids({"ids": over["past_ids"]})
                if not over.get("version") or set(ids) != set((item["same"] or {}).get("ids", [])):
                    bank_review.conflict()
                what = over.get("what") if over.get("what") != g.what else None
                cat = over.get("category_id") if over.get("category_id") != g.category_id else None
                past = names.apply(con, ids, what, cat, commit=False)["before"]
            tid = _accept(b, st, r, over, g, attached=True)
            claimed = [x[0] for x in con.execute("SELECT id FROM feed.txns WHERE txn_id=?", (tid,))]
            op = bank_review.receipt(con, claimed, [tid], past=past)
            result = _full(con, [tid])[0]
        bank.link(b, service.load(con))
        _settle(b, con)
    return {**result, "operation_id": op}


def _reviewed(b, st, bid, version):
    item = next((x for x in bank.inbox(b, st) if x["id"] == bid), None)
    if not item or (version is not None and item["version"] != version):
        bank_review.conflict()
    return item


@router.post("/inbox/accept")
def accept_many(raw: Body, b: Bank, con: Con):
    """A versioned request returns the actual created entries and claimed bank rows."""
    ids = bank_review.row_ids(raw)
    with bank.settling:
        return _accept_rows(b, con, ids, raw)


def _accept_rows(b, con, ids: list[int], raw=None):
    raw = raw or {}
    with bank_review.writing(b, con):
        st = service.load(con)
        items = {x["id"]: x for x in bank.inbox(b, st)}
        done, claimed = [], set()
        for bid in ids:
            item = items.get(bid)
            if bid in claimed or not item or not item["eligible"]:
                continue
            if "versions" in raw:
                versions = raw["versions"]
                if not isinstance(versions, dict) or versions.get(str(bid)) != item["version"]:
                    continue
            g = bank.Guess(**item["guess"])
            if g.pair_id and (g.pair_id in claimed or not items.get(g.pair_id, {}).get("eligible")):
                continue
            if g.pair_id and g.pair_id in ids and "versions" in raw:
                if versions.get(str(g.pair_id)) != items[g.pair_id]["version"]:
                    continue
            r = _bank_row(b, bid)
            tid = _accept(b, st, r, {}, g, attached=True)
            done.append(tid)
            claimed.add(bid)
            if g.pair_id:
                claimed.add(g.pair_id)
        op = bank_review.receipt(con, sorted(claimed), done) if done else None
        entries = _full(con, done) if done else []
    if "versions" in raw:
        return {"entries": entries, "added": len(done), "skipped": len(set(ids) - claimed),
                "ids": sorted(claimed), "operation_id": op}
    return entries


@router.post("/inbox/accept-sure")
def accept_sure(b: Bank, con: Con):
    """Add every posted row whose guess is "sure" and clear (bank_unclear), each as its own entry. Returns the new
    entries."""
    with bank.settling:
        return _accept_sure(b, con)


def _accept_sure(b, con) -> list:
    """The same loop as Add all: a row that can't make a whole entry waits, and the rest are added and settled."""
    st = _link(b, con)
    result = _accept_rows(b, con, [x["id"] for x in bank.inbox(b, st)
                                    if x["eligible"] and x["guess"]["confidence"] == "sure"])
    _settle(b, con)
    return result


@router.post("/inbox/{bid}/pair")
async def pair(bid: int, request: Request, b: Bank, con: Con):
    """Body: {"txn_id": id, "how"?: "manual" | "auto"}: this bank row is that entry, already in Tally. "auto" is for
    putting back an entry Tally added by itself (the Undo of Remove), so it stays under Added Automatically."""
    raw = await body(request)
    tid = whole(raw.get("txn_id"), "Entry")
    how = raw.get("how") or "manual"
    if how not in ("manual", "auto"):
        bad("how is manual or auto.")
    return await asyncio.to_thread(_pair, b, con, bid, tid, how)


def _pair(b, con, bid: int, tid: int, how: str = "manual") -> dict:
    with bank.settling:
        r = _bank_row(b, bid)
        e = con.execute("SELECT * FROM transactions WHERE id=?", (tid,)).fetchone()
        if not e:
            raise HTTPException(404)
        mapped = bank._mapped(b, service.load(con))
        acct = mapped.get(r["account_id"])
        if acct is None:
            bad("Pick the Tally account this bank account is first.")
        t = Txn(e["id"], date.fromisoformat(e["date"]), e["what"], e["category_id"], e["from_account_id"],
                e["to_account_id"], e["amount"])
        # The amount may differ (a tip added at the bank); the account and the direction can't.
        if acct not in (t.from_id, t.to_id) or bank._out(t, acct) != (r["amount"] > 0):
            bad("That entry isn't this bank line: it doesn't move money the same way on this account.")
        if any(mapped.get(o["account_id"]) == acct for o in b.execute(
                "SELECT account_id FROM txns WHERE txn_id=? AND status='linked'", (tid,))):
            raise HTTPException(409, {"errors": ["Another bank line on this account is already that entry."]})
        # Pairing by hand can also resolve an ambiguous bank replacement.
        old = b.execute("SELECT * FROM txns WHERE account_id=? AND txn_id=? AND how='reversal'",
                        (r["account_id"], tid)).fetchone()
        if old:
            bank._reinstate(b, old, bid)
        bank.decide(b, bid, tid, how)
        b.commit()
    return {"ok": True}


@router.post("/inbox/{bid}/ignore")
def ignore(bid: int, b: Bank, con: Con, version: Optional[str] = None):
    with bank_review.writing(b, con):
        _reviewed(b, service.load(con), bid, version)
        bank_review.decide(con, bid, None, "ignored")
        op = bank_review.receipt(con, [bid], [])
    return {"ok": True, "operation_id": op}


@router.get("/recent")
def recent(b: Bank, con: Con, days: int = 7):
    """Rows Tally added by itself lately, newest first, with the entry each became: what the check-in shows as
    "Added for you", to look over or undo."""
    st = service.load(con)
    entries = {t.id: t for t in st.txns}
    mapped = bank._mapped(b, st)
    out = []
    cut = (datetime.now(timezone.utc) - timedelta(days=max(1, min(days, 90)))).isoformat(timespec="seconds")
    for r in b.execute("SELECT * FROM txns WHERE how IN ('auto','rule') AND status='linked' AND decided_at >= ? "
                       "ORDER BY decided_at DESC, date DESC LIMIT 200", (cut,)):
        t = entries.get(r["txn_id"])
        if t:
            out.append({"id": r["id"], "txn_id": t.id, "date": t.date.isoformat(), "what": t.what,
                        "category_id": t.category_id, "amount": t.amount, "raw": r["raw"],
                        "account_id": mapped.get(r["account_id"], t.from_id if t.from_id is not None else t.to_id)})
    return out


@router.post("/txns/{bid}/reset")
def reset(bid: int, b: Bank):
    """Undo a pairing or an ignore. The entry itself stays; delete it in Tally if it shouldn't be there."""
    with bank.settling:
        if not unlink(b, bid):
            raise HTTPException(404)
        b.commit()
    return {"ok": True}


def unlink(b, bid: int) -> bool:
    """`reset` without the commit: the row back to waiting. False when there's no such row."""
    return bool(b.execute("UPDATE txns SET status='new', txn_id=NULL, how='review', decided_at=NULL WHERE id=? AND how IS NOT 'reversal'",
                          (bid,)).rowcount)


@router.get("/audit/{aid}")
def audit(aid: int, b: Bank, con: Con):
    r = bank.audit(b, _link(b, con), aid)
    if "error" in r:
        bad(r["error"])
    return r


@router.post("/sandbox/connect", status_code=201)
def sandbox_connect(b: Bank, con: Con, institution: Optional[str] = None):
    """Sandbox only: connect a made-up test bank without the phone, for trying the flow end to end."""
    if plaid.env() != "sandbox":
        raise HTTPException(404)
    pt = _plaid(plaid.sandbox_item, *([institution] if institution else []))
    access, item_id = _plaid(plaid.exchange, pt)
    return _connected(b, con, access, item_id)
