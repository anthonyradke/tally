"""Recurring charges found in the ledger's history, for the connector (docs/connector-api.md): subscriptions and bills
that come at a steady pace, when the next one is due, and which changed price. Reads a State (service.load) only;
nothing is stored. The app's own recurring templates (recurring.py) are listed too, as `scheduled`.

A merchant is its entries' name (any case, spacing ignored), in Spending categories, posted rows only. A series is the
newest run of charges whose gaps all fit one cadence; weekly and biweekly ones must also cost about the same each
time, so a weekly grocery run isn't a subscription. A series is `late` once its next date has passed, and left out
once it's well past (cancelled)."""
from __future__ import annotations
from dataclasses import dataclass
from datetime import date, timedelta
from statistics import median
from typing import Optional

from .recurring import step

# cadence, nominal days, tolerance in days, charges needed
CADENCES = (("weekly", 7.0, 2, 4), ("biweekly", 14.0, 3, 3), ("monthly", 30.44, 4, 3), ("quarterly", 91.3, 10, 3),
            ("yearly", 365.25, 20, 2))
LOOK = 13  # newest charges looked at per merchant
STEADY = {"weekly": 0.10, "biweekly": 0.10}  # how far a short cadence's amounts may stray from their median


@dataclass
class Series:
    name: str
    category_id: int
    account_id: Optional[int]
    cadence: str
    dates: list[date]
    amounts: list[int]  # cents, oldest first
    next: date
    status: str  # active, late
    source: str = "history"  # or "scheduled" (a recurring template)

    @property
    def usual(self) -> int:
        return int(median(self.amounts[-3:]))


def _key(name: str) -> str:
    return " ".join((name or "").lower().split())


def _next(last: date, cadence: str) -> date:
    if cadence == "quarterly":
        d = last
        for _ in range(3):
            d = step(d, "monthly", last.day)
        return d
    return step(last, cadence, last.day if cadence in ("monthly", "yearly") else None)


def _status(nxt: date, cadence: str, today: date) -> Optional[str]:
    _, nominal, tol, _ = next(c for c in CADENCES if c[0] == cadence)
    if today <= nxt:
        return "active"
    return "late" if (today - nxt).days <= min(tol + nominal / 2, 45) else None


def _fit(ts: list) -> Optional[tuple[str, int]]:
    """The cadence the newest run of charges keeps, and how many charges are in that run."""
    gaps = [(b.date - a.date).days for a, b in zip(ts, ts[1:], strict=False)]
    best = None
    for name, nominal, tol, need in CADENCES:
        run = 0
        for g in reversed(gaps):
            if abs(g - nominal) > tol:
                break
            run += 1
        n = run + 1
        if n < need:
            continue
        if name in STEADY:
            amts = [t.amount for t in ts[-n:]]
            mid = median(amts)
            if any(abs(a - mid) > STEADY[name] * mid for a in amts):
                continue
        if best is None or n > best[1]:
            best = (name, n)
    return best


def series(st) -> list[Series]:
    groups: dict[str, list] = {}
    for t in st.txns:
        c = st.cat.get(t.category_id)
        if c is None or c.type != "Spending" or t.date > st.today or t.amount <= 0:
            continue
        groups.setdefault(_key(t.what), []).append(t)
    out = []
    for ts in groups.values():
        ts = sorted(ts, key=lambda t: (t.date, t.id))[-LOOK:]
        fit = _fit(ts) if len(ts) >= 2 else None
        if fit is None:
            continue
        cadence, n = fit
        run = ts[-n:]
        last = run[-1]
        nxt = _next(last.date, cadence)
        status = _status(nxt, cadence, st.today)
        if status is None:
            continue
        out.append(Series(last.what, last.category_id, last.from_id, cadence, [t.date for t in run],
                          [t.amount for t in run], nxt, status))
    return sorted(out, key=lambda s: (s.next, s.name.lower()))


def scheduled(con, st) -> list[Series]:
    """The app's own active recurring templates in Spending categories."""
    out = []
    for r in con.execute("SELECT * FROM recurring WHERE active=1 ORDER BY next_date, id"):
        c = st.cat.get(r["category_id"])
        if c is None or c.type != "Spending":
            continue
        posted = [date.fromisoformat(x[0]) for x in con.execute(
            "SELECT date FROM transactions WHERE recurring_id=? AND date<=? ORDER BY date", (r["id"], st.today.isoformat()))]
        nxt = date.fromisoformat(r["next_date"])
        ahead = con.execute("SELECT MIN(date) FROM transactions WHERE recurring_id=? AND date>?",
                            (r["id"], st.today.isoformat())).fetchone()[0]
        if ahead:
            nxt = min(nxt, date.fromisoformat(ahead))
        out.append(Series(r["what"] or r["label"], r["category_id"], r["from_account_id"], r["freq"], posted,
                          [r["amount"]], nxt, "active", "scheduled"))
    return out


def everything(con, st) -> list[Series]:
    """Scheduled templates first; a detected series with the same name as one is left out."""
    sch = scheduled(con, st)
    names = {_key(s.name) for s in sch}
    return sorted(sch + [s for s in series(st) if _key(s.name) not in names], key=lambda s: (s.next, s.name.lower()))


def renewals(con, st, days: int) -> list[Series]:
    end = st.today + timedelta(days=days)
    return [s for s in everything(con, st) if s.next <= end]


def price_changes(st) -> list[dict]:
    """Series whose newest charges cost something other than the steady amount before them. The new price must be
    recent (its run is at most 3 charges long) and the old one steady (2 or more charges within 2% of each other)."""
    out = []
    for s in series(st):
        a = s.amounts
        new = a[-1]
        k = len(a)
        while k > 0 and abs(a[k - 1] - new) <= max(1, new // 100):
            k -= 1
        run, prior = a[k:], a[max(0, k - 3):k]
        if len(run) > 3 or len(prior) < 2:
            continue
        old = int(median(prior))
        if max(prior) - min(prior) > max(5, old * 2 // 100):
            continue
        if abs(new - old) < max(25, old * 2 // 100):
            continue
        out.append({"series": s, "old": old, "new": new, "since": s.dates[k], "charges_at_new_price": len(run)})
    return out
