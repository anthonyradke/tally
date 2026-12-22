"""A read-only projection of Activity, schedules and bank balances. Planning writes
only user choices to one private setting. Nothing here runs the recurring generator.
"""
from __future__ import annotations

import hashlib
import json
import uuid
from collections import Counter, defaultdict
from contextlib import closing
from datetime import datetime, timedelta, timezone

from fastapi import APIRouter, HTTPException

from . import bank, db, recurring, recurring_detect as detect, service
from .api import Body, Con
from .engine import next_month
from .inputs import bad, day, ids, money, text, whole

router = APIRouter(prefix="/api/planning")
KEY = "internal:planning"
FREQUENCIES = ("once", "weekly", "biweekly", "monthly", "quarterly", "yearly")


def _digest(value):
    return hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()


def _stored(con):
    row = con.execute("SELECT value FROM settings WHERE key=?", (KEY,)).fetchone()
    return json.loads(row[0]) if row else {"pool": [], "reserve": 0, "payday": None, "rules": {}, "edits": {}}


def _dates(first, freq, anchor, start, end):
    d = first
    while d <= end:
        if d >= start:
            yield d.isoformat()
        if freq == "once":
            return
        for _ in range(3 if freq == "quarterly" else 1):
            d = recurring.step(d, "monthly" if freq == "quarterly" else freq, anchor)


def _base(source, name, account, destination, amount, due, freq="once", previous=None):
    return dict(source=source, name=name, account=account, destination=destination,
                amount=amount, date=due, freq=freq, previous=previous)


def _key(row):
    return row["account"], detect._key(row["name"])


def _schedule(st, saved, start, end, linked):
    """The slot identifies an occurrence even if its transaction has been moved.
    Rows already materialized by the scheduler take precedence over projections."""
    bills, suggestions, payments = {}, [], []
    templates = {r["id"]: r for r in st.con.execute("SELECT * FROM recurring WHERE active=1")}
    slots = set(map(tuple, st.con.execute("SELECT recurring_id,date FROM recurring_skips")))
    assigned = {r["id"]: r for r in st.con.execute(
        "SELECT id, recurring_id, coalesce(slot,date) slot FROM transactions WHERE recurring_id IS NOT NULL")}
    slots.update((r["recurring_id"], r["slot"]) for r in assigned.values())
    known = set()
    history = defaultdict(list)
    for t in st.txns:
        if t.date < st.start or t.date > end or t.amount <= 0:
            continue
        meta = assigned.get(t.id)
        if st.cat[t.category_id].type == "Money in":
            if t.date > st.today and t.to_id in st.acct and st.acct[t.to_id].kind == "cash":
                suggestions.append(dict(date=t.date.isoformat(), name=t.what, account=t.to_id))
            continue
        if not t.from_id:
            continue
        row = _base("Scheduled" if meta else "Activity", t.what or st.cat[t.category_id].name,
                    t.from_id, t.to_id, t.amount, t.date.isoformat())
        if t.date <= st.today and not meta:
            if t.date >= start - timedelta(days=31):
                payments.append(dict(id=t.id, name=row["name"], account=t.from_id, destination=t.to_id,
                                     amount=t.amount, date=row["date"]))
            if t.what.strip() and st.cat[t.category_id].type == "Spending":
                history[_key(row)].append(t)
            continue
        if t.date < start and not (meta and saved["edits"].get(
                f"schedule:{meta['recurring_id']}:{meta['slot']}", {}).get("date", "") >= start.isoformat()):
            continue
        if meta:
            rid = meta["recurring_id"]
            if rid in templates:
                row["freq"] = templates[rid]["freq"]
            ident = f"schedule:{rid}:{meta['slot']}"
            known.add(_key(row))
        else:
            ident = f"entry:{t.id}"
        bills[ident] = dict(row, entry=t.id, cleared=(t.id, t.from_id, t.amount) in linked)

    for rid, r in templates.items():
        name = r["what"] or r["label"]
        row = _base("Scheduled", name, r["from_account_id"], r["to_account_id"], r["amount"], "", r["freq"])
        known.add(_key(row))
        for due in _dates(day(r["next_date"]), r["freq"], r["anchor_day"], start, end):
            if (rid, due) in slots:
                continue
            if st.cat[r["category_id"]].type == "Money in":
                if due > st.today.isoformat() and row["destination"] in st.acct and st.acct[row["destination"]].kind == "cash":
                    suggestions.append(dict(date=due, name=name, account=row["destination"]))
            elif row["account"] and row["amount"] > 0:
                bills[f"schedule:{rid}:{due}"] = dict(row, date=due)

    for rule, row in saved["rules"].items():
        known.add(_key(row))
        first = day(row["date"])
        for due in _dates(first, row["freq"], first.day, first, end):
            ident = f"{rule}:{due}"
            if saved["edits"].get(ident, {}).get("date", due) >= start.isoformat():
                bills[ident] = dict(row, date=due, rule=rule)

    # Keep an edited prediction identifiable after its merchant posts again.
    for ident, edit in saved["edits"].items():
        if "prediction" in edit and day(edit.get("date", edit["prediction"]["date"])) >= start:
            bills[ident] = edit["prediction"].copy()
    existing = defaultdict(list)
    for ident, row in bills.items():
        existing[_key(row)].append(day(row["date"]))
        if changed := saved["edits"].get(ident, {}).get("date"):
            existing[_key(row)].append(day(changed))
    for key, group in history.items():
        if key in known:
            continue
        ts = group[-detect.LOOK:]
        fit = detect._fit(ts)
        if not fit:
            continue
        freq, _ = fit
        last = ts[-1]
        first = detect._next(last.date, freq)
        if not detect._status(first, freq, st.today):
            continue
        # Show the just-settled installment as well, including any price change.
        for due in _dates(last.date, freq, last.date.day, start, end):
            candidate = day(due)
            if any(abs((other - candidate).days) <= 3 for other in existing[key]):
                continue
            previous = ts[-2].amount if ts[-2].amount != last.amount else None
            row = _base("Expected", last.what, last.from_id, None, last.amount, due, freq, previous)
            if candidate == last.date:
                row["posted"] = last.id
            bills[f"estimate:{_digest(key)}:{due}"] = row
    return bills, sorted(suggestions, key=lambda s: s["date"]), payments


def _bank_data(st, feed):
    cash = []
    for acct in st.by_kind("cash"):
        rows = feed.execute("""
            SELECT a.available, a.balance_at, a.type, i.synced_at, i.error, i.institution,
                (SELECT count(*) FROM txns t WHERE t.account_id=a.id AND t.status='new' AND t.pending=0
                 AND (a.since IS NULL OR coalesce(t.authorized_date,t.date)>=a.since)) AS waiting
            FROM accounts a JOIN items i ON a.item_id=i.id WHERE a.tally_account_id=? AND a.skip=0
        """, (acct.id,)).fetchall()
        row = rows[0] if len(rows) == 1 else None
        item = dict(id=acct.id, name=acct.name, available=None, issue=None, waiting=0)
        if row is None or row["type"] != "depository":
            item["issue"] = "Connect one cash account to read its available balance."
        else:
            item.update({k: row[k] for k in ("available", "synced_at", "balance_at", "institution", "waiting")})
            if row["available"] is None:
                item["issue"] = "The bank did not report an available balance."
            elif row["error"] or not all(_fresh(row[k]) for k in ("balance_at", "synced_at")):
                item["issue"] = "Refresh this bank. Sync or balance data is missing or older than 24 hours."
        cash.append(item)
    linked, holds = set(), defaultdict(list)
    for r in feed.execute("""
        SELECT a.tally_account_id, t.txn_id, t.amount, t.raw, t.merchant, t.status, t.pending
        FROM txns t JOIN accounts a ON a.id=t.account_id
        WHERE a.tally_account_id IS NOT NULL AND a.skip=0 AND t.amount>0
          AND (t.status='linked' OR (t.status='new' AND (a.since IS NULL OR coalesce(t.authorized_date,t.date)>=a.since)))
    """):
        if r["status"] == "linked" and not r["pending"]:
            linked.add((r["txn_id"], r["tally_account_id"], r["amount"]))
        else:
            holds[r["tally_account_id"]].append(r)
    return cash, linked, holds


def _fresh(value):
    try:
        age = datetime.now(timezone.utc) - datetime.fromisoformat(value)
        return -timedelta(minutes=5) <= age <= timedelta(hours=24)
    except (TypeError, ValueError):
        return False


def _statements(st, bills, warnings, start, end):
    from .api_wallet import card_details

    for card in st.by_kind("card"):
        info = card_details(st.con, card.id)
        due, amount = info.get("due_date"), info.get("statement_cents")
        if info.get("paid") or amount == 0:
            continue
        if not due or amount is None or not start <= day(due) <= end:
            if not due or amount is None or day(due) < start:
                warnings.append(f"{card.name} · Check the statement date and remaining balance in Wallet.")
            continue
        account = info.get("payment_account_id")
        # A dated transfer to this card may cover all or part of the statement.
        # Include only the portion without a corresponding cash obligation.
        for item in bills.values():
            if (item["destination"] == card.id and (not account or item["account"] == account)
                    and st.today.isoformat() <= item["date"] <= due and not item.get("cleared")
                    and not item.get("skip") and not item.get("paid")):
                amount -= item["amount"]
        if amount > 0:
            bills[f"card:{card.id}:{due}"] = _base("Wallet", card.name, account, card.id, amount, due)


def _eligible(row, payment):
    return (row["account"] == payment["account"] and row["destination"] == payment["destination"]
            and abs((day(row["date"]) - day(payment["date"])).days) <= 31)


def _match(bills, payments, saved, holds):
    """Only pair a unique, exact merchant/account/amount in both directions.
    Explicit links take precedence. Partial payments reserve only the difference."""
    taken = set()
    activity = {p["id"]: p for p in payments}
    for ident, row in bills.items():
        edit = saved["edits"].get(ident, {})
        for k in ("date", "amount", "skip", "paid", "distinct", "confirmed"):
            if k in edit:
                row[k] = edit[k]
        row.update(id=ident, edited=bool(edit), links=[], candidates=[], issue=None)
        for pid in edit.get("links", []):
            if pid not in activity or pid in taken or not _eligible(row, activity[pid]):
                row["issue"] = "Linked activity changed. Check the payment."
            else:
                row["links"].append(pid)
                taken.add(pid)
    # The last historical installment is evidence, not an extra unpaid bill.
    # A user may already have allocated that payment to another occurrence.
    for ident, row in list(bills.items()):
        if pid := row.get("posted"):
            if pid in taken:
                del bills[ident]
            else:
                row["links"].append(pid)
                taken.add(pid)
    pool = defaultdict(list)
    for p in payments:
        if p["id"] not in taken:
            pool[p["account"]].append(p)
    for row in bills.values():
        if row.get("skip") or row.get("cleared") or row.get("distinct") or row["links"]:
            continue
        due = day(row["date"])
        lo, hi = (due - timedelta(days=3)).isoformat(), (due + timedelta(days=3)).isoformat()
        for p in pool[row["account"]]:
            if (lo <= p["date"] <= hi and row["destination"] == p["destination"]
                    and (_key(p) == _key(row) or row["destination"] is not None or row["amount"] == p["amount"])):
                row["candidates"].append(p["id"])
    counts = Counter(pid for r in bills.values() for pid in r["candidates"])
    for row in bills.values():
        options = row["candidates"]
        if options:
            p = activity[options[0]]
            if (len(options) == 1 and counts[p["id"]] == 1 and _key(p) == _key(row)
                    and row["amount"] == p["amount"] and row["source"] != "Wallet" and not row["issue"]):
                row["links"] = [p["id"]]
                taken.add(p["id"])
            elif len(options) > 1 or counts[p["id"]] > 1:
                row["issue"] = "Multiple possible matches. Choose the payment."
            elif p["amount"] != row["amount"]:
                row["issue"] = "Amount changed or part paid. Check Activity."
            else:
                row["issue"] = "Possible payment. Check Activity."
        amount = sum(activity[pid]["amount"] for pid in row["links"])
        settled = row.get("paid") or row.get("skip") or row.get("cleared") or amount >= row["amount"]
        row["remaining"] = 0 if settled else row["amount"] - amount
        if row["remaining"]:
            for hold in holds[row["account"]]:
                name = detect._key(hold["merchant"] or hold["raw"])
                if hold["amount"] == row["remaining"] or (name and detect._key(row["name"]) == name):
                    row["issue"] = "May already affect available cash. Review this bank transaction."
                    break
    # A manually planned bill can overlap an entry scheduled separately in
    # Activity. Keep both visible for review instead of adding both to cash.
    scheduled = defaultdict(list)
    for row in bills.values():
        if row["source"] in ("Activity", "Scheduled") and not row.get("skip"):
            scheduled[_key(row)].append(day(row["date"]))
    for row in bills.values():
        if (row.get("rule") and row["remaining"] and not row.get("distinct")
                and any(abs((day(row["date"]) - due).days) <= 3 for due in scheduled[_key(row)])):
            row["issue"] = "Also scheduled in Activity. Skip this reminder or keep it separate."
    return taken


def _budgets(st):
    first = st.today.replace(day=1)
    limits = dict(st.con.execute("SELECT category_id,amount FROM budgets WHERE month=?", (first.isoformat(),)))
    spent = Counter()
    for t in st.txns:
        if max(st.start, first) <= t.date <= st.today:
            spent[t.category_id] += t.amount
    categories = []
    for r in st.con.execute("SELECT * FROM categories WHERE type='Spending' AND active=1 ORDER BY sort,id"):
        cid = r["id"]
        amount = limits.get(cid, r["budget"])
        categories.append(dict(id=cid, name=r["name"], standard=r["budget"], override=limits.get(cid),
                               spent=spent[cid], amount=amount))
    limited = [c for c in categories if c["amount"] is not None]
    remaining = sum(c["amount"] - c["spent"] for c in limited) if limited else None
    return dict(categories=categories, budget=remaining, month=first.isoformat(),
                monthDays=(next_month(first) - st.today).days)


def _snapshot(con, saved):
    st = service.load(con)
    today = st.today
    start, end = today - timedelta(days=60), today + timedelta(days=366)
    with closing(bank.connect()) as feed:
        feed.execute("BEGIN")
        cash, linked, holds = _bank_data(st, feed)
    bills, suggestions, payments = _schedule(st, saved, start, end, linked)
    warnings = []
    for ident, row in bills.items():
        edit = saved["edits"].get(ident, {})
        row.update({k: edit[k] for k in ("date", "amount", "paid", "skip") if k in edit})
    _statements(st, bills, warnings, start, end)
    taken = _match(bills, payments, saved, holds)
    pool = set(saved["pool"])
    selected = [a for a in cash if a["id"] in pool]
    available = None
    if len(selected) != len(pool):
        warnings.append("A selected cash account is missing. Update the cash pool.")
    elif selected and not any(a["issue"] for a in selected):
        available = sum(a["available"] for a in selected)
    for a in selected:
        if a["issue"]:
            warnings.append(f"{a['name']} · {a['issue']}")
        if a["waiting"]:
            warnings.append(f"{a['name']} · {a['waiting']} unreviewed. Check Activity before spending.")
    days = (day(saved["payday"]) - today).days if saved["payday"] else 0
    if saved["payday"] and days <= 0:
        warnings.append("Payday has arrived. Confirm the next deposit date.")
    deductions = 0
    blocked = False
    for row in bills.values():
        row["included"] = False
        if not days > 0 or row["date"] >= saved["payday"] or not row["remaining"]:
            continue
        if row["account"] not in st.acct or row["account"] in st.hidden:
            warnings.append(f"{row['name']} · Check the payment account.")
            blocked = True
        elif row["account"] in pool and row["destination"] not in pool:
            if row["issue"]:
                blocked = True
                warnings.append(f"{row['name']} · {row['issue']}")
            else:
                row["included"] = True
                deductions += row["remaining"]
    left = available - saved["reserve"] - deductions if days > 0 and available is not None and not blocked else None
    result = dict(today=today.isoformat(), pool=saved["pool"], payday=saved["payday"], reserve=saved["reserve"],
                  start=start.isoformat(), end=end.isoformat(), cash=cash, suggestions=suggestions,
                  bills=sorted(bills.values(), key=lambda r: (r["date"], r["name"], r["id"])),
                  payments=payments, taken=sorted(taken), days=max(days, 0), warnings=list(dict.fromkeys(warnings)),
                  available=available, left=left, deductions=deductions, **_budgets(st))
    result["version"] = _digest([result, saved])
    return result


@router.get("")
def planning(con: Con):
    con.execute("BEGIN")
    return _snapshot(con, _stored(con))


def _date(value, plan):
    d = day(value).isoformat()
    if not plan["start"] <= d <= plan["end"]:
        bad("Choose a date within the planning calendar.")
    return d


def _amount(b):
    value = money(b.get("amount"))
    if value <= 0:
        bad("Enter an amount above zero.")
    return value


def _apply(b, saved, plan, con):
    action = b.get("action")
    if action == "forecast":
        payday = _date(b.get("payday"), plan)
        reserve = money(b.get("reserve"), "Reserve")
        pool = sorted(set(ids(b.get("pool"))))
        if payday <= plan["today"] or reserve < 0 or not pool or not set(pool) <= {a["id"] for a in plan["cash"]}:
            bad("Choose a future payday, cash accounts and a nonnegative reserve.")
        saved.update(payday=payday, reserve=reserve, pool=pool)
        return
    if action == "add":
        name = text(b.get("name"), "Bill name")
        account = whole(b.get("account"), "Account")
        freq = b.get("freq")
        if not name or freq not in FREQUENCIES or account not in {
                a.id for a in db.load_accounts(con) if a.kind in ("cash", "card")}:
            bad("Choose a bill name, account and frequency.")
        saved["rules"][uuid.uuid4().hex] = _base("Confirmed", name, account, None, _amount(b),
                                                _date(b.get("date"), plan), freq)
        return
    ident = text(b.get("id"), "Bill")
    row = next((r for r in plan["bills"] if r["id"] == ident), None)
    if not row:
        bad("Choose a current bill.")
    edits = saved["edits"]
    if action == "remove" and row.get("rule"):
        del saved["rules"][row["rule"]]
        saved["edits"] = {k: v for k, v in edits.items() if not k.startswith(row["rule"] + ":")}
        return
    if action == "reset":
        edits.pop(ident, None)
        return
    edit = edits.setdefault(ident, {})
    if row["source"] == "Expected" and "prediction" not in edit:
        edit["prediction"] = {k: row[k] for k in ("name", "account", "destination", "amount", "date", "source",
                                                   "freq", "previous")}
    if action == "adjust":
        new_date = _date(b.get("date"), plan)
        if row["links"] and new_date != row["date"]:
            bad("Unlink the payment before moving this bill.")
        edit.update(date=new_date, amount=_amount(b), confirmed=True)
    elif action in ("skip", "paid", "distinct"):
        for k in ("skip", "paid", "distinct", "links"):
            edit.pop(k, None)
        edit[action] = True
    elif action == "link":
        chosen = ids(b.get("ids"))
        allowed = {p["id"] for p in plan["payments"] if _eligible(row, p)}
        allowed -= set(plan["taken"]) - set(row["links"])
        if not chosen or len(chosen) != len(set(chosen)) or not set(chosen) <= allowed or row.get("cleared"):
            bad("Choose unused payments from this account within 31 days of the bill.")
        for k in ("skip", "paid", "distinct"):
            edit.pop(k, None)
        edit["links"] = chosen
    else:
        bad("Choose a planning action.")


@router.post("")
def change_plan(b: Body, con: Con):
    con.execute("BEGIN IMMEDIATE")
    saved = _stored(con)
    before = _snapshot(con, saved)
    if b.get("version") != before["version"]:
        raise HTTPException(409, "Planning inputs changed. Refresh before saving.")
    _apply(b, saved, before, con)
    db.set_setting(con, KEY, json.dumps(saved))
    result = _snapshot(con, saved)
    con.commit()
    return result
