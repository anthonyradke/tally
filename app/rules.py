"""Owner-authored merchant instructions. Amount bounds are inclusive, in cents, on either side of a payment."""
from datetime import datetime, timezone

from fastapi import HTTPException

from . import bank_names
from .inputs import bad, flag, opt_text, text, whole


def _scope(rule, accounts, amount):
    return ((rule["account_id"] is None or rule["account_id"] in accounts)
            and (rule["min_cents"] is None or rule["min_cents"] <= abs(amount))
            and (rule["max_cents"] is None or abs(amount) <= rule["max_cents"]))


def _merchant(rule, row):
    pattern = rule["pattern"].casefold()
    if rule["match_type"] == "key":
        # Older clients spell the description key r: rather than d:.
        if pattern.startswith("r:"):
            pattern = "d:" + pattern[2:]
        return any(pattern in (k.casefold(), k[2:].casefold()) for k in bank_names.keys(row))
    return any(pattern in value.casefold() for value in
               (row["merchant"] or "", bank_names.clean(row["merchant"]), row["raw"] or ""))


def match_bank_row(rule, row, acct_id, amount_cents) -> bool:
    return _scope(rule, (acct_id,), amount_cents) and _merchant(rule, row)


def match_txn(rule, txn, bank_rows) -> bool:
    if not _scope(rule, (txn.from_id, txn.to_id), txn.amount):
        return False
    if rule["match_type"] == "contains" and rule["pattern"].casefold() in txn.what.casefold():
        return True
    return any(_merchant(rule, row) for row in bank_rows)


def best_rule(con, row, acct_id, amount_cents):
    return next((r for r in con.execute("SELECT * FROM merchant_rules WHERE enabled=1 ORDER BY priority,id")
                 if match_bank_row(r, row, acct_id, amount_cents)), None)


def get(con, rid):
    row = con.execute("SELECT * FROM merchant_rules WHERE id=?", (rid,)).fetchone()
    if row is None:
        raise HTTPException(404, {"errors": ["Rule no longer exists."]})
    return dict(row)


def save(con, raw, rid=None, *, create_only=False):
    """Caller holds a write transaction so simultaneous upserts see the same identity."""
    data = {**(get(con, rid) if rid is not None else {}), **raw}
    kind, pattern = data.get("match_type"), text(data.get("pattern"), "Pattern", 500)
    if kind not in ("key", "contains") or not pattern:
        bad("Choose a merchant key or text to match.")
    fields = {"match_type": kind, "pattern": pattern, "what": opt_text(data.get("what"), "Display name")}
    for key, table in (("account_id", "accounts"), ("category_id", "categories")):
        fields[key] = v = whole(data[key], key) if data.get(key) is not None else None
        if v is not None and not con.execute(f"SELECT 1 FROM {table} WHERE id=? AND active=1", (v,)).fetchone():
            bad(f"Unknown {key.split('_')[0]}.")
    if not fields["what"] and fields["category_id"] is None:
        bad("Set a display name or category.")
    for key in ("min_cents", "max_cents"):
        fields[key] = v = whole(data[key], key) if data.get(key) is not None else None
        if v is not None and v < 0:
            bad("Amounts must be positive or zero.")
    if fields["max_cents"] is not None and fields["max_cents"] < (fields["min_cents"] or 0):
        bad("Maximum must be at least the minimum.")
    scope = ("match_type", "account_id", "min_cents", "max_cents")
    existing = next((r for r in con.execute("SELECT * FROM merchant_rules")
                     if all(r[k] == fields[k] for k in scope) and r["pattern"].lower() == pattern.lower()), None)
    if existing:
        if create_only or (rid is not None and existing["id"] != rid):
            raise HTTPException(409, {"errors": ["Another rule already uses this pattern and scope."]})
        rid = existing["id"]
    fields["priority"] = whole(data.get("priority", existing["priority"] if existing else 100), "Priority")
    for key in ("auto_file", "enabled"):
        fields[key] = flag(data.get(key, existing[key] if existing else True), key)
    fields["updated_at"] = datetime.now(timezone.utc).isoformat()
    if rid is None:
        fields["created_at"] = fields["updated_at"]
        rid = con.execute(f"INSERT INTO merchant_rules({','.join(fields)}) VALUES({','.join('?' * len(fields))})",
                          tuple(fields.values())).lastrowid
    else:
        con.execute("UPDATE merchant_rules SET " + ",".join(k + "=?" for k in fields) + " WHERE id=?",
                    (*fields.values(), rid))
    return get(con, rid)


def snapshot(con) -> dict[int, dict]:
    """Capture before save(), inside the caller's write transaction."""
    return {r["id"]: dict(r) for r in con.execute("SELECT * FROM merchant_rules")}


def change(con, prior, rid):
    """The one rule created or replaced by a remembered decision."""
    if rid is None:
        return None
    return {"before": prior.get(rid), "after": get(con, rid)}


def restore(con, change):
    """Undo only a rule that is still exactly as this operation left it."""
    if not change:
        return
    before, after = change["before"], change["after"]
    rid = after["id"]
    current = con.execute("SELECT * FROM merchant_rules WHERE id=?", (rid,)).fetchone()
    if current is None or dict(current) != after:
        raise HTTPException(409, {"errors": ["The saved rule changed. Review it before undoing."]})
    if before is None:
        con.execute("DELETE FROM merchant_rules WHERE id=?", (rid,))
    else:
        cols = [k for k in current.keys() if k != "id"]
        con.execute("UPDATE merchant_rules SET " + ",".join(k + "=?" for k in cols) + " WHERE id=?",
                    (*[before[k] for k in cols], rid))
