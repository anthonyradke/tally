"""How the bank connections are doing, for the connector (docs/connector-api.md): each connected bank, its last good
sync, its error in plain words and whether it needs linking again, and accounts the bank shows that nobody has
placed yet (bank.ask). Read on a read-only connection to the bank's database. Never access tokens, Plaid ids, item
ids or account numbers (not even the last four digits); names from the bank are `untrusted_*`."""
from __future__ import annotations
import re
from typing import Optional

from . import bank
from .untrusted_text import clean

RELINK = {"ITEM_LOGIN_REQUIRED", "PENDING_EXPIRATION", "PENDING_DISCONNECT", "ITEM_LOCKED", "USER_SETUP_REQUIRED",
          "INSUFFICIENT_CREDENTIALS", "INVALID_CREDENTIALS", "INVALID_MFA", "ACCESS_NOT_GRANTED", "NO_ACCOUNTS",
          "ITEM_NOT_FOUND", "USER_PERMISSION_REVOKED", "USER_ACCOUNT_REVOKED", "INVALID_ACCESS_TOKEN"}
MEANING = {
    "ITEM_LOGIN_REQUIRED": "The bank wants you to sign in again (link it again in Tally's Settings).",
    "PENDING_EXPIRATION": "The connection will stop working soon; link it again in Tally's Settings.",
    "PENDING_DISCONNECT": "The connection will stop working soon; link it again in Tally's Settings.",
    "ITEM_LOCKED": "The bank locked the sign-in; sort it out with the bank, then link it again.",
    "SYNC_FAILED": "Syncing this bank failed; Tally will try again.",
    "SYNC_RETRIES": "The bank kept changing during sync; Tally will try again.",
}
_CODE = re.compile(r"^[A-Z][A-Z0-9_]{0,63}$")


def _code(v: Optional[str]) -> Optional[str]:
    if not v:
        return None
    return v if _CODE.match(v) else "UNKNOWN"


def _meaning(code: str) -> str:
    if code in MEANING:
        return MEANING[code]
    if code in RELINK:
        return "The connection needs linking again in Tally's Settings."
    return "The last sync hit an error; Tally will try again."


def _cap(v: Optional[str]) -> Optional[str]:
    return clean(v, 120)


def status(bcon, st) -> dict:
    banks = []
    for it in bcon.execute("SELECT id, institution, error, synced_at, tried_at, created_at FROM items ORDER BY id"):
        code = _code(it["error"])
        accts = []
        for a in bcon.execute("SELECT name, type, subtype, tally_account_id, skip FROM accounts WHERE item_id=? "
                              "ORDER BY id", (it["id"],)):
            mine = st.acct.get(a["tally_account_id"])
            accts.append({"untrusted_name": _cap(a["name"]), "type": _cap(a["type"]), "subtype": _cap(a["subtype"]),
                          "tracked_as": _cap(mine.name) if mine else None, "not_tracked": bool(a["skip"])})
        banks.append({"untrusted_institution": _cap(it["institution"]), "connected_since": it["created_at"],
                      "last_good_sync": it["synced_at"], "last_tried": it["tried_at"], "error": code,
                      "error_meaning": _meaning(code) if code else None, "needs_relink": code in RELINK,
                      "accounts": accts})
    new = [{"untrusted_name": _cap(a["name"]), "untrusted_institution": _cap(a["institution"]), "kinds": a["kinds"]}
           for a in bank.ask(bcon)]
    return {"bank_sync": True, "banks": banks, "needs_relink": sum(b["needs_relink"] for b in banks),
            "with_errors": sum(1 for b in banks if b["error"]), "waiting_in_checkin": bank.waiting(bcon, st),
            "new_accounts": new}
