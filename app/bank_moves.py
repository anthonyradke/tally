"""Moves of money between two connected accounts (a card payment, checking to savings): which waiting bank rows are
the two sides of one move.

A row is one side of at most one move, so two $100 payments two days apart make two moves, not three entries. The
sides have opposite signs and the same size, sit on two different ledger accounts within PAIR_DAYS, and run the way
money runs between your own accounts: out of a cash account, into cash or a card. A purchase the bank is sure of (a
named merchant in a spending category) is never one side: a $50 grocery charge and an unrelated $50 deposit two days
later are a purchase and a deposit.

A pair is filed by itself only when it is obvious (`obvious`): both rows say in their own text that money moved
between accounts, or name the other side's bank. Anything else is only a candidate, and the check-in asks. A row from
a payment app (Zelle, Venmo, Cash App, PayPal) is never one side of a move: money from a person and a transfer of the
same size from one of your own accounts look alike by amount alone. The closest such transfer is offered in the
question instead (`maybe`)."""
from __future__ import annotations
import re
from datetime import date
from typing import Iterable, Optional

PAIR_DAYS = 5  # days between the two sides of a transfer
SURE_PFC = ("VERY_HIGH", "HIGH")
MOVE_PFC = ("TRANSFER_IN", "TRANSFER_OUT", "LOAN_PAYMENTS")
_WORDS = re.compile(r"\b(PAYMENTS?|PMT|PYMT|TRANSFER|XFER|XFR|AUTOPAY|AUTO PAY|EPAY|THANK YOU)\b")
# Text that says money moved between your own accounts, for `obvious` (wider than _WORDS: "Online Transfer from
# CHK ...", "To Savings", "MONEYLINK").
_SAYS = re.compile(r"\b(PAYMENTS?|PMT|PYMT|TRANSFERS?|TRNSFR|XFER|XFR|AUTOPAY|AUTO PAY|EPAY|EPAYMENT|THANK YOU|"
                   r"MONEYLINK)\b|^(FROM|TO) (CHECKING|SAVINGS|SAV|CHK)\b")
_APP = re.compile(r"\b(ZELLE|VENMO|CASH ?APP|SQUARE CASH|PAYPAL|APPLE CASH)\b")
_BANK_STOP = {"BANK", "NA", "N", "A", "NATIONAL", "THE", "OF", "CO", "INC", "CORP", "FSB", "CREDIT", "UNION",
              "FINANCIAL", "SERVICES", "GROUP", "TRUST", "SAVINGS", "COMPANY"}
_BANK_ALIAS = {"CHASE": {"JPMORGAN", "CHASE"}, "AMERICAN": {"AMEX", "AMERICAN"}, "AMEX": {"AMEX", "AMERICAN"},
               "WELLS": {"WELLS", "WF"}}


def day(r) -> date:
    return date.fromisoformat(r["authorized_date"] or r["date"])


def _conf(r):
    return r["pfc_conf"] if "pfc_conf" in r.keys() else None


def by_plaid(r) -> bool:
    """Plaid files it as a transfer, a loan payment or a card payment."""
    return any((c or "").startswith(MOVE_PFC) for c in (r["pfc_detail"], r["pfc"]))


def looks_like_move(r) -> bool:
    """Plaid's category or the bank's own words say it's money moving between accounts."""
    return by_plaid(r) or bool(_WORDS.search((r["raw"] or "").upper()))


def bought(r) -> bool:
    """A purchase the bank is sure of: a named merchant in a category that isn't a move of money."""
    return (bool(r["merchant"]) and _conf(r) in SURE_PFC and bool(r["pfc_detail"] or r["pfc"])
            and not by_plaid(r))


def app(r) -> bool:
    """Money sent or received through a payment app (Zelle, Venmo, Cash App, PayPal, Apple Cash)."""
    text = f"{r['raw'] or ''} {r['merchant'] or ''} {r['counterparty'] or ''}".upper()
    return bool(_APP.search(text))


def _bank_words(name: Optional[str]) -> set[str]:
    out: set[str] = set()
    for w in re.split(r"[^A-Z0-9]+", (name or "").upper()):
        if len(w) > 1 and w not in _BANK_STOP:
            out |= _BANK_ALIAS.get(w, {w})
    return out


def _names_bank(r, bank: Optional[str]) -> bool:
    words = _bank_words(bank)
    text = set(re.split(r"[^A-Z0-9]+", f"{r['raw'] or ''} {r['counterparty'] or ''}".upper()))
    return bool(words) and bool(words & text)


def obvious(a, b, banks: Optional[dict] = None, taught: Iterable[int] = ()) -> bool:
    """Two rows that are plainly one move between your own accounts: each says so in its own text, names the other
    side's bank (`banks`: bank account id -> institution), or is text your history always files as this very move
    (`taught`: row ids, bank.taught). Text that names nobody (a bare deposit, a processor) or a payment app is never
    obvious."""
    from .bank_nameless import nameless
    banks, taught = banks or {}, set(taught)
    if app(a) or app(b) or nameless(a) or nameless(b):
        return False
    return all(bool(_SAYS.search((x["raw"] or "").upper())) or _names_bank(x, banks.get(y["account_id"]))
               or x["id"] in taught for x, y in ((a, b), (b, a)))


def _fits(o, i, mapped, kinds) -> Optional[int]:
    """The days between a row of money out `o` and one of money in `i` when they can be one move, else None."""
    src, dst = mapped[o["account_id"]], mapped[i["account_id"]]
    if kinds.get(src) != "cash":  # money leaves cash; a card doesn't pay into checking
        return None
    gap = abs((day(o) - day(i)).days)
    return gap if dst != src and kinds.get(dst) in ("cash", "card", "loan") and gap <= PAIR_DAYS else None


def maybe(rows, mapped: dict[int, int], kinds: dict[int, str]) -> dict[int, object]:
    """A payment-app row -> the closest row of the same size going the other way on another connected account (the
    transfer it could have been), to ask about. Only for rows `pairs` leaves out."""
    usable = [r for r in rows if r["account_id"] in mapped and r["amount"] and not r["pending"]]
    out: dict[int, object] = {}
    for r in usable:
        if not app(r):
            continue
        best = None
        for x in usable:
            if x["id"] == r["id"] or abs(x["amount"]) != abs(r["amount"]) or (x["amount"] > 0) == (r["amount"] > 0):
                continue
            gap = _fits(r, x, mapped, kinds) if r["amount"] > 0 else _fits(x, r, mapped, kinds)
            if gap is not None and (best is None or gap < best[0]):
                best = (gap, x)
        if best:
            out[r["id"]] = best[1]
    return out


def pairs(rows, mapped: dict[int, int], kinds: dict[int, str], banks: Optional[dict] = None) -> dict[int, object]:
    """row id -> the row on the other side of the same move, among `rows` (posted rows still waiting). `mapped`:
    bank account -> ledger account; `kinds`: ledger account -> kind; `banks`: bank account -> institution. Obvious
    pairs claim their rows first, then the closest dates. Payment-app rows are never paired."""
    by_size: dict[int, list] = {}
    for r in rows:
        if r["account_id"] in mapped and r["amount"] and not r["pending"] and not bought(r) and not app(r):
            by_size.setdefault(abs(r["amount"]), []).append(r)
    found = []
    for group in by_size.values():
        outs = [r for r in group if r["amount"] > 0]
        ins = [r for r in group if r["amount"] < 0]
        for o in outs:
            for i in ins:
                if (gap := _fits(o, i, mapped, kinds)) is not None:
                    found.append((not obvious(o, i, banks), gap, day(o), o["id"], i["id"], o, i))
    found.sort(key=lambda f: f[:5])
    out: dict[int, object] = {}
    for *_, o, i in found:
        if o["id"] not in out and i["id"] not in out:
            out[o["id"]], out[i["id"]] = i, o
    return out
