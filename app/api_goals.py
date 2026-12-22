"""Manual savings goals. The allocation history is the sole source of progress."""
from __future__ import annotations

import json
import re
import time
import uuid

from fastapi import APIRouter, HTTPException

from . import db
from .api import Body, Con
from .inputs import bad, money, text

router = APIRouter(prefix="/api/goals")
KEY = "internal:goals"


def _load(con):
    row = con.execute("SELECT value FROM settings WHERE key=?", (KEY,)).fetchone()
    return json.loads(row[0]) if row else {"version": "empty", "goals": []}


def _saved(goal):
    return sum(entry["amount"] for entry in goal["entries"])


def _snapshot(state):
    return {"version": state["version"], "goals": [dict(g, saved=_saved(g)) for g in state["goals"]]}


def _positive(value, label):
    # Match the app's dollar inputs and never silently round a contribution.
    if not isinstance(value, (int, float, str)) or not re.fullmatch(
            r"(?:[0-9]{1,11}(?:\.[0-9]{0,2})?|\.[0-9]{1,2})", str(value)):
        bad(f"Enter {label.lower()} in dollars with at most two decimal places.")
    amount = money(value, label)
    if amount <= 0:
        bad(f"{label} must be at least one cent.")
    return amount


def _apply(goals, b):
    action = b.get("action")
    if action == "create":
        goal = dict(id=uuid.uuid4().hex, entries=[])
        goals.append(goal)
    else:
        goal = next((g for g in goals if g["id"] == b.get("id")), None)
        if goal is None:
            raise HTTPException(404, "That savings goal no longer exists.")

    if action in ("create", "edit"):
        name = text(b.get("name"), "Goal name", 60)
        # Joined emoji can contain a non-printing zero-width joiner.
        visible = name.replace("\u200d", "").strip()
        if not visible or not visible.isprintable():
            bad("Give your goal a name on one line.")
        if any(g is not goal and g["name"].casefold() == name.casefold() for g in goals):
            bad("A goal already has that name.")
        target = _positive(b.get("target"), "Target")
        if target < _saved(goal):
            bad("The target must cover what you’ve already set aside.")
        goal.update(name=name, target=target)
    elif action == "delete":
        goals.remove(goal)
    elif action in ("allocate", "release", "undo"):
        entries = goal["entries"]
        if action == "undo":
            if not entries or entries[-1]["id"] != b.get("entry"):
                raise HTTPException(409, "Only the latest change can be undone. Refresh your goals.")
            entries.pop()
        else:
            amount = _positive(b.get("amount"), "Amount")
            entries.append(dict(id=uuid.uuid4().hex, at=int(time.time()),
                                amount=amount if action == "allocate" else -amount))
        saved = _saved(goal)
        if saved < 0:
            bad("You can only remove what’s set aside.")
        if saved > goal["target"]:
            bad("That would exceed the target. Raise the target or choose a smaller amount.")
    else:
        bad("Choose a savings goal action.")


@router.get("")
def goals(con: Con):
    return _snapshot(_load(con))


@router.post("")
def change_goals(b: Body, con: Con):
    # Lock before reading, including the very first creation. Always rotate the
    # version, even if undo/delete restores a previous set of goals exactly.
    con.execute("BEGIN IMMEDIATE")
    state = _load(con)
    if b.get("version") != state["version"]:
        raise HTTPException(409, "Savings goals changed. Refresh and review them before saving.")
    _apply(state["goals"], b)
    state["version"] = uuid.uuid4().hex
    db.set_setting(con, KEY, json.dumps(state))
    con.commit()
    return _snapshot(state)
