"""Bank rows Tally asks about instead of filing by itself. A guess is unclear (and bank.auto_ok refuses it) when:

  rail      the row is a payment rail that can be for anything: Venmo, Zelle, Cash App, PayPal with no merchant
            behind it, an ATM, a check, or a line made only of generic words (PAYMENT, ONLINE TRANSFER) that isn't
            one side of a move between your own accounts;
  name      the name it would get reads like the bank's own text (bank_names.weak);
  category  a merchant with no history filed under a catch-all (Other, Other Income, or Shopping when the bank isn't
            sure of its category);
  unsure    the bank isn't sure what it is and nothing in your history says, or there's no category at all.

Each comes with a plain reason, a question for the check-in, and where one can be worked out a better name
(`suggest`): the person a Zelle or Venmo went to, a tidied name, or a transfer's category for bank shorthand."""
from __future__ import annotations
import re
from dataclasses import dataclass, field
from typing import Optional

from . import names
from .bank_moves import SURE_PFC
from .bank_names import WHY, WORDS, _title, clean, keys, name_for, tidy, towns, vocabulary, weak

_RAILS = (("Venmo", re.compile(r"\bVENMO\b")), ("Zelle", re.compile(r"\bZELLE\b")),
          ("Cash App", re.compile(r"\bCASH ?APP\b|\bSQUARE CASH\b|\bSQC\*")),
          ("PayPal", re.compile(r"\bPAYPAL\b|^PP\*")), ("ATM", re.compile(r"\bATM\b")),
          ("Check", re.compile(r"^(CHECK|CHK|DRAFT)\b|\bCHECK ?#? ?\d{2,}")))
_PERSON = re.compile(r"\b(TO|FROM)\s+([A-Za-z][A-Za-z'\-]+(?:\s+[A-Za-z][A-Za-z'\-]+)?)", re.I)
_NOT_PEOPLE = {"CHK", "CHECKING", "SAVINGS", "SAV", "ACCOUNT", "BANK", "CARD", "THE", "YOUR", "MY"}
CATCH_ALL = ("other", "other income", "misc", "miscellaneous", "uncategorized", "general")


@dataclass
class Context:
    """What the inbox works out once for all its rows."""
    towns: frozenset = frozenset()
    vocab: frozenset = WORDS
    by_key: dict = field(default_factory=dict)  # merchant key -> entry ids
    entries: dict = field(default_factory=dict)  # entry id -> Txn


def context(bcon, st, mapped) -> Context:
    by_key, _ = names.linked(bcon, st, mapped)
    places = towns(r[0] for r in bcon.execute("SELECT raw FROM txns"))
    merchants = [r[0] for r in bcon.execute("SELECT DISTINCT merchant FROM txns WHERE merchant IS NOT NULL")]
    good = {n for n in {t.what for t in st.txns} | set(merchants) if not weak(n, places)}
    return Context(places, vocabulary([*good, *(c.name for c in st.categories)]), by_key, {t.id: t for t in st.txns})


def rail(r) -> Optional[str]:
    """The payment rail a row went by ("Venmo", "Zelle", ...), or for a line of generic words its first two
    ("Online Transfer"), or None for a row that names a merchant."""
    merchant = (r["merchant"] or "").upper()
    text = f"{(r['raw'] or '').upper()} {merchant} {(r['counterparty'] or '').upper()}"
    for label, rx in _RAILS:
        if rx.search(text):
            if label == "PayPal" and keys(r):
                continue  # PAYPAL INST XFER SPOTIFY: the merchant is Spotify
            return label
    if not keys(r):
        return " ".join(_title(clean(r["raw"])).split()[:2]) or "Payment"
    return None


def person(r, via: str) -> Optional[str]:
    """"Zelle to Pat Lee" from "Zelle payment to PAT LEE 4400", for Zelle, Venmo and Cash App."""
    if via not in ("Zelle", "Venmo", "Cash App"):
        return None
    m = _PERSON.search(r["raw"] or "")
    if not m or m.group(2).split()[0].upper() in _NOT_PEOPLE:
        return None
    who = " ".join(w.capitalize() if w.isupper() or w.islower() else w for w in m.group(2).split())
    return f"{via} {m.group(1).lower()} {who}"


def _money(r) -> str:
    return f"{'+' if r['amount'] < 0 else ''}${abs(r['amount']) / 100:,.2f}"


def _better(g, r, st, ctx: Context, why: str) -> Optional[str]:
    if why == "jargon" and (moved := names.move_name(st, g.category_id, g.from_id, g.to_id)):
        return moved
    if better := tidy(g.what, ctx.towns, ctx.vocab):
        return better
    alt = r["merchant"] or r["counterparty"]
    return alt if alt and alt != g.what and not weak(alt, ctx.towns) else None


def mark(g, r, st, ctx: Optional[Context] = None):
    """Set `unclear` and `suggest` on guess `g` for bank row `r`. A move paired with its other side is clear."""
    if g.source == "transfer":
        return g
    ctx = ctx or Context()
    c = st.cat.get(g.category_id)
    learned = g.source == "history"
    money = _money(r)
    if via := rail(r):
        if not learned:  # named for how it moved ("Venmo", "Zelle to Pat Lee"), not "Venmo Payment Web"
            g.what = person(r, via) or via
        g.suggest = g.what if learned else person(r, via)
        generic = via not in dict(_RAILS)
        g.unclear = {"kind": "rail", "question": f"{person(r, via) or via} · {money} — what was it for?",
                     "reason": f"The bank only says “{via}”." if generic else f"{via} payments can be for anything."}
    elif why := weak(g.what, ctx.towns):
        g.suggest = _better(g, r, st, ctx, why)
        g.unclear = {"kind": "name", "reason": WHY[why], "question": f"{g.what} · {money} — what should it be called?"}
    elif not learned and c is not None and (c.name.lower() in CATCH_ALL or (
            c.name.lower() == "shopping" and r["pfc_conf"] not in SURE_PFC)):
        g.unclear = {"kind": "category", "reason": f"New here, and {c.name} is only a guess.",
                     "question": f"{g.what} · {money} — where does it go?"}
    elif not learned and (c is None or r["pfc_conf"] in ("LOW", "UNKNOWN")):
        g.unclear = {"kind": "unsure", "question": f"{g.what} · {money} — what was it?",
                     "reason": "The bank isn’t sure what this is." if c else "Nothing like it in your history yet."}
    return g


def same(ctx: Context, r, g) -> Optional[dict]:
    """The entries already in Tally from the same merchant as a waiting row filed from your history, for "Same for
    all past ones": their ids, how many, and the merchant's name."""
    if g.source != "history" or not ctx.entries:
        return None
    ids = names.siblings(ctx.entries, ctx.by_key, keys(r), g.what, g.category_id)
    if not ids:
        return None
    n = name_for(r)
    return {"ids": ids, "count": len(ids), "label": n if not weak(n, ctx.towns) else g.what}
