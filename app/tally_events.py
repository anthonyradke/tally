"""Non-financial events for the owner's alert feed (docs/connector-api.md, "Events file"): a repayment recorded on an
owes-me account, an expected monthly payment not seen by its day. Written to `events.json` next to the database (or
`TALLY_EVENTS`), atomically, readable by the ops collector. Never amounts and never names beyond an account's label or
an expected payment's label; the alert points to the connector's owed and recurring tools for the figures.

`check()` runs every 30 minutes while the server runs (`loop`) and is cheap: a few small queries. Repayments are
found by entry id: the file keeps the highest entry id looked at, so each repayment is reported once, and the first
run starts from the newest entry instead of reporting history."""
from __future__ import annotations
import asyncio
import json
import logging
import os
import tempfile
import threading
from datetime import date, datetime, timedelta, timezone
from typing import Optional

from . import expected_payments as expected
from .owes import MARK

log = logging.getLogger(__name__)
KEEP_DAYS = 30
KEEP_MAX = 200
EVERY = 1800  # seconds
_lock = threading.Lock()


def path() -> str:
    return os.environ.get("TALLY_EVENTS") or os.path.join(
        os.path.dirname(os.path.abspath(os.environ.get("TALLY_DB", "data/tally.db"))), "events.json")


def _now() -> datetime:
    return datetime.now(timezone.utc)


def read(p: Optional[str] = None) -> dict:
    try:
        with open(p or path(), encoding="utf-8") as f:
            d = json.load(f)
        if isinstance(d, dict) and isinstance(d.get("events"), list):
            return d
    except (OSError, ValueError):
        pass
    return {"schema": 1, "cursor": {}, "events": []}


def _write(p: str, d: dict) -> None:
    folder = os.path.dirname(p) or "."
    os.makedirs(folder, exist_ok=True)
    fd, tmp = tempfile.mkstemp(prefix=".events-", dir=folder)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            json.dump(d, f, indent=1)
            f.flush()
            os.fsync(f.fileno())
        os.chmod(tmp, 0o644)
        os.replace(tmp, p)
    except BaseException:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def _repayments(con, after: Optional[int]) -> tuple[list[dict], int]:
    """Entries added since entry id `after` that move money out of an owes-me account to one of the owner's own."""
    top = con.execute("SELECT COALESCE(MAX(id), 0) FROM transactions").fetchone()[0]
    if after is None:
        return [], top
    owes = {r["id"]: r["name"] for r in con.execute("SELECT id, name FROM accounts") if MARK in r["name"].lower()}
    out = []
    for r in con.execute("SELECT id, from_account_id, to_account_id FROM transactions WHERE id > ? ORDER BY id",
                         (after,)):
        if r["from_account_id"] in owes and r["to_account_id"] is not None and r["to_account_id"] not in owes:
            label = owes[r["from_account_id"]][:60]
            out.append({"id": f"repayment-{r['id']}", "kind": "repayment_recorded", "severity": "info",
                        "title": f"Repayment recorded on {label}", "account": label, "see": "tally_owed"})
    return out, top


def _missing(con, bcon, today: date) -> list[dict]:
    out = []
    for p in expected.status(con, bcon, today):
        if p["status"] == "late":
            out.append({"id": f"expected-missing-{p['id']}-{today:%Y-%m}", "kind": "expected_payment_missing",
                        "severity": "warning", "label": p["label"], "month": f"{today:%Y-%m}",
                        "title": f"Expected monthly payment {p['label']} not seen by day {p['due_by_day']}",
                        "see": "tally_recurring"})
    return out


def check(con, bcon, today: date, p: Optional[str] = None) -> int:
    """Add any new events; returns how many. Writes the file only when something changed."""
    p = p or path()
    with _lock:
        d = read(p)
        cursor = d.get("cursor") if isinstance(d.get("cursor"), dict) else {}
        after = cursor.get("txn_id") if isinstance(cursor.get("txn_id"), int) else None
        new, top = _repayments(con, after)
        new += _missing(con, bcon, today)
        have = {e.get("id") for e in d["events"] if isinstance(e, dict)}
        stamp = _now().isoformat(timespec="seconds")
        fresh = [{**e, "at": stamp} for e in new if e["id"] not in have]
        cut = (_now() - timedelta(days=KEEP_DAYS)).isoformat(timespec="seconds")
        kept = [e for e in d["events"] if isinstance(e, dict) and str(e.get("at", "")) >= cut]
        changed = bool(fresh) or after != top or len(kept) != len(d["events"])
        if changed:
            _write(p, {"schema": 1, "updated_at": stamp, "cursor": {"txn_id": top},
                       "events": (kept + fresh)[-KEEP_MAX:]})
        return len(fresh)


def check_now() -> int:
    from . import assistant_tools as tools
    con, b = tools.ledger(), tools.bank_ro()
    try:
        return check(con, b, date.today())
    finally:
        con.close()
        if b is not None:
            b.close()


async def loop() -> None:
    await asyncio.sleep(60)  # let the server finish starting
    while True:
        try:
            await asyncio.to_thread(check_now)
        except Exception:
            log.exception("events check failed")
        await asyncio.sleep(EVERY)
