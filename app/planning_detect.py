"""Evidence for planning suggestions. Only a recent run can reserve cash."""
from __future__ import annotations

import re
from collections import defaultdict

from . import recurring_detect as detect


def _kind(st, t):
    category = st.cat[t.category_id]
    label = detect._key(category.name)
    words = f"{label} {t.what.lower()}"
    if (category.type == "Loan" or (t.to_id in st.acct and st.acct[t.to_id].kind == "loan")
            or re.search(r"\b(loans?|mortgage|car payment|auto payment)\b", words)):
        return "loan"
    if re.search(r"\binsurance\b", words):
        return "insurance"
    if re.search(r"\b(subscriptions?|memberships?|streaming|hosting|monthly plan)\b", words):
        return "subscription"
    if label in ("services", "digital services", "online services", "software"):
        return "service"
    return None


def _monthly(a, b):
    return abs((detect._next(a.date, "monthly") - b.date).days) <= 3


def _mixed_monthly(ts, today):
    """Recover a fixed-price subscription among unrelated purchases. Require
    consecutive months, then accept one unambiguous price change on that day."""
    prices = defaultdict(list)
    for t in ts:
        prices[t.amount].append(t)
    best = []
    for group in prices.values():
        if len(group) < 3:
            continue
        i = len(group) - 1
        while i and _monthly(group[i - 1], group[i]):
            i -= 1
        run = group[i:]
        if len(run) < 3:
            continue
        anchor = run[0].date.day
        if any(abs(t.date.day - anchor) > 3 for t in run):
            continue
        changes = [t for t in ts if _monthly(run[-1], t)]
        if len(changes) == 1:
            run.append(changes[0])
        if not detect._status(detect._next(run[-1].date, "monthly"), "monthly", today):
            continue
        if not best or (len(run), run[-1].date) > (len(best), best[-1].date):
            best = run
    return best


def evidence(st, group):
    """Return the transactions supporting one forecast, its cadence and explanation."""
    ts = group[-detect.LOOK:]
    last = ts[-1]
    kind = _kind(st, last)
    fit = detect._fit(ts)
    if fit and not detect._status(detect._next(last.date, fit[0]), fit[0], st.today):
        fit = None
    # A clean suffix may cover only part of a longer monthly run.
    if len(ts) >= 4 and (not fit or (fit[0] == "monthly" and fit[1] < len(ts))):
        run = _mixed_monthly(ts, st.today)
        if run and (not fit or (len(run) > fit[1] and run[-1] == last)):
            return run, "monthly", f"{len(run)} monthly payments among other purchases"
    if fit:
        freq, count = fit
        return ts[-count:], freq, f"{count} {freq} payments"
    if kind in ("loan", "insurance") and len(ts) >= 2 and _monthly(ts[-2], last):
        if detect._status(detect._next(last.date, "monthly"), "monthly", st.today):
            return ts[-2:], "monthly", f"Two monthly {kind} payments"
    if kind and (st.today - last.date).days <= 35 and (len(ts) == 1 or (last.date - ts[-2].date).days > 60):
        return [last], "monthly", f"One recent {kind} payment. Check the frequency."
    return None
