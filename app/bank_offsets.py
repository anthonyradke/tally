"""Opening balances include only the posted rows present when a new account was initialized.

Keep the bank's original signed amounts. A later correction or a new sync should still change
the balance. The ledger owns both the offset and its Undo, so all three writes commit together.
"""
import hashlib
import json

from . import db


def key(account, row):
    token = hashlib.sha256(row["plaid_id"].encode()).hexdigest()
    return f"bank_open:{account}:{token}"


def capture(b, con, account, bank_id, today):
    rows = b.execute("SELECT plaid_id, amount FROM txns WHERE account_id=? AND pending=0 AND status='new' "
                     "AND COALESCE(authorized_date,date)<=?", (bank_id, today.isoformat()))
    con.executemany("INSERT OR IGNORE INTO settings(key,value) VALUES(?,?)",
                    ((key(account, r), str(r["amount"])) for r in rows))


def openings(con):
    return {r[0]: int(r[1]) for r in con.execute("SELECT key,value FROM settings WHERE key GLOB 'bank_open:*'")}


def apply(con, acct, row, tid):
    mark = key(acct.id, row)
    original = con.execute("SELECT value FROM settings WHERE key=?", (mark,)).fetchone()
    if original is None:
        return
    delta = int(original[0]) * (1 if acct.kind == "cash" else -1)
    saved = f"bank_offset:{tid}:{acct.id}"
    if con.execute("INSERT OR IGNORE INTO settings VALUES(?,?)",
                   (saved, json.dumps([mark, original[0], delta]))).rowcount:
        con.execute("UPDATE accounts SET start_balance=start_balance+? WHERE id=?", (delta, acct.id))
        con.execute("DELETE FROM settings WHERE key=?", (mark,))


def _toggle(con, ids, restore):
    active, removed = "bank_offset", "bank_undone"
    source, target = (removed, active) if restore else (active, removed)
    for tid in ids:
        records = con.execute("SELECT key,value FROM settings WHERE key GLOB ?", (f"{source}:{tid}:*",)).fetchall()
        for name, data in records:
            mark, amount, delta = json.loads(data)
            aid = int(name.split(":")[-1])
            if restore:
                if not con.execute("DELETE FROM settings WHERE key=?", (mark,)).rowcount:
                    from .inputs import bad
                    bad("That bank row has already been filed again.")
            else:
                db.set_setting(con, mark, amount)
            con.execute("UPDATE accounts SET start_balance=start_balance+? WHERE id=?",
                        (delta if restore else -delta, aid))
            con.execute("UPDATE settings SET key=? WHERE key=?", (f"{target}:{tid}:{aid}", name))


def undo_offsets(con, ids):
    _toggle(con, ids, False)


def restore_offsets(con, ids):
    _toggle(con, ids, True)
