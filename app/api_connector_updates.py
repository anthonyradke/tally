"""/api/connector/* general updates (docs/connector-api.md): recurring charges, renewals, price changes, what stands
out lately and how the bank connections are doing. Read only: every route reads through read-only connections
(assistant_tools.ro; the request limit's timestamp is the only write), and the connector's own login applies
(connector_auth, by path)."""
from __future__ import annotations
from typing import Annotated
from fastapi import APIRouter, Depends, Query

from . import assistant_tools as tools, bank_status, expected_payments as expected, notable as spot, owes, plaid
from . import recurring_detect as rd, service
from .connector_input import metered
from .connector_read import cap, usd

router = APIRouter(prefix="/api/connector", dependencies=[Depends(metered)])


def _ledger(fn):
    con = tools.ledger()
    try:
        return fn(con, service.load(con))
    finally:
        con.close()


def _series(st, s: rd.Series) -> dict:
    c = st.cat.get(s.category_id)
    a = st.acct.get(s.account_id)
    return {"untrusted_name": cap(s.name), "category": c.name if c else None, "account": a.name if a else None,
            "cadence": s.cadence, "source": s.source, "status": s.status, "usual_amount": usd(s.usual),
            "last_amount": usd(s.amounts[-1]), "last_date": s.dates[-1].isoformat() if s.dates else None,
            "next_expected": s.next.isoformat(), "times_seen": len(s.dates)}


def _expected(con, st) -> list[dict]:
    """Expected monthly payments (expected_payments.py) this month. The match text never leaves the server."""
    b = tools.bank_ro() if plaid.enabled() else None
    try:
        return [{"label": p["label"], "due_by_day": p["due_by_day"], "month": p["month"].strftime("%Y-%m"),
                 "status": p["status"], "seen_on": p["seen_on"].isoformat() if p["seen_on"] else None}
                for p in expected.status(con, b, st.today)]
    finally:
        if b is not None:
            b.close()


@router.get("/recurring")
def recurring():
    def run(con, st):
        items = [_series(st, s) for s in rd.everything(con, st)]
        return {"as_of": st.today.isoformat(), "count": len(items), "recurring": items,
                "expected_monthly": _expected(con, st)}
    return _ledger(run)


def _move(st, acct_id: int, t) -> dict:
    lent = t.to_id == acct_id
    other = t.from_id if lent else t.to_id
    return {"date": t.date.isoformat(), "kind": "lent" if lent else "repaid", "amount": usd(abs(t.amount)),
            "untrusted_name": cap(t.what), "other_account": st.acct[other].name if other in st.acct else None}


@router.get("/owed")
def owed():
    """What each owes-me account holds (owes.py): the engine's balance, and recent lending and repayments."""
    def run(con, st):
        rows = owes.summary(st)
        out = [{"account": x["account"].name, "owed": usd(x["balance"]), "hidden": x["hidden"],
                "last_lent": x["last_lent"].isoformat() if x["last_lent"] else None,
                "last_repaid": x["last_repaid"].isoformat() if x["last_repaid"] else None,
                "recent": [_move(st, x["account"].id, t) for t in x["recent"]]} for x in rows]
        return {"as_of": st.today.isoformat(), "total_owed": usd(sum(max(0, x["balance"]) for x in rows)),
                "accounts": out}
    return _ledger(run)


@router.get("/renewals")
def renewals(days: Annotated[int, Query(ge=1, le=60)] = 30):
    def run(con, st):
        items = [_series(st, s) for s in rd.renewals(con, st, days)]
        return {"as_of": st.today.isoformat(), "days": days, "count": len(items), "renewals": items}
    return _ledger(run)


@router.get("/price-changes")
def price_changes():
    def run(con, st):
        items = [{**_series(st, x["series"]), "old_amount": usd(x["old"]), "new_amount": usd(x["new"]),
                  "change": usd(x["new"] - x["old"]), "change_pct": round((x["new"] - x["old"]) * 100 / x["old"], 1),
                  "since": x["since"].isoformat(), "charges_at_new_price": x["charges_at_new_price"]}
                 for x in rd.price_changes(st)]
        return {"as_of": st.today.isoformat(), "count": len(items), "price_changes": items}
    return _ledger(run)


@router.get("/notable")
def notable(days: Annotated[int, Query(ge=1, le=90)] = 14):
    def run(con, st):
        big = []
        for x in spot.large(st, days):
            t = x["txn"]
            a = st.acct.get(t.from_id)
            big.append({"entry_id": t.id, "date": t.date.isoformat(), "untrusted_name": cap(t.what),
                        "category": st.cat[t.category_id].name, "account": a.name if a else None,
                        "amount": usd(t.amount), "category_median": usd(x["category_median"]),
                        "category_p90": usd(x["category_p90"]), "times_median": x["times_median"],
                        "compared_with_charges": x["compared_with"]})
        pace = [{"category": x["category"], "spent_so_far": usd(x["spent_so_far"]),
                 "usual_by_today": usd(x["usual_by_today"]), "usual_month": usd(x["usual_month"]),
                 "ahead_by": usd(x["ahead_by"]), "months_compared": x["months_compared"],
                 "through": x["through"].isoformat()} for x in spot.ahead(st)]
        return {"as_of": st.today.isoformat(), "days": days, "large_charges": big, "running_ahead": pace}
    return _ledger(run)


@router.get("/sync-status")
def sync_status():
    if not plaid.enabled():
        return {"bank_sync": False, "banks": [], "needs_relink": 0, "with_errors": 0, "waiting_in_checkin": 0,
                "new_accounts": []}
    b = tools.bank_ro()
    if b is None:
        return {"bank_sync": True, "banks": [], "needs_relink": 0, "with_errors": 0, "waiting_in_checkin": 0,
                "new_accounts": []}
    try:
        return _ledger(lambda con, st: bank_status.status(b, st))
    finally:
        b.close()
