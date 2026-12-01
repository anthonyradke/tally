"""What stands out lately, for the connector (docs/connector-api.md): charges much larger than their category usually
sees, and categories running ahead of their usual month. Reads a State (service.load) only, posted rows only, and
gives the numbers behind each finding so they can be checked.

Large charge: in the last `days` days, at least $50, at least 3x the category's median charge over the year before
the window, and above that year's 90th percentile, with at least 5 charges to compare with.
Running ahead: this month so far against the median of what the previous months (up to 6, at least 3) had spent
by the same day of the month, 25% and $50 or more over it. The same-day comparison is the app's own (lib/typical.ts):
rent on the 1st doesn't read as "+650%"."""
from __future__ import annotations
from datetime import date, timedelta
from statistics import median

from .engine import month_end, month_of

MIN_CHARGE = 5000  # cents
TIMES = 3
MIN_BASE = 5
PACE_MONTHS = 6
PACE_MIN_MONTHS = 3
PACE_RATIO = 1.25
PACE_MIN_GAP = 5000
LIMIT = 20


def _p90(xs: list[int]) -> int:
    s = sorted(xs)
    return s[min(len(s) - 1, int(round(0.9 * (len(s) - 1))))]


def _spending(st):
    return [t for t in st.txns if t.date <= st.today and t.category_id in st.cat
            and st.cat[t.category_id].type == "Spending"]


def large(st, days: int) -> list[dict]:
    start = st.today - timedelta(days=days - 1)
    since = start - timedelta(days=365)
    spend = _spending(st)
    base: dict[int, list[int]] = {}
    for t in spend:
        if since <= t.date < start and t.amount > 0:
            base.setdefault(t.category_id, []).append(t.amount)
    out = []
    for t in spend:
        if t.date < start or t.amount < MIN_CHARGE:
            continue
        b = base.get(t.category_id, [])
        if len(b) < MIN_BASE:
            continue
        med, p90 = int(median(b)), _p90(b)
        if t.amount >= TIMES * med and t.amount > p90:
            out.append({"txn": t, "category_median": med, "category_p90": p90, "compared_with": len(b),
                        "times_median": round(t.amount / med, 1) if med else None})
    return sorted(out, key=lambda x: -x["txn"].amount)[:LIMIT]


def _months_before(m: date, n: int, first: date) -> list[date]:
    out = []
    while len(out) < n:
        m = month_of(m - timedelta(days=1))
        if m < first:
            break
        out.append(m)
    return out


def ahead(st) -> list[dict]:
    m = month_of(st.today)
    day = st.today.day
    prior = _months_before(m, PACE_MONTHS, month_of(st.start))
    if len(prior) < PACE_MIN_MONTHS:
        return []
    by: dict[tuple[int, date], list] = {}
    for t in _spending(st):
        by.setdefault((t.category_id, month_of(t.date)), []).append(t)
    out = []
    for c in st.categories:
        if c.type != "Spending":
            continue
        so_far = sum(t.amount for t in by.get((c.id, m), ()) if t.date.day <= day)
        same_day = [sum(t.amount for t in by.get((c.id, p), ()) if t.date.day <= min(day, month_end(p).day))
                    for p in prior]
        full = [sum(t.amount for t in by.get((c.id, p), ())) for p in prior]
        usual = int(median(same_day))
        if so_far - usual >= PACE_MIN_GAP and so_far > usual * PACE_RATIO:
            out.append({"category": c.name, "spent_so_far": so_far, "usual_by_today": usual,
                        "usual_month": int(median(full)), "ahead_by": so_far - usual,
                        "months_compared": len(prior), "through": st.today})
    return sorted(out, key=lambda x: -x["ahead_by"])[:LIMIT]
