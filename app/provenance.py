"""Who set each entry's name and category: Tally by itself, you by adding its guess as it was, or you by hand. Cleanup
(cleanup.py) never offers to change what you set by hand.

  auto      Tally filed it from the bank by itself (api_bank.auto_add)
  accepted  you added Tally's guess for a bank row unchanged (Add All, Add Sure, a tap on Add)
  owner     you typed it, answered the check-in with your own name or category, edited it, or renamed or moved it
            with others (names.apply, a bulk recategorize)

Stored in `entry_source` (migrate.py); "owner" always wins over the others. Entries from before 4.13.0 have no row:
one with a bank row Tally added by itself counts as "auto", anything else as "owner" (typed by hand, answered in the
check-in or paired by hand), so nothing made before this was kept can be taken from you."""
from __future__ import annotations
from datetime import datetime, timezone
from typing import Iterable

AUTO, ACCEPTED, OWNER = "auto", "accepted", "owner"


def mark(con, ids: Iterable[int], source: str) -> None:
    """Record who set these entries. "owner" replaces whatever was there; the others only fill a gap, so an entry
    you edited never goes back to being Tally's."""
    now = datetime.now(timezone.utc).isoformat(timespec="seconds")
    rows = [(int(i), source, now) for i in ids if i is not None]
    if source == OWNER:
        con.executemany("INSERT INTO entry_source(txn_id, source, at) VALUES(?,?,?) ON CONFLICT(txn_id) DO UPDATE "
                        "SET source=excluded.source, at=excluded.at", rows)
    else:
        con.executemany("INSERT OR IGNORE INTO entry_source(txn_id, source, at) VALUES(?,?,?)", rows)


def sources(con, bcon=None) -> dict[int, str]:
    """entry id -> auto | accepted | owner, for every entry in the ledger."""
    stored = {r[0]: r[1] for r in con.execute("SELECT txn_id, source FROM entry_source")}
    made = set()
    if bcon is not None:
        made = {r[0] for r in bcon.execute("SELECT DISTINCT txn_id FROM txns WHERE status='linked' AND how='auto' "
                                           "AND txn_id IS NOT NULL")}
    return {i: stored.get(i) or (AUTO if i in made else OWNER) for (i,) in con.execute("SELECT id FROM transactions")}


def by_owner(con, bcon=None) -> set[int]:
    """The entries whose name and category you set yourself."""
    return {i for i, s in sources(con, bcon).items() if s == OWNER}
