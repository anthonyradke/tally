"""Transfer paths use explicit bank links. A posting can fall outside the ledger month."""
import json
from contextlib import closing
from datetime import date

from fastapi import APIRouter

from . import bank, db, plaid
from .api import Con
from .engine import month_end
from .entries import wire_row
from .inputs import month

router = APIRouter(prefix="/api/insights")


@router.get("/transfers")
def transfers(con: Con, ym: str):
    first = month(ym)
    today = date.today()
    enabled = plaid.enabled()
    paths = {}
    if first <= today:
        start = max(db.setting(con, "start_month"), first.isoformat())
        end = min(month_end(first), today).isoformat()
        for r in con.execute("""
            SELECT t.* FROM transactions t JOIN categories c ON c.id=t.category_id
            WHERE c.type='Transfer' AND t.date BETWEEN ? AND ?
            ORDER BY t.date DESC, t.id DESC
        """, (start, end)):
            paths[r["id"]] = {"entry": wire_row(r), "sent": [], "received": []}

    if enabled and paths:
        with closing(bank.connect()) as b:
            # Plaid signs outflows positive. Never substitute the authorization or ledger date.
            for row in b.execute("""
                SELECT t.txn_id, a.tally_account_id, t.date, t.amount
                FROM txns t JOIN accounts a ON a.id=t.account_id
                WHERE t.status='linked' AND t.pending=0 AND t.txn_id IN (SELECT value FROM json_each(?))
                ORDER BY t.date, t.id
            """, (json.dumps(list(paths)),)):
                path = paths[row["txn_id"]]
                entry, account, value = path["entry"], row["tally_account_id"], row["amount"]
                if account is None or not value or account != entry["from_id" if value > 0 else "to_id"]:
                    continue
                path["sent" if value > 0 else "received"].append({"date": row["date"], "amount": abs(value)})
    return {"bank_enabled": enabled, "items": list(paths.values())}
