"""Entries attached to a question in Ask ("Ask about this" on a row, "Ask about these" in select mode). The app sends
only their ids with POST /api/assistant/chat; they're checked against the ledger here, a snapshot of each (from the
ledger, never from the app) is stored with the question so the conversation shows what it was about, and the prompt
gets a line naming the ids. The model reads the entries itself with the read-only get_entries tool, which adds the
bank's own text for them under `untrusted_*` fields."""
from __future__ import annotations
from typing import Any

from . import service
from .assistant_tools import CITED, _entry, cited_ids
from .inputs import bad

__all__ = ["CITED", "parse", "snapshot", "preamble"]


def parse(raw: Any) -> list[int]:
    """The ids as sent, checked (whole numbers, at most CITED, repeats dropped); a 422 with the reason otherwise."""
    try:
        return cited_ids(raw)
    except ValueError as e:
        bad(str(e))


def snapshot(con, ids: list[int]) -> list[dict]:
    """Each entry as the ledger has it now (date, name, category, amount in dollars), in the order sent. A 422 when
    one is gone (deleted since the app showed it)."""
    if not ids:
        return []
    st = service.load(con)
    entries = {t.id: t for t in st.txns}
    if any(i not in entries for i in ids):
        bad("That entry is gone. Pull to refresh." if len(ids) == 1 else "Some of those entries are gone. Pull to refresh.")
    return [_entry(st, entries[i]) for i in ids]


def preamble(ids: list[int]) -> str:
    """The line before the question that tells the model what "this" is. Only ids: names and amounts come from
    get_entries, out of the ledger."""
    if not ids:
        return ""
    n = len(ids)
    which = f"entry {ids[0]}" if n == 1 else f"{n} entries (ids {', '.join(map(str, ids))})"
    it = "it" if n == 1 else "them"
    return (f"[Attached to this question: {which}. Read {it} with get_entries before answering; "
            f"\"this\" or \"these\" in the question means {it}.]\n\n")
