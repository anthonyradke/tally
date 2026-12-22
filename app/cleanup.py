"""Settings › Cleanup: suggestions over the whole ledger, each with its entries, an example of the bank's text and a
fix that names.apply carries out in one tap.

  names  One merchant filed under several names: names that differ only by case, punctuation, a leading "The" or a
         company suffix, or look alike (bank_names.alike) on entries in one category whose bank rows share a
         merchant key. The name kept is one that reads like a name, then the most used.
  weak   A name that reads like the bank's own text (bank_names.weak), with a cleaner one where it can be worked out.
  split  One merchant's entries spread over categories of the same type, most of them in one: the rest move there.

A dismissed suggestion (its `id`) stays out until you bring it back.

Cleanup never overrides you: entries whose name and category you set yourself (provenance.py: typed, answered,
edited, renamed) are left out of every fix and counted in `kept`; a suggestion with nothing else left is dropped.
Nothing here applies by itself: each suggestion waits for a tap."""
from __future__ import annotations
from collections import Counter
from typing import Iterable, Optional

from .bank_names import JARGON, WHY, alike, norm, tidy, towns, vocabulary, weak
from .names import NAMED, digest, dismissed, label, linked, move_name, snapshots
from .provenance import by_owner

MAX_NAMES = 8  # a group with more names than this is several merchants joined by accident: left out
LIMIT = 150


def cleanup(con, bcon, st) -> list[dict]:
    by_key, rows = linked(bcon, st)
    raws = [r[0] for r in bcon.execute("SELECT raw FROM txns")] if bcon is not None else []
    places = towns(raws)
    vocab = vocabulary([t.what for t in st.txns if not weak(t.what, places)] + [c.name for c in st.categories])
    named = [t for t in st.txns if t.what.strip() and t.category_id in st.cat]
    names, covered = _names(st, named, by_key, rows, places)
    out = names + _weak(st, named, rows, places, vocab, covered) + _split(st, named, by_key, rows)
    skip = dismissed(con)
    suggestions = [s for s in _leave_yours(out, by_owner(con, bcon)) if s["id"] not in skip][:LIMIT]
    states = snapshots(con, {i for s in suggestions for i in s["ids"]})
    for s in suggestions:
        s["plan_hash"] = digest(["cleanup", s, [states[i] for i in s["ids"]]])
    return suggestions


def _leave_yours(items: list[dict], yours: set[int]) -> list[dict]:
    """Each suggestion without the entries you set yourself; the ones with nothing left go."""
    out = []
    for s in items:
        ids = [i for i in s["ids"] if i not in yours]
        kept = len(s["ids"]) - len(ids)
        if not ids:
            continue
        if kept:
            s = {**s, "ids": ids, "count": len(ids),
                 "detail": f"{s['detail']} Leaves {kept} you set yourself as {'it is' if kept == 1 else 'they are'}."}
        out.append({**s, "kept": kept})
    return out


def _raw(rows: dict[int, list], ids: Iterable[int]) -> Optional[str]:
    return next((r["raw"] for i in ids for r in rows.get(i, ()) if r["raw"]), None)


def _item(sid: str, kind: str, title: str, detail: str, ids: list[int], rows, fix: dict, **more) -> dict:
    return {"id": sid, "kind": kind, "title": title, "detail": detail, "count": len(ids), "ids": ids,
            "raw": _raw(rows, ids), "fix": fix, **more}


def _names(st, named, by_key, rows, places) -> tuple[list[dict], set[str]]:
    parent = {t.what: t.what for t in named}

    def find(x: str) -> str:
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    def join(group: Iterable[str]) -> None:
        group = list(group)
        for g in group[1:]:
            parent[find(g)] = find(group[0])

    spellings: dict[str, set[str]] = {}
    for t in named:
        if n := norm(t.what):
            spellings.setdefault(n, set()).add(t.what)
    for group in spellings.values():
        join(sorted(group))
    ent = {t.id: t for t in named if st.cat[t.category_id].type in NAMED}
    for ids in by_key.values():
        by_cat: dict[int, set[str]] = {}
        for i in ids:
            if i in ent:
                by_cat.setdefault(ent[i].category_id, set()).add(ent[i].what)
        for group in by_cat.values():
            group = sorted(group)
            for i, a in enumerate(group):  # joined only when the names look alike: a key can be just a town
                for b in group[i + 1:]:
                    if alike(a, b):
                        join([a, b])
    comps: dict[str, list] = {}
    for t in named:
        comps.setdefault(find(t.what), []).append(t)
    out, covered = [], set()
    for members in comps.values():
        counts = Counter(t.what for t in members)
        if not 2 <= len(counts) <= MAX_NAMES:
            continue
        newest: dict[str, str] = {}
        for t in members:
            newest[t.what] = max(newest.get(t.what, ""), t.date.isoformat())
        keep = max(counts, key=lambda n: (not weak(n, places), counts[n], newest[n], n))
        others = sorted((n for n in counts if n != keep), key=lambda n: -counts[n])
        ids = sorted(t.id for t in members if t.what != keep)
        covered |= set(counts)
        also = ", ".join(others[:3]) + (f" and {len(others) - 3} more" if len(others) > 3 else "")
        out.append(_item("names:" + "|".join(sorted(counts)), "names", keep, f"Also filed as {also}.", ids, rows,
                         {"what": keep}, names=[{"what": n, "count": counts[n]} for n in [keep, *others]]))
    out.sort(key=lambda s: -s["count"])
    return out, covered


def _fix_name(what: str, t, st, rows, places, vocab) -> Optional[str]:
    """A better name for entries called `what`: tidied, the bank's merchant name, or for bank shorthand on a
    transfer the transfer's category ("ACH PMT" to a card is a Credit Card Payment)."""
    if any(w.strip(".,").upper() in JARGON for w in what.split()) and (
            moved := move_name(st, t.category_id, t.from_id, t.to_id)):
        return moved
    if better := tidy(what, places, vocab):
        return better
    alt = label(rows.get(t.id, []), what, places)
    return alt if alt != what and not weak(alt, places) else None


def _weak(st, named, rows, places, vocab, covered: set[str]) -> list[dict]:
    by_name: dict[str, list] = {}
    for t in named:
        if t.what not in covered:
            by_name.setdefault(t.what, []).append(t)
    out = []
    for what, members in by_name.items():
        if why := weak(what, places):
            ids = sorted(t.id for t in members)
            out.append(_item("weak:" + what, "weak", what, WHY[why], ids, rows,
                             {"what": _fix_name(what, members[0], st, rows, places, vocab)}))
    out.sort(key=lambda s: -s["count"])
    return out


def _split(st, named, by_key, rows) -> list[dict]:
    ent = {t.id: t for t in named if st.cat[t.category_id].type in NAMED}
    groups: list[set[int]] = [{i for i in ids if i in ent} for ids in by_key.values()]
    by_norm: dict[str, set[int]] = {}
    for t in ent.values():
        by_norm.setdefault(norm(t.what), set()).add(t.id)
    groups += list(by_norm.values())
    out, seen = [], set()
    for ids in groups:
        by_type: dict[str, list[int]] = {}
        for i in ids:
            by_type.setdefault(st.cat[ent[i].category_id].type, []).append(i)
        for tids in by_type.values():
            cats = Counter(ent[i].category_id for i in tids)
            top, n = cats.most_common(1)[0]
            if len(cats) < 2 or n < 2 or n / len(tids) < 0.6:
                continue
            name = Counter(ent[i].what for i in tids).most_common(1)[0][0]
            sid = f"split:{norm(name)}:{top}"
            if sid in seen:
                continue
            seen.add(sid)
            move = sorted(i for i in tids if ent[i].category_id != top)
            where = ", ".join(f"{k} in {st.cat[c].name}" for c, k in Counter(ent[i].category_id for i in move).most_common())
            out.append(_item(sid, "split", name, f"{where}; {n} in {st.cat[top].name}.", move, rows,
                             {"category_id": top}))
    out.sort(key=lambda s: -s["count"])
    return out
