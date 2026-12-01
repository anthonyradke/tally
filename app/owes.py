"""Money owed to the owner (docs/connector-api.md, "Money owed"). The ledger records lending with ordinary
accounts and entries, so the engine needs nothing new: an account named "<Who> (owes me)" (any kind that keeps a
balance from its entries, cash on the live ledger) holds what that person owes. Lending is a transfer into it from
the account the money left; a repayment is a transfer out of it back to one of yours. Both use the category the
ledger already uses for them (Lent / Paid Back on the live ledger), found from the entries, never assumed by name."""
from __future__ import annotations
from collections import Counter
from datetime import timedelta
from typing import Optional

from .bank_unclear import rail

MARK = "owes me"
PERSON_RAILS = {"Zelle", "Venmo", "Cash App", "PayPal"}
RECENT_DAYS = 180
RECENT_MAX = 10


def accounts(st, include_hidden: bool = False) -> list:
    """The ledger's owes-me accounts, in the ledger's order."""
    return [a for a in st.accounts if MARK in a.name.lower() and a.kind != "loan"
            and (include_hidden or a.id not in st.hidden)]


def find(st, ref) -> Optional[object]:
    """A visible owes-me account by id or exact name (any case)."""
    mine = accounts(st)
    if isinstance(ref, int) and not isinstance(ref, bool):
        hit = [a for a in mine if a.id == ref]
    elif isinstance(ref, str):
        want = " ".join(ref.split()).lower()
        hit = [a for a in mine if a.name.lower() == want]
    else:
        hit = []
    return hit[0] if len(hit) == 1 else None


def person_to_person(r) -> bool:
    """A bank row that looks like money sent to or from a person (Zelle, Venmo, Cash App, PayPal with no merchant)."""
    return rail(r) in PERSON_RAILS


def lend_category(st, acct_id: int) -> Optional[int]:
    """The category the ledger uses for lending into this account, else the one it uses for any owes-me account."""
    owes = {a.id for a in accounts(st, include_hidden=True)}
    for scope in ({acct_id}, owes):
        c = Counter(t.category_id for t in st.txns if t.to_id in scope and t.from_id not in owes
                    and t.category_id in st.cat and st.cat[t.category_id].type == "Transfer")
        if c:
            return c.most_common(1)[0][0]
    return None


def lend_name(st, acct_id: int, cat_id: int) -> str:
    """What the ledger usually calls lending into this account, else the category's name."""
    c = Counter(t.what for t in st.txns if t.to_id == acct_id and t.category_id == cat_id and t.what.strip())
    return c.most_common(1)[0][0] if c else st.cat[cat_id].name


def summary(st) -> list[dict]:
    """Per owes-me account: what's owed now (the engine's balance) and the latest lending and repayments."""
    since = st.today - timedelta(days=RECENT_DAYS)
    now = st.current.balances
    out = []
    for a in accounts(st, include_hidden=True):
        rows = sorted((t for t in st.txns if a.id in (t.from_id, t.to_id) and t.date <= st.today),
                      key=lambda t: (t.date, t.id), reverse=True)
        lent = [t for t in rows if t.to_id == a.id]
        repaid = [t for t in rows if t.from_id == a.id]
        out.append({"account": a, "balance": now.get(a.id, 0), "hidden": a.id in st.hidden,
                    "last_lent": lent[0].date if lent else None, "last_repaid": repaid[0].date if repaid else None,
                    "recent": [t for t in rows if t.date >= since][:RECENT_MAX]})
    return out
