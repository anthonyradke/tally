"""A bank connected a second time. Plaid Link shows a returning user the banks they signed in to before, and signing
in to one again makes a second connection (Item) for the same accounts, whose rows then arrive as a copy of every
entry (2026-12-01: adding Empower brought back Schwab, X Money, Amex and SoFi). Plaid's advice
(plaid.com/docs/link/duplicate-items) is to compare a new connection with the ones already kept, by institution and
account mask, and not exchange its public token when it repeats one. A second login at the same bank with other
accounts is not a repeat."""
from __future__ import annotations
import logging
from typing import Optional
from . import bank, plaid

log = logging.getLogger(__name__)


def _institution_ids(bcon) -> None:
    """Kept connections made before `items.institution_id` existed learn theirs from Plaid (once)."""
    for r in bcon.execute("SELECT id, access_token FROM items WHERE institution_id IS NULL").fetchall():
        try:
            inst = plaid.item(r["access_token"])["item"].get("institution_id")
        except plaid.PlaidError:
            continue  # the name still compares
        if inst:
            with bank.settling, bcon:
                bcon.execute("UPDATE items SET institution_id=? WHERE id=? AND access_token=?",
                             (inst, r["id"], r["access_token"]))


def duplicate_of(bcon, institution_id: Optional[str], institution: Optional[str], accounts: list[dict],
                 item_id: Optional[str] = None) -> Optional[dict]:
    """The kept connection a new one repeats: same institution (by Plaid's id, else by name) and at least one
    account with the same mask (or, where Plaid gives no masks, the same name). `item_id` is the new connection's
    own id when it has one: a repaired connection keeps its id and is not a repeat of itself."""
    masks = {a["mask"] for a in accounts if a.get("mask")}
    names = {(a.get("name") or "").strip().lower() for a in accounts if not a.get("mask")} - {""}
    if not masks and not names:
        return None
    if institution_id:
        _institution_ids(bcon)
    for it in bcon.execute("SELECT id, item_id, institution, institution_id FROM items").fetchall():
        if item_id and it["item_id"] == item_id:
            continue
        same = (institution_id and it["institution_id"] == institution_id) or (
            institution and (it["institution"] or "").strip().lower() == institution.strip().lower())
        if not same:
            continue
        theirs = bcon.execute("SELECT mask, name FROM accounts WHERE item_id=?", (it["id"],)).fetchall()
        if masks & {a["mask"] for a in theirs} or names & {(a["name"] or "").strip().lower() for a in theirs}:
            return {"item_id": it["id"], "institution": it["institution"] or institution}
    return None


def check_new(bcon, access_token: str, item_id: str) -> Optional[dict]:
    """After an exchange that came without Link's metadata (one bank per session, or Plaid's webhook before the
    session could be read): the kept connection this one repeats, if any. Plaid errors count as no."""
    try:
        inst = plaid.item(access_token)["item"].get("institution_id")
        accounts = plaid.accounts(access_token)
    except plaid.PlaidError:
        return None
    return duplicate_of(bcon, inst, None, accounts, item_id)


def check_session(bcon, result: dict) -> Optional[dict]:
    """One bank from a Multi-Item Link session (`item_add_results`), before its token is exchanged."""
    inst = result.get("institution") or {}
    return duplicate_of(bcon, inst.get("institution_id"), inst.get("name"), result.get("accounts") or [])
