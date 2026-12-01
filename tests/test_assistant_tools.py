"""Ask's read-only ledger tools and the MCP server that serves them, against a made-up ledger."""
from __future__ import annotations
import io
import json
import sqlite3
import pytest

from app import assistant_mcp as mcp, assistant_tools as tools
from tests.conftest import freeze, txn


@pytest.fixture
def ledger(client, world, monkeypatch):
    from datetime import date
    freeze(monkeypatch, date(2026, 10, 20))
    post = lambda **kw: client.post("/api/transactions", json=txn(world, **kw)).json()["id"]
    ids = {"a": post(what="Market", amount=50, date="2026-09-05"),
           "b": post(what="Market", amount=30, date="2026-10-03"),
           "c": post(what="Gas Stop", amount=40, category_id=world["gas"], date="2026-10-04"),
           "pay": post(kind="in", amount=2000, date="2026-10-01")}
    con = tools.ledger()
    yield con, ids
    con.close()


def test_connection_is_read_only(ledger):
    con, _ = ledger
    with pytest.raises(sqlite3.OperationalError):
        con.execute("UPDATE transactions SET what='x'")


def test_search_entries(ledger):
    con, ids = ledger
    r = tools.search_entries(con, text="market")
    assert r["total"] == 2 and r["sum"] == 80 and [e["id"] for e in r["entries"]] == [ids["b"], ids["a"]]
    assert r["entries"][0] == {"id": ids["b"], "date": "2026-10-03", "what": "Market", "category": "Groceries",
                               "type": "Spending", "from": "Card", "to": None, "amount": 30.0}
    assert tools.search_entries(con, category="gas")["total"] == 1
    assert tools.search_entries(con, type="Money in", start="2026-10-01")["sum"] == 2000
    assert tools.search_entries(con, min_amount=45)["total"] == 2
    assert tools.search_entries(con, limit=1)["shown"] == 1
    with pytest.raises(ValueError, match="No category"):
        tools.search_entries(con, category="Nope")


def test_month_summary_uses_engine_figures(ledger):
    con, _ = ledger
    m = tools.month_summary(con, "2026-10")
    assert m["spent"] == 70 and m["money_in"] == 2000 and m["left_over"] == 1930 and m["through"] == "2026-10-20"
    assert m["last_month"]["spent"] == 50 and m["last_month"]["spent_by_same_day"] == 50
    assert {c["category"]: c["spent"] for c in m["by_category"]} == {"Groceries": 30, "Gas": 40}
    assert tools.month_summary(con)["month"] == "2026-10"
    with pytest.raises(ValueError):
        tools.month_summary(con, "1990-01")


def test_lists_and_merchant_history(ledger):
    con, ids = ledger
    accts = {a["name"]: a for a in tools.list_accounts(con)["accounts"]}
    assert accts["Card"]["balance"] == 120 and accts["Checking"]["kind"] == "cash"
    cats = {c["name"]: c for c in tools.list_categories(con)["categories"]}
    assert cats["Gas"]["this_month"] == 40 and cats["Paycheck"]["type"] == "Money in"
    h = tools.merchant_history(con, "market")
    assert h["count"] == 2 and h["total"] == 80 and [m["month"] for m in h["by_month"]] == ["2026-09", "2026-10"]
    assert tools.merchant_history(con, "", entry_id=ids["a"])["count"] == 2  # same name, same category


def test_propose_change_checks_like_the_routes(ledger, world):
    con, ids = ledger
    p = tools.propose_change(con, "edit_entries", ids=[ids["a"], ids["b"]], what="Corner Market", summary="tidy")
    assert p["kind"] == "names" and p["ids"] == [ids["a"], ids["b"]] and p["what"] == "Corner Market" and p["count"] == 2
    assert p["title"] == "Rename to Corner Market"
    p = tools.propose_change(con, "rename_merchant", entry_id=ids["a"], category="Gas")
    assert p["ids"] == [ids["a"], ids["b"]] and p["category_id"] == world["gas"]
    with pytest.raises(ValueError, match="Can't move"):  # spending into a Money in category
        tools.propose_change(con, "edit_entries", ids=[ids["a"]], category="Paycheck")
    with pytest.raises(ValueError, match="gone"):
        tools.propose_change(con, "edit_entries", ids=[999], what="x")
    a = tools.propose_change(con, "add_entry", entry={"what": "Tea", "category": "Groceries", "from": "Card",
                                                      "amount": 3})
    assert a["kind"] == "add" and a["entry"]["from_id"] == world["card"] and a["entry"]["date"] == "2026-10-20"
    with pytest.raises(ValueError, match="From is required"):
        tools.propose_change(con, "add_entry", entry={"what": "Tea", "category": "Groceries", "to": "Card", "amount": 3})
    with pytest.raises(ValueError, match="starts counting"):
        tools.propose_change(con, "add_entry", entry={"what": "Tea", "category": "Groceries", "from": "Card",
                                                      "amount": 3, "date": "2020-01-01"})
    assert con.execute("SELECT COUNT(*) FROM transactions").fetchone()[0] == 4  # nothing written


def test_mcp_server_speaks_json_rpc(ledger):
    msgs = [{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
            {"jsonrpc": "2.0", "method": "notifications/initialized"},
            {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
            {"jsonrpc": "2.0", "id": 3, "method": "tools/call",
             "params": {"name": "search_entries", "arguments": {"text": "market"}}},
            {"jsonrpc": "2.0", "id": 4, "method": "tools/call",
             "params": {"name": "propose_change", "arguments": {"kind": "edit_entries", "ids": [999], "what": "x"}}},
            {"jsonrpc": "2.0", "id": 5, "method": "nope"}]
    out = io.StringIO()
    mcp.serve(io.StringIO("\n".join(json.dumps(m) for m in msgs) + "\nnot json\n"), out)
    replies = [json.loads(x) for x in out.getvalue().splitlines()]
    assert [r["id"] for r in replies] == [1, 2, 3, 4, 5, None]  # the notification gets no answer
    assert replies[0]["result"]["serverInfo"]["name"] == "tally"
    assert {t["name"] for t in replies[1]["result"]["tools"]} == set(mcp.FUNCS)
    assert json.loads(replies[2]["result"]["content"][0]["text"])["total"] == 2
    assert replies[3]["result"]["isError"] is True and "gone" in replies[3]["result"]["content"][0]["text"]
    assert replies[4]["error"]["code"] == -32601 and replies[5]["error"]["code"] == -32700
