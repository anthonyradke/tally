"""Manual card terms, month-end observations and the evidence behind Wallet balances."""
import json
import sqlite3
from contextlib import closing
from datetime import date

from fastapi import APIRouter, HTTPException

from . import bank, db, names, service
from .api import Body, Con
from .engine import month_end
from .inputs import bad, day, far, flag, money, month, whole

router = APIRouter(prefix="/api/wallet")


def card_details(con, account_id: int) -> dict:
    """One manual obligation per card. Missing, zero due and marked paid are distinct."""
    row = con.execute("SELECT value FROM settings WHERE key=?", (f"internal:wallet:{account_id}",)).fetchone()
    defaults = dict(limit_cents=None, statement_cents=None, due_date=None, payment_account_id=None, paid=False, version=0)
    return defaults | json.loads(row[0]) if row else defaults


@router.put("/cards/{aid}")
def save_card(aid: int, b: Body, con: Con):
    """Replace the manual record together. Neither credit nor a paid flag creates a ledger entry."""
    con.execute("BEGIN IMMEDIATE")
    if not con.execute("SELECT 1 FROM accounts WHERE id=? AND kind='card'", (aid,)).fetchone():
        raise HTTPException(404, "Choose a credit card.")
    version = whole(b.get("version"), "Version")
    if card_details(con, aid)["version"] != version:
        raise HTTPException(409, "Card details changed. Refresh and try again.")
    if not {"limit", "statement", "due_date", "payment_account_id", "paid"} <= b.keys():
        bad("Send the full card details, using null for unknown values.")
    limit = money(b["limit"], "Credit limit") if b["limit"] is not None else None
    amount = money(b["statement"], "Statement balance") if b["statement"] is not None else None
    due = day(b["due_date"], "Due date") if b["due_date"] is not None else None
    paid = bool(flag(b["paid"], "Paid"))
    payer = whole(b["payment_account_id"], "Payment account") if b["payment_account_id"] is not None else None
    if limit is not None and limit <= 0:
        bad("Credit limit must be positive.")
    if amount is not None and amount < 0:
        bad("Enter the amount still due or zero for no payment due.")
    if amount is None and (paid or due or payer is not None):
        bad("Enter the statement balance first.")
    if due and not date(1900, 1, 1) <= due <= far(date.today()):
        bad("Check the payment due date.")
    if payer is not None and not con.execute(
            "SELECT 1 FROM accounts WHERE id=? AND kind='cash' AND active=1", (payer,)).fetchone():
        bad("Choose an active cash account to pay from.")
    result = dict(limit_cents=limit, statement_cents=amount, due_date=due.isoformat() if due else None,
                  payment_account_id=payer, paid=paid, version=version + 1)
    db.set_setting(con, f"internal:wallet:{aid}", json.dumps(result))
    con.commit()
    return result


@router.put("/valuations/{aid}/{ym}")
def save_valuation(aid: int, ym: str, b: Body, con: Con):
    """Only completed month ends. A null balance removes an observation, zero confirms it."""
    m = month(ym)
    con.execute("BEGIN IMMEDIATE")
    st = service.load(con)
    a = st.acct.get(aid)
    if not a or a.kind not in ("investment", "loan"):
        raise HTTPException(404, "Choose an investment or loan.")
    if m < st.start or (a.opened and m < a.opened) or m > st.today or month_end(m) > st.today:
        bad("Choose a completed month when this account was open.")
    if "balance" not in b or "expected_cents" not in b:
        bad("Include the new and previous balance.")
    expected = whole(b["expected_cents"], "Previous balance") if b["expected_cents"] is not None else None
    if st.typed.get((aid, m)) != expected:
        raise HTTPException(409, "This month changed. Refresh and review its balance.")
    if b["balance"] is None:
        con.execute("DELETE FROM typed_balances WHERE account_id=? AND month=?", (aid, m.isoformat()))
    else:
        balance = money(b["balance"], "Balance")
        if a.kind == "loan" and balance < 0:
            bad("Enter the amount owed as a positive number or zero.")
        db.set_typed(con, aid, m, balance)
    con.commit()
    return {"ok": True}


def _bank_balances(b, st):
    """Project only the posted rows in Check-In, net of the original opening offsets."""
    result = {}
    comparisons = bank.reconciliation(b, st)
    outside = {r[0] for r in b.execute("""
        SELECT DISTINCT a.id FROM txns t JOIN accounts a ON t.account_id=a.id
        WHERE t.status='new' AND t.pending=0 AND a.tally_account_id IS NOT NULL
          AND (a.since IS NULL OR COALESCE(t.authorized_date,t.date)>=a.since)
          AND COALESCE(t.authorized_date,t.date) NOT BETWEEN ? AND ?
    """, (st.start.isoformat(), st.today.isoformat()))}
    for r in b.execute("SELECT a.*, i.error FROM accounts a JOIN items i ON a.item_id=i.id "
                       "WHERE a.tally_account_id IS NOT NULL"):
        aid = r["tally_account_id"]
        a = st.acct.get(aid)
        if not a or a.kind not in bank.kinds_for(r):
            continue
        check = comparisons[r["id"]]
        record = result[aid] = dict(id=r["id"], current=r["current"], available=r["available"],
                                    balance_at=r["balance_at"], failed=bool(r["error"]),
                                    ledger=check["ledger_balance"], reversals=check["reversals"])
        if a.kind not in bank.SYNCED_KINDS:
            continue
        sign = 1 if a.kind == "card" else -1
        record.update(pending=sign * check["pending_total"], count=check["unreviewed_count"],
                      total=sign * check["unreviewed_total"], included=check["opening_count"],
                      projected=None if r["id"] in outside else check["projected_balance"])
    return result


@router.get("")
def wallet(con: Con):
    with bank.settling:
        con.execute("BEGIN")
        st = service.load(con)
        try:
            b = names.bank_db()
            balances = {}
            if b is not None:
                with closing(b):
                    b.execute("BEGIN")
                    balances = _bank_balances(b, st)
        except (OSError, sqlite3.Error):
            balances = None
    observations = {a.id: {} for a in st.accounts if a.kind in ("investment", "loan")}
    for (aid, m), value in st.typed.items():
        if aid in observations and st.start <= m <= st.today:
            observations[aid][m.isoformat()] = value
    checks = {}
    for row in con.execute("SELECT account_id, date, actual, expected FROM reconciliations ORDER BY date DESC, id DESC"):
        checks.setdefault(row["account_id"], dict(row))
    return {"cards": {a.id: card_details(con, a.id) for a in st.accounts if a.kind == "card"},
            "valuations": observations, "opened": {a.id: a.opened for a in st.accounts if a.opened},
            "banks": balances, "checks": checks}
