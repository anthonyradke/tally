"""Expected monthly payments (docs/connector-api.md): payments the owner makes by hand each month that should show up
at the bank by a given day, such as a monthly transfer to a relative for a shared bill. The list lives in the
ledger's `settings` table under `expected_payments`, on the server only: the app's settings route doesn't accept
that key, the connector only reads it, and it is set with this module's command, never from the repo:

    uv run python -m app.expected_payments list
    uv run python -m app.expected_payments add --label "Phone bill" --match "<text in the bank line>" --due-day 10
    uv run python -m app.expected_payments remove --label "Phone bill"

`match` is a piece of the bank's text (or the entry's name) that only that payment carries, matched without regard
to case. A payment counts as seen this month when money went out on a row or entry carrying it, dated this month."""
from __future__ import annotations
import argparse
import json
import os
import re
import sys
from datetime import date
from typing import Optional

KEY = "expected_payments"
_LABEL = re.compile(r"^[^\x00-\x1f\x7f]{1,40}$")
_MATCH = re.compile(r"^[^\x00-\x1f\x7f]{3,60}$")


def slug(label: str) -> str:
    return re.sub(r"[^a-z0-9]+", "-", label.lower()).strip("-")[:40] or "payment"


def _valid(x) -> Optional[dict]:
    if not isinstance(x, dict):
        return None
    label, match, day = x.get("label"), x.get("match"), x.get("due_day")
    if not (isinstance(label, str) and _LABEL.match(label.strip()) and isinstance(match, str)
            and _MATCH.match(match.strip()) and isinstance(day, int) and not isinstance(day, bool) and 1 <= day <= 28):
        return None
    return {"label": label.strip(), "match": match.strip(), "due_day": day}


def load(con) -> list[dict]:
    """The configured payments; anything malformed in the setting is skipped."""
    r = con.execute("SELECT value FROM settings WHERE key=?", (KEY,)).fetchone()
    try:
        raw = json.loads(r[0]) if r and r[0] else []
    except ValueError:
        return []
    return [p for p in (_valid(x) for x in raw if isinstance(raw, list)) if p]


def save(con, items: list[dict]) -> None:
    con.execute("INSERT OR REPLACE INTO settings(key, value) VALUES(?, ?)", (KEY, json.dumps(items)))
    con.commit()


def _seen(con, bcon, p: dict, start: date, today: date) -> Optional[date]:
    """The first date this month that money went out carrying the payment's text: a bank row (any status, pending
    included) or a ledger entry."""
    needle = p["match"].lower()
    days = []
    if bcon is not None:
        for r in bcon.execute("SELECT date, authorized_date, raw, merchant, counterparty FROM txns WHERE amount > 0 "
                              "AND COALESCE(authorized_date, date) BETWEEN ? AND ?", (start.isoformat(), today.isoformat())):
            if needle in " ".join(x or "" for x in (r["raw"], r["merchant"], r["counterparty"])).lower():
                days.append(r["authorized_date"] or r["date"])
    for r in con.execute("SELECT date, what FROM transactions WHERE amount > 0 AND date BETWEEN ? AND ?",
                         (start.isoformat(), today.isoformat())):
        if needle in (r["what"] or "").lower():
            days.append(r["date"])
    return date.fromisoformat(min(days)) if days else None


def status(con, bcon, today: date) -> list[dict]:
    """Each payment this month: `paid` (with the day it was seen), `due` (not seen, due day still ahead or today) or
    `late` (not seen after its due day)."""
    start = today.replace(day=1)
    out = []
    for p in load(con):
        seen = _seen(con, bcon, p, start, today)
        state = "paid" if seen else "due" if today.day <= p["due_day"] else "late"
        out.append({"label": p["label"], "id": slug(p["label"]), "due_by_day": p["due_day"], "status": state,
                    "seen_on": seen, "month": start})
    return out


def main(argv: Optional[list[str]] = None) -> int:
    ap = argparse.ArgumentParser(prog="python -m app.expected_payments", description=__doc__.split("\n\n")[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("list")
    add = sub.add_parser("add")
    add.add_argument("--label", required=True)
    add.add_argument("--match", required=True)
    add.add_argument("--due-day", type=int, required=True)
    rm = sub.add_parser("remove")
    rm.add_argument("--label", required=True)
    a = ap.parse_args(argv)
    from . import db
    con = db.connect(os.environ.get("TALLY_DB", "data/tally.db"))
    try:
        items = load(con)
        if a.cmd == "add":
            p = _valid({"label": a.label, "match": a.match, "due_day": a.due_day})
            if p is None:
                print("label 1-40 characters, match 3-60, due day 1-28", file=sys.stderr)
                return 2
            items = [x for x in items if slug(x["label"]) != slug(p["label"])] + [p]
            save(con, items)
        elif a.cmd == "remove":
            kept = [x for x in items if slug(x["label"]) != slug(a.label)]
            if len(kept) == len(items):
                print("no payment with that label", file=sys.stderr)
                return 1
            save(con, items := kept)
        for x in items:  # the match text stays off the screen: it often holds a person's name
            print(f"{x['label']}: due by day {x['due_day']} (match: {len(x['match'])} characters)")
        return 0
    finally:
        con.close()


if __name__ == "__main__":
    raise SystemExit(main())
