"""Additive schema migrations for the 2026-09 rebuild. Idempotent; db.connect() runs this after SCHEMA.

Nothing here changes how the engine reads rows: new transaction columns are metadata the engine ignores. The one
engine input is `accounts.opened`, and an empty one (every account before 2026-10) means "since the start month".
Split transactions are ordinary rows sharing a `split_group`; budgets/recurring/saved_views are new tables, and
`name_dismissed` holds the Cleanup suggestions you dismissed (cleanup.py). The `assistant_*` tables keep Ask's
conversations, messages and the change cards it proposed (assistant_store.py). `connector_actions` is the
undo log for connector answers (30 days) and Ask cards (durable)."""
from __future__ import annotations
import re
import sqlite3

COLUMNS: dict[str, list[tuple[str, str]]] = {
    "categories":   [("icon", "TEXT"), ("color", "TEXT"), ("budget", "INTEGER")],
    "accounts":     [("icon", "TEXT"), ("color", "TEXT"),
                     ("opened", "TEXT")],  # first month of an account opened after the start month (YYYY-MM-01)
    "transactions": [("note", "TEXT NOT NULL DEFAULT ''"), ("tags", "TEXT NOT NULL DEFAULT ''"),
                     ("split_group", "TEXT"), ("receipt", "TEXT"), ("recurring_id", "INTEGER"),
                     ("client_id", "TEXT"),  # set by the phone's offline outbox, so a retried save can't double up
                     ("slot", "TEXT")],  # the date a recurring template posted the row for (it may be moved since)
    "favorites":    [("icon", "TEXT"), ("color", "TEXT")],
    "recurring":    [("anchor_day", "INTEGER")],  # the day a monthly/yearly template aims for (31 stays 31 after Feb)
    "connector_actions": [("source", "TEXT NOT NULL DEFAULT 'connector'")],
    "assistant_messages": [("work", "TEXT"),  # an answer's work log as JSON: its tool calls and length (4.8.0)
                           ("cited", "TEXT")],  # the entries a question was asked about, as JSON (4.12.0)
}

TABLES = """
CREATE TABLE IF NOT EXISTS deleted(
  txn_id INTEGER PRIMARY KEY, row TEXT NOT NULL, deleted_at TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS budgets(
  category_id INTEGER NOT NULL REFERENCES categories(id), month TEXT NOT NULL,
  amount INTEGER NOT NULL, PRIMARY KEY(category_id, month));
CREATE TABLE IF NOT EXISTS recurring(
  id INTEGER PRIMARY KEY AUTOINCREMENT, label TEXT NOT NULL,
  category_id INTEGER NOT NULL REFERENCES categories(id),
  from_account_id INTEGER REFERENCES accounts(id), to_account_id INTEGER REFERENCES accounts(id),
  amount INTEGER NOT NULL, what TEXT NOT NULL DEFAULT '',
  freq TEXT NOT NULL CHECK(freq IN ('weekly','biweekly','monthly','yearly')),
  next_date TEXT NOT NULL, horizon_days INTEGER NOT NULL DEFAULT 45,
  active INTEGER NOT NULL DEFAULT 1, created_at TEXT NOT NULL DEFAULT (datetime('now')), anchor_day INTEGER);
CREATE TABLE IF NOT EXISTS recurring_skips(
  recurring_id INTEGER NOT NULL, date TEXT NOT NULL, PRIMARY KEY(recurring_id, date));
CREATE TABLE IF NOT EXISTS saved_views(
  id INTEGER PRIMARY KEY, name TEXT NOT NULL, query TEXT NOT NULL, icon TEXT,
  sort INTEGER NOT NULL DEFAULT 0);
CREATE TABLE IF NOT EXISTS merchant_rules(
  id INTEGER PRIMARY KEY AUTOINCREMENT,
  match_type TEXT NOT NULL CHECK(match_type IN ('key','contains')), pattern TEXT NOT NULL,
  account_id INTEGER REFERENCES accounts(id), min_cents INTEGER, max_cents INTEGER,
  what TEXT, category_id INTEGER REFERENCES categories(id),
  auto_file INTEGER NOT NULL DEFAULT 1, priority INTEGER NOT NULL DEFAULT 100, enabled INTEGER NOT NULL DEFAULT 1,
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS name_dismissed(
  id TEXT PRIMARY KEY, created_at TEXT NOT NULL DEFAULT (datetime('now')));
CREATE TABLE IF NOT EXISTS assistant_conversations(
  id TEXT PRIMARY KEY, title TEXT NOT NULL DEFAULT '', session TEXT,
  created_at TEXT NOT NULL, updated_at TEXT NOT NULL, deleted_at TEXT);
CREATE TABLE IF NOT EXISTS assistant_messages(
  id INTEGER PRIMARY KEY AUTOINCREMENT, conversation_id TEXT NOT NULL,
  role TEXT NOT NULL CHECK(role IN ('user','assistant')), text TEXT NOT NULL DEFAULT '', error TEXT,
  created_at TEXT NOT NULL, work TEXT, cited TEXT);
CREATE TABLE IF NOT EXISTS assistant_proposals(
  id TEXT PRIMARY KEY, conversation_id TEXT NOT NULL, message_id INTEGER NOT NULL, body TEXT NOT NULL,
  state TEXT NOT NULL DEFAULT 'proposed', before TEXT, updated_at TEXT);
CREATE TABLE IF NOT EXISTS connector_actions(
  id TEXT PRIMARY KEY, kind TEXT NOT NULL, created_at TEXT NOT NULL, state TEXT NOT NULL, undone_at TEXT,
  source TEXT NOT NULL DEFAULT 'connector');
CREATE INDEX IF NOT EXISTS connector_actions_at ON connector_actions(created_at);
CREATE TABLE IF NOT EXISTS connector_hits(at TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS entry_source(
  txn_id INTEGER PRIMARY KEY, source TEXT NOT NULL CHECK(source IN ('auto','accepted','owner')), at TEXT NOT NULL);
CREATE INDEX IF NOT EXISTS connector_hits_at ON connector_hits(at);
CREATE INDEX IF NOT EXISTS assistant_msg_conv ON assistant_messages(conversation_id, id);
CREATE INDEX IF NOT EXISTS tx_date ON transactions(date);
CREATE INDEX IF NOT EXISTS tx_split ON transactions(split_group);
CREATE INDEX IF NOT EXISTS tx_recurring ON transactions(recurring_id);
CREATE UNIQUE INDEX IF NOT EXISTS tx_client ON transactions(client_id) WHERE client_id IS NOT NULL;
"""

# Settings that used to be found by category name. Pinning the id once means renaming the category keeps working.
PINNED = {"roth_category": "Roth IRA", "interest_category": "Other Income"}


def _autoincrement(con: sqlite3.Connection, table: str) -> None:
    """Rebuild a table whose id is a plain INTEGER PRIMARY KEY with AUTOINCREMENT. Without it SQLite hands the
    highest deleted id to the next new row, so an Undo after anything else was added found its id taken (409) and
    the entry was lost. The rows, ids and columns are copied as they are; nothing references these tables' ids by
    foreign key. Indexes go with the old table and are made again by TABLES."""
    row = con.execute("SELECT sql FROM sqlite_master WHERE type='table' AND name=?", (table,)).fetchone()
    if not row or "AUTOINCREMENT" in row[0].upper():
        return
    sql, n = re.subn(r"\bid INTEGER PRIMARY KEY\b", "id INTEGER PRIMARY KEY AUTOINCREMENT", row[0], count=1)
    if not n:
        return
    sql = re.sub(rf'^CREATE TABLE "?{table}"?', f"CREATE TABLE {table}_rebuild", sql, count=1)
    con.execute("BEGIN")
    try:
        con.execute(sql)
        con.execute(f"INSERT INTO {table}_rebuild SELECT * FROM {table}")
        con.execute(f"DROP TABLE {table}")
        con.execute(f"ALTER TABLE {table}_rebuild RENAME TO {table}")
        con.commit()
    except Exception:
        con.rollback()
        raise


def migrate(con: sqlite3.Connection) -> None:
    backfill_ask = False
    for table, cols in COLUMNS.items():
        have = {r[1] for r in con.execute(f"PRAGMA table_info({table})")}
        if not have:
            continue  # created below by TABLES, already with every column
        for name, ddl in cols:
            if name not in have:
                con.execute(f"ALTER TABLE {table} ADD COLUMN {name} {ddl}")
                if table == "connector_actions" and name == "source":
                    backfill_ask = True
    con.commit()
    for table in ("transactions", "recurring"):  # ids never come back, so Undo can always restore its own
        _autoincrement(con, table)
    con.executescript(TABLES)
    if backfill_ask:
        con.execute("UPDATE connector_actions SET source='ask' WHERE id IN ("
                    "SELECT j.value FROM assistant_proposals p, "
                    "json_each(CASE WHEN json_valid(p.before) THEN p.before END, '$.actions') j)")
    for key, name in PINNED.items():
        con.execute("INSERT OR IGNORE INTO settings SELECT ?, id FROM categories WHERE name=?", (key, name))
