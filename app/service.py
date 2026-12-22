"""Glue between the database and the engine: one loaded state object per request."""
from __future__ import annotations
from dataclasses import dataclass
from functools import cached_property
from datetime import date
from typing import Optional
from . import db
from .engine import (Account, Category, MonthRow, month_table, month_range, month_of,
                     emergency_fund, diagnose, expected_balance, propose_interest, month_end)


@dataclass
class State:
    con: object
    accounts: list
    categories: list
    txns: list
    typed: dict
    start: date
    today: date
    months: list
    hidden: frozenset = frozenset()  # ids of accounts switched off in Settings: still counted, left off checklists

    # Built once per state: callers look them up per row, and a property rebuilt both dicts on every access.
    @cached_property
    def acct(self) -> dict[int, Account]:
        return {a.id: a for a in self.accounts}

    @cached_property
    def cat(self) -> dict[int, Category]:
        return {c.id: c for c in self.categories}

    @cached_property
    def inactive_categories(self) -> set[int]:
        return {r[0] for r in self.con.execute("SELECT id FROM categories WHERE active=0")}

    @cached_property
    def rows(self) -> list[MonthRow]:
        """Compute balances only for consumers that need them. Future entries count on their day."""
        posted = [t for t in self.txns if t.date <= self.today]
        return month_table(self.accounts, self.categories, posted, self.typed, self.months)

    @property
    def current(self) -> MonthRow:
        return next(r for r in self.rows if r.month == month_of(self.today))

    def daily(self) -> dict[str, dict[int, int]]:
        """Posted income and spending by date and category, in cents. Keep refunds and inactive categories."""
        days: dict[str, dict[int, int]] = {}
        for t in self.txns:
            if self.start <= t.date <= self.today and self.cat[t.category_id].type in ("Spending", "Money in"):
                by_category = days.setdefault(t.date.isoformat(), {})
                by_category[t.category_id] = by_category.get(t.category_id, 0) + t.amount
        return days

    def ef(self) -> tuple[int, int]:
        return emergency_fund(self.rows, self.accounts, int(db.setting(self.con, "ef_months")), self.today)

    def category_for(self, key: str, default_name: str) -> Optional[int]:
        """A category picked in Settings (roth_category, interest_category), by id so renaming it can't break the
        link. Falls back to the default name for databases that never stored the pick."""
        row = self.con.execute("SELECT value FROM settings WHERE key=?", (key,)).fetchone()
        if row is None:
            return next((c.id for c in self.categories if c.name == default_name), None)
        return int(row[0]) if row[0] and int(row[0]) in self.cat else None  # "" = switched off in Settings

    def roth_ytd(self) -> int:
        rid = self.category_for("roth_category", "Roth IRA")
        return sum(t.amount for t in self.txns
                   if t.category_id == rid and t.date.year == self.today.year and t.date <= self.today)

    def by_kind(self, kind: str) -> list[Account]:
        return [a for a in self.accounts if a.kind == kind and a.id not in self.hidden]

    def diagnose(self, account: Account, actual: int, as_of: Optional[date] = None):
        return diagnose(account, self.accounts, self.txns, self.typed, self.start,
                        as_of or self.today, actual)

    def expected(self, account: Account, as_of: Optional[date] = None) -> int:
        return expected_balance(account, self.accounts, self.txns, self.typed, self.start,
                                as_of or self.today)

    # ----- month-end -----
    def month_end_status(self, m: date) -> dict:
        inv = [a for a in self.by_kind("investment") if not a.opened or a.opened <= m]  # not yet opened: nothing to type
        typed = {a.id: self.typed.get((a.id, m)) for a in inv}
        income = self.category_for("interest_category", "Other Income")
        hysas = [a for a in self.by_kind("cash") if a.apy] if income is not None else []  # None: no interest step
        interest = {}
        for a in hysas:
            done = [t for t in self.txns if t.to_id == a.id and t.category_id == income
                    and month_of(t.date) == m and "interest" in t.what.lower()]
            bal = next(r for r in self.rows if r.month == m).balances[a.id]
            interest[a.id] = {"logged": done, "proposed": propose_interest(bal, a.apy)}
        # Loans work themselves out; a statement balance typed for the month replaces the worked-out one. Optional,
        # so it never holds up typed_done.
        row = next(r for r in self.rows if r.month == m)
        loans = {a.id: {"typed": self.typed.get((a.id, m)), "balance": row.balances[a.id]}
                 for a in self.by_kind("loan") if not a.opened or a.opened <= m}
        recon = {}
        end = month_end(m)
        for a in self.by_kind("cash") + self.by_kind("card"):
            r = self.con.execute(
                "SELECT * FROM reconciliations WHERE account_id=? AND date>=? AND date<=? "
                "ORDER BY date DESC, id DESC LIMIT 1",
                (a.id, m.isoformat(), end.isoformat())).fetchone()
            recon[a.id] = dict(r) if r else None
        return {"typed": typed, "loans": loans, "interest": interest, "recon": recon,
                "typed_done": all(v is not None for v in typed.values()),
                "interest_done": all(v["logged"] for v in interest.values()),
                "recon_done": all(v and v["actual"] == v["expected"] for v in recon.values())}


def load(con, today: Optional[date] = None) -> State:
    """Hidden (inactive) accounts and categories load too: their entries still exist, so balances, totals and
    exports must count them. Settings' Active switch only takes them out of pickers and checklists."""
    today = today or date.today()
    accounts, cats = db.load_accounts(con, active_only=False), db.load_categories(con, active_only=False)
    hidden = frozenset(r[0] for r in con.execute("SELECT id FROM accounts WHERE active=0"))
    txns, typed = db.load_txns(con), db.load_typed(con)
    start = date.fromisoformat(db.setting(con, "start_month"))
    last = max([today] + [t.date for t in txns] + [m for _, m in typed])
    months = month_range(start, last)
    return State(con, accounts, cats, txns, typed, start, today, months, hidden)
