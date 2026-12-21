"""End-to-end reliability contracts. All paths are temporary and every remote service is simulated."""
from __future__ import annotations

import asyncio
import inspect
import io
import json
import logging
import os
import sys
import threading
import time
import urllib.error
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from datetime import date, datetime, timedelta, timezone
from pathlib import Path

import pytest
from fastapi import HTTPException, Request

from app import (
    api, api_assistant, api_bank, api_files, assistant, assistant_checkin, assistant_tools, bank,
    bank_moves, bank_nameless, bank_status, bank_unclear, connector_auth, connector_log, connector_read,
    db, logos, main, owes, plaid, recurring, service,
)
from tests import test_assistant as ask_tests, test_bank, test_connector, test_webhook
from tests.conftest import freeze, txn
from tests.test_assistant_checkin import _card, _propose
from tests.test_bank import row

fake, linked = test_bank.fake, test_bank.linked
cx, rows = test_connector.cx, test_connector.rows
cli, hook_fake = ask_tests.cli, test_webhook.fake
DAY = "2026-09-10"


@pytest.mark.parametrize("replace", [True, False])
@pytest.mark.parametrize("legacy", [True, False])
def test_zero_hold_posts_for_real_money(client, linked, fake, replace, legacy):
    fake.push(added=[row("hold", "acc-card", 0, DAY, pending=True), row("zero", "acc-card", 0, DAY)])
    assert client.post("/api/bank/sync").is_success
    with closing(bank.connect()) as b:
        assert dict(b.execute("SELECT plaid_id,status FROM txns")) == {"hold": "new", "zero": "ignored"}
        if legacy:
            b.execute("UPDATE txns SET status='ignored',how='zero',decided_at='old' WHERE plaid_id='hold'")
            b.commit()
        if replace:
            fake.push(added=[row("post", "acc-card", 8.75, DAY, pending_id="hold")], removed=["hold"])
        else:
            fake.push(modified=[row("hold", "acc-card", 8.75, DAY)])
        assert client.post("/api/bank/sync").is_success
        assert tuple(b.execute("SELECT status,how,decided_at FROM txns WHERE amount=875").fetchone()) == (
            "new", None, None)
        [item] = client.get("/api/bank/inbox").json()
        assert item["amount"] == 875 and not item["pending"]


def test_reconciliation_matches_checkin_without_editing_history(client, linked, world, fake, monkeypatch):
    with closing(db.connect()) as con, closing(bank.connect()) as b:
        db.set_setting(con, "bank_auto", "1")
        con.commit()
        b.execute("UPDATE accounts SET anchor=1")
        b.commit()
        fake.push(added=[row("wait", "acc-chk", -2, DAY, "Unknown"), row("other", "acc-chk", 12, DAY, "Other"),
                         row("pend", "acc-chk", 6.5, DAY, pending=True), row("old", "acc-chk", 5, "2025-01-01")])
        assert client.post("/api/bank/sync").is_success
        expected = {"bank_current": 90000, "ledger_balance": 100000, "pending_total": 650,
                    "unreviewed_count": 2, "unreviewed_total": 1000}
        card = client.get("/api/cards").json()[str(world["chk"])]
        expected["balance_at"] = card["balance_at"]
        assert datetime.fromisoformat(card["balance_at"]).tzinfo
        account = client.get("/api/bank").json()["items"][0]["accounts"][0]
        assert expected.items() <= card.items() and expected.items() <= account.items()

        def failed(token):
            raise plaid.PlaidError("NETWORK", "offline")
        monkeypatch.setattr(plaid, "accounts", failed)
        b.execute("UPDATE accounts SET current=123,balance_at='stale'")
        b.commit()
        assert client.post("/api/bank/sync").is_success
        assert con.execute("SELECT start_balance FROM accounts WHERE id=?", (world["chk"],)).fetchone()[0] == 100000
        assert client.get("/api/cards").json()[str(world["chk"])]["balance_at"] == "stale"


def test_investment_setup_only_and_duplicate_names(client, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    fake.accounts = [{"account_id": f"i{i}", "type": "investment", "name": "Fund", "mask": "0001",
                      "balances": {"current": 42}} for i in range(3)]
    assert client.post("/api/bank/sandbox/connect").is_success
    accounts = client.get("/api/setup").json()["items"][0]["accounts"]
    result = client.post("/api/setup", json={"accounts": [{"id": x["id"]} for x in accounts]}).json()
    assert len({a["name"] for a in result["accounts"]}) == 3
    fake.accounts[0]["balances"]["current"] = 70
    assert client.post("/api/bank/sync").is_success
    card = client.get("/api/cards").json()[str(result["accounts"][0]["id"])]
    assert (card["bank_current"], card["ledger_balance"]) == (7000, 4200)


def test_connection_timeout_and_warm_path(monkeypatch):
    for module in (db, bank):
        with closing(module.connect()) as con:
            assert con.execute("PRAGMA busy_timeout").fetchone()[0] == 10000
    monkeypatch.setattr(bank, "SCHEMA", "invalid SQL")
    monkeypatch.setattr(bank, "_setup", None)
    with closing(bank.connect()) as con:
        assert con.execute("SELECT COUNT(*) FROM items").fetchone()[0] == 0


def test_sync_disconnect_and_independent_item_locks(client, linked, monkeypatch):
    entered, release = threading.Event(), threading.Event()
    with closing(bank.connect()) as b:
        b.execute("INSERT INTO items(item_id,access_token) VALUES('second','other')")
        b.commit()

    def sync(token, cursor):
        if token != "other":
            entered.set()
            assert release.wait(5)
        return {"next_cursor": "after"}

    def run(iid):
        with closing(bank.connect()) as b:
            return bank.sync_item(b, iid)

    monkeypatch.setattr(plaid, "sync", sync)
    with ThreadPoolExecutor(2) as pool:
        slow = pool.submit(run, 1)
        try:
            assert entered.wait(3)
            assert pool.submit(run, 2).result(timeout=3) == {}
            assert client.delete("/api/bank/items/1").status_code == 204
        finally:
            release.set()
        assert slow.result(timeout=3) == {}
    with closing(bank.connect()) as b:
        assert not b.execute("PRAGMA foreign_key_check").fetchall()
        assert not b.execute("SELECT 1 FROM accounts WHERE item_id=1").fetchone()


def test_public_token_replay_and_expiry(client, hook_fake, monkeypatch):
    api_bank.handle({"webhook_type": "LINK", "webhook_code": "ITEM_ADD_RESULT", "public_token": "public-a"})
    replay = client.post("/api/bank/connect", json={"public_token": "public-a"})
    assert replay.status_code == 201 and replay.json()["items"] == [1] and hook_fake.exchanged == 1
    monkeypatch.setattr(api_bank, "_TOKEN_LIMIT", 2)
    api_bank._remember("b", 2)
    api_bank._remember("c", 3)
    assert set(api_bank._used) == {"b", "c"}
    api_bank._used["b"] = (0, 2, False)
    with closing(bank.connect()) as b, closing(db.connect()) as con:
        api_bank.connect_tokens(b, con, [])
    assert set(api_bank._used) == {"c"}


def test_auth_errors_only_block_refresh(linked):
    with closing(bank.connect()) as b:
        for error, due in [("NETWORK", True), ("SYNC_FAILED", True), ("ITEM_LOGIN_REQUIRED", False)]:
            b.execute("UPDATE items SET error=?,refreshed_at=NULL", (error,))
            b.commit()
            assert bool(bank.claim_refresh(b, 600, skip_errors=True)) == due


@pytest.mark.parametrize("status, attempts", [(429, 3), (502, 3), (None, 3), (401, 1)])
def test_plaid_retries_only_transient_errors(status, attempts, monkeypatch):
    waits, calls = [], []
    monkeypatch.setenv("PLAID_CLIENT_ID", "test")
    monkeypatch.setenv("PLAID_SECRET", "test")
    monkeypatch.setattr(plaid.time, "sleep", waits.append)
    monkeypatch.setattr(plaid.random, "uniform", lambda a, b: 0.05)

    def offline(req, timeout):
        calls.append(req)
        if not status:
            raise TimeoutError
        raise urllib.error.HTTPError(req.full_url, status, "", {}, io.BytesIO(b"{}"))

    monkeypatch.setattr(plaid.urllib.request, "urlopen", offline)
    with pytest.raises(plaid.PlaidError):
        plaid.call("/accounts/get", {})
    assert len(calls) == attempts
    assert waits == ([0.30, 0.55] if attempts == 3 else [])


def test_plaid_user_failure_ttl_and_webhook_key_cache(hook_fake, monkeypatch):
    calls = []
    errors = iter(["NETWORK", "PRODUCT_NOT_ENABLED", "INVALID_REQUEST"])

    def create(_):
        calls.append(1)
        raise plaid.PlaidError(next(errors), "refused")

    monkeypatch.setattr(plaid, "create_user", create)
    with closing(bank.connect()) as b:
        assert bank.plaid_user(b) is None and not bank.get_meta(b, "plaid_user_failed")
        assert bank.plaid_user(b) is None and bank.plaid_user(b) is None and len(calls) == 2
        bank.set_meta(b, "plaid_user_failed", (datetime.now(timezone.utc) - timedelta(hours=25)).isoformat())
        assert bank.plaid_user(b) is None and len(calls) == 3 and bank.get_meta(b, "plaid_user_failed")
    first = plaid._key("abc")
    assert plaid._key("abc") is first and 3590 < plaid._keys["abc"][0] - time.monotonic() <= 3600
    plaid._keys["abc"] = (0, first)
    assert plaid._key("abc") is not first


def test_webhook_secret_and_query_are_hidden():
    args = ("client", "POST", "/api/bank/webhook/private-path?name=private-query", "1.1", 200)
    record = logging.LogRecord("access", 20, "", 1, "%s %s %s %s %d", args, None)
    assert main._NoQuery().filter(record)
    assert "private" not in record.getMessage() and "/api/bank/webhook/" in record.getMessage()


def test_merchant_tie_and_transfer_category(client, linked, world, fake):
    for name in ("Other Shop", "Paper Shop"):
        tid = client.post("/api/transactions", json=txn(world, what=name)).json()["id"]
    pay = client.post("/api/categories", json={"name": "Card Payment", "type": "Transfer"}).json()["id"]
    fake.push(added=[row("shop", "acc-card", 12.34, DAY, "PAPER SHOP", "Paper Shop"),
                     row("out", "acc-chk", 35, DAY, "CARD AUTOPAY"),
                     row("in", "acc-card", -35, DAY, "PAYMENT THANK YOU")])
    assert client.post("/api/bank/sync").is_success
    with closing(bank.connect()) as b:
        assert b.execute("SELECT txn_id FROM txns WHERE plaid_id='shop'").fetchone()[0] == tid
    item = next(i for i in client.get("/api/bank/inbox").json() if i["account_id"] == world["chk"])
    assert item["guess"]["category_id"] == pay
    made = client.post(f"/api/bank/inbox/{item['id']}/accept", json={"category_id": world["move"]}).json()
    assert (made["from_id"], made["to_id"]) == (world["chk"], world["card"])


def test_payment_rails_agree_on_apple_cash():
    r = {"merchant": None, "counterparty": None, "raw": "APPLE CASH PAYMENT", "amount": 123}
    assert bank_moves.app(r) and bank_unclear.rail(r) == "Apple Cash"
    assert bank_nameless.nameless(r) == "p2p" and owes.person_to_person(r)


def _events(response):
    parsed = []
    for message in response.text.strip().split("\n\n"):
        if message and not message.startswith(":"):
            fields = dict(line.split(": ", 1) for line in message.splitlines())
            parsed.append((int(fields["id"]), fields["event"], json.loads(fields["data"])))
    return parsed


def test_sse_resumes_and_done_follows_commit(client, cli, monkeypatch):
    saving, release = threading.Event(), threading.Event()

    def pause(job, final):
        saving.set()
        assert release.wait(5)
        api_assistant._finish(job, final)

    monkeypatch.setattr(assistant, "finish", pause)
    cli.queue.append(ask_tests.FakeProc(ask_tests.stream("Hello", {"kind": "names", "title": "Test"})))
    started = ask_tests.ask(client, "test")
    jid = started["job"]["id"]
    url = f"/api/assistant/jobs/{jid}"
    try:
        assert saving.wait(3)
        view = client.get(url).json()
        assert view["status"] == "running" and view["message_id"] is None
        assert not any(e.get("status") == "done" for e in view["events"] if e["kind"] == "status")

        async def live():
            stream = assistant.get(jid).stream(0)
            try:
                while True:
                    message = await asyncio.wait_for(anext(stream), timeout=1)
                    if "event: text" in message:
                        assert '"delta": "Hello"' in message
                        break
            finally:
                await stream.aclose()
        asyncio.run(live())
    finally:
        release.set()

    response = client.get(url + "/stream")
    assert response.headers["content-type"].startswith("text/event-stream")
    assert response.headers["cache-control"] == "no-cache" and response.headers["x-accel-buffering"] == "no"
    events = _events(response)
    assert [seq for seq, _, _ in events] == list(range(1, len(events) + 1))
    assert {kind for _, kind, _ in events} == {"work", "proposal", "text", "done"}
    assert events[-1][1] == "done" and events[-1][2]["message_id"]
    assert events[-1][0] == client.get(url).json()["seq"]
    assert all(seq == data["seq"] for seq, kind, data in events if kind == "work")
    assert events[-1][2]["message_id"] == client.get(
        f"/api/assistant/conversations/{started['conversation_id']}").json()["messages"][-1]["id"]
    assert _events(client.get(url + "/stream", headers={"Last-Event-ID": "2"})) == events[2:]
    assert client.get(url + "/stream", headers={"Last-Event-ID": str(len(events))}).text == ""
    assert [e["status"] for e in client.get(url, params={"after": view["seq"]}).json()["events"]] == ["done"]


def test_sse_reports_save_errors(client, cli, monkeypatch):
    def fail(*_):
        raise OSError
    monkeypatch.setattr(assistant, "finish", fail)
    cli.queue.append(ask_tests.FakeProc(ask_tests.stream("Hello")))
    jid = ask_tests.ask(client, "hello")["job"]["id"]
    events = _events(client.get(f"/api/assistant/jobs/{jid}/stream"))
    assert events[-1][1] == "error" and events[-1][2]["message_id"] is None
    assert all(kind != "done" for _, kind, _ in events)


def test_racing_chats_only_store_winning_question(client, cli, monkeypatch):
    barrier = threading.Barrier(2)
    original = assistant.busy

    def both_available():
        barrier.wait(timeout=3)
        return None

    monkeypatch.setattr(assistant, "busy", both_available)
    gate = threading.Event()
    cli.queue.append(ask_tests.FakeProc([], hold=gate))
    try:
        with ThreadPoolExecutor(2) as pool:
            replies = list(pool.map(lambda i: client.post("/api/assistant/chat", json={"message": str(i)}), [1, 2]))
        assert sorted(r.status_code for r in replies) == [200, 409]
        with closing(db.connect()) as con:
            assert con.execute("SELECT COUNT(*) FROM assistant_messages").fetchone()[0] == 1
            assert con.execute("SELECT COUNT(*) FROM assistant_conversations").fetchone()[0] == 1
    finally:
        monkeypatch.setattr(assistant, "busy", original)
        gate.set()
        assistant.shutdown()


def test_work_snapshots_while_stream_is_changing():
    job = assistant.Job("c")

    def write():
        for n in range(200):
            job.work.tool(str(n), "search_entries")
            job.work.tool_done(str(n))
            assistant.feed(job, {"type": "stream_event", "event": {"type": "content_block_delta",
                                                                   "delta": {"type": "text_delta", "text": "."}}})

    with ThreadPoolExecutor(2) as pool:
        writer = pool.submit(write)
        for _ in range(100):
            view = job.view()
            assert all(e["seq"] <= view["seq"] for e in view["events"])
            json.dumps(view)
        writer.result(timeout=3)
    assert job.text() == "." * 200 and len(job.work.tools()) == 200


def test_real_pipes_large_stderr_and_private_cwd(client, tmp_path, monkeypatch):
    monkeypatch.setattr(assistant, "unready", lambda: None)
    monkeypatch.setenv("TALLY_ASSISTANT_TIMEOUT", "5")
    script = """
import json, os, sys
sys.stderr.write("z" * 500000)
sys.stderr.flush()
print(json.dumps({"type":"result", "result":os.getcwd()}))
"""
    monkeypatch.setattr(assistant, "argv", lambda _: [sys.executable, "-c", script])
    processes = []
    real = assistant.spawn

    def spawn(args, env, cwd):
        assert Path(cwd).parent == tmp_path and Path(cwd).stat().st_mode & 0o777 == 0o700
        processes.append(real(args, env, cwd))
        return processes[-1]

    monkeypatch.setattr(assistant, "spawn", spawn)
    for _ in range(2):
        jid = ask_tests.ask(client, "test")["job"]["id"]
        job = ask_tests.wait(client, jid)
        assert job["status"] == "done" and not Path(job["text"]).exists()
        proc = processes[-1]
        assert proc.poll() == 0 and all(pipe.closed for pipe in (proc.stdin, proc.stdout, proc.stderr))
    assert len(processes) == 2


def test_shutdown_stops_an_unresponsive_cli(client, tmp_path, monkeypatch):
    ready = tmp_path / "ready"
    script = """
import signal, sys, time, pathlib
signal.signal(signal.SIGTERM, signal.SIG_IGN)
pathlib.Path(sys.argv[1]).touch()
time.sleep(20)
"""
    monkeypatch.setattr(assistant, "unready", lambda: None)
    monkeypatch.setattr(assistant, "argv", lambda _: [sys.executable, "-c", script, str(ready)])
    jid = ask_tests.ask(client, "stop")["job"]["id"]
    try:
        deadline = time.monotonic() + 4
        while not ready.exists() and time.monotonic() < deadline:
            time.sleep(0.01)
        assert ready.exists()
    finally:
        started = time.monotonic()
        assistant.shutdown()
    assert assistant.get(jid).view()["status"] == "stopped"
    if os.name == "posix":
        assert time.monotonic() - started >= 2


def test_ask_actions_are_durable_and_private_to_ask(client, cx, rows):
    first = cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": "One", "category": "Gas"}).json()
    card = _card(client, _propose(kind="answer_row", row_id=rows["quill"], what="Two", category="Gas"))
    aid = client.post("/api/assistant/apply", json=card).json()["before"]["actions"][0]
    with closing(db.connect()) as con:
        assert connector_log.answers_last_hour(con) == 1
        assert connector_log.find(con, None)["id"] == first["action_id"]
        assert cx.post("/api/connector/undo", json={"action_id": aid}).status_code == 404
        assert cx.post("/api/connector/undo", json={}).json()["undone"]["action_id"] == first["action_id"]
        con.execute("UPDATE connector_actions SET created_at='2000-01-01'")
        connector_log.purge(con)
        con.commit()
        assert con.execute("SELECT source FROM connector_actions").fetchall()[0][0] == "ask"
    assert client.post("/api/assistant/undo", json=card).json()["proposal"]["state"] == "undone"


def test_ask_batch_checks_every_entry_before_undo(rows):
    with closing(db.connect()) as con:
        actions = []
        for name in ("quill", "venmo"):
            card = assistant_checkin.propose_answer(con, "", rows[name], name, "Gas")
            before, _ = assistant_checkin.apply(con, card)
            actions.extend(before["actions"])
        con.execute("UPDATE transactions SET what='edited' WHERE what='quill'")
        con.commit()
        with pytest.raises(HTTPException) as refused:
            assistant_checkin.undo(con, {"actions": actions})
        assert refused.value.status_code == 409
        assert con.execute("SELECT COUNT(*) FROM connector_actions WHERE undone_at IS NOT NULL").fetchone()[0] == 0
        assert con.execute("SELECT 1 FROM transactions WHERE what='venmo'").fetchone()
        with closing(bank.connect()) as b:
            assert b.execute("SELECT status FROM txns WHERE id=?", (rows["venmo"],)).fetchone()[0] == "linked"


def test_checkin_validates_sides_amount_and_date(rows):
    args = {"kind": "answer_row", "row_id": rows["quill"], "what": "Test", "category": "Gas"}
    with pytest.raises(ValueError, match="another account"):
        _propose(**args, other_account="Savings")
    with closing(bank.connect()) as b:
        b.execute("UPDATE txns SET amount=0 WHERE id=?", (rows["quill"],))
        b.commit()
        with pytest.raises(ValueError, match="zero"):
            _propose(**args)
        b.execute("UPDATE txns SET amount=123,authorized_date='2099-01-01' WHERE id=?", (rows["quill"],))
        b.commit()
        with pytest.raises(ValueError, match="ten years"):
            _propose(**args)


def test_ask_targets_and_merchant_history(client, world):
    tid = client.post("/api/transactions", json=txn(world)).json()["id"]
    with closing(db.connect()) as con:
        assert assistant_tools.merchant_history(con, entry_id=tid)["count"] == 1
        con.execute("INSERT INTO categories(name,type) VALUES ('Gas stations','Spending')")
        con.commit()
        entry = {"what": "Test", "category": "Gas", "from": "Card", "amount": 2}
        make = lambda **changes: assistant_tools.propose_change(con, "add_entry", entry={**entry, **changes})
        assert make()["entry"]["category_id"] == world["gas"]
        with pytest.raises(ValueError, match="Ambiguous"):
            make(category="ga")
        con.execute("UPDATE categories SET active=0 WHERE id=?", (world["gas"],))
        con.execute("UPDATE accounts SET active=0 WHERE id=?", (world["card"],))
        with pytest.raises(ValueError, match="hidden"):
            make()
        with pytest.raises(ValueError, match="hidden"):
            make(category="Groceries")


def test_connector_reads_do_not_write_and_handle_old_bank_file(world, cx):
    request = Request({"type": "http", "client": ("::ffff:127.0.0.1", 1000)})
    assert connector_auth._loopback_addr(request)
    with closing(db.connect()) as con:
        version = con.execute("PRAGMA data_version").fetchone()[0]
        assert cx.get("/api/connector/categories").status_code == 200
        assert con.execute("PRAGMA data_version").fetchone()[0] == version
        Path(os.environ["TALLY_BANK_DB"]).write_bytes(b"invalid")
        assert connector_read.bank_texts(con, [1]) == {}


def test_bank_and_entry_text_is_cleaned(client, world, linked, fake, cx):
    dirty = "Example\u202e\u200bShop"
    fake.push(added=[row("new", "acc-card", 14, DAY, dirty, dirty)])
    assert client.post("/api/bank/sync").is_success
    with closing(bank.connect()) as b, closing(db.connect()) as con:
        b.execute("UPDATE items SET institution=?", (dirty,))
        b.commit()
        assert bank_status.status(b, service.load(con))["banks"][0]["untrusted_institution"] == "Example Shop"
        assert cx.get("/api/connector/checkin").json()["rows"][0]["untrusted_merchant"] == "Example Shop"
        assert connector_read.cap(dirty) == "Example Shop"
        tid = client.post("/api/transactions", json=txn(world, what=dirty)).json()["id"]
        assert assistant_tools.merchant_history(con, entry_id=tid)["names"] == ["Example Shop"]


@pytest.mark.parametrize("ip", ["127.0.0.1", "192.168.1.4", "169.254.169.254", "::1", "::ffff:127.0.0.1",
                                "fc00::1", "224.1.1.1", "240.0.0.1", "0.0.0.0"])
def test_logo_rejects_nonpublic_dns_answers(monkeypatch, ip):
    def lookup(host, port, **kw):
        return [(None, None, None, None, (addr, port)) for addr in ("8.8.8.8", ip)]

    monkeypatch.setattr(logos.socket, "getaddrinfo", lookup)
    monkeypatch.setattr(logos.socket, "create_connection", lambda *a, **kw: pytest.fail("opened a socket"))
    assert logos._get("https://merchant.example/logo") is None
    assert logos._get("http://merchant.example/logo") is None


def test_logo_redirect_rechecks_destination(monkeypatch):
    visited = []

    class Redirect(io.BytesIO):
        status = 302

        def getheader(self, name):
            return "https://private.example/logo"

    def request(self, *args, **kw):
        visited.append(self.host)
        if self.host == "private.example":
            self.connect()

    monkeypatch.setattr(logos._LogoConnection, "request", request)
    monkeypatch.setattr(logos._LogoConnection, "getresponse", lambda self: Redirect())
    monkeypatch.setattr(logos.socket, "getaddrinfo", lambda *a, **kw: [(None, None, None, None, ("127.0.0.1", 443))])
    monkeypatch.setattr(logos.socket, "create_connection", lambda *a, **kw: pytest.fail("opened a socket"))
    assert logos._get("https://shop.example/logo") is None
    assert visited == ["shop.example", "private.example"]


def test_logo_color_contract(client, world, linked):
    with closing(bank.connect()) as b:
        for color, wash in (("#000000", False), ("00A05A", True)):
            b.execute("UPDATE items SET color=?", (color,))
            b.commit()
            assert client.get("/api/logo/color", params={"account": world["card"]}).json() == {
                "color": "#" + color.lstrip("#"), "wash": wash}
    assert client.get("/api/logo/color?name=Unknown").json() == {"color": None, "wash": False}


def test_bootstrap_and_listing_skip_unneeded_work(client, world, monkeypatch):
    assert not any(inspect.iscoroutinefunction(fn) for fn in (api_files.upload_receipt, api_files.upload_art))
    client.post("/api/transactions", json=txn(world))
    unexpected = lambda *_: pytest.fail("unnecessary maintenance or balances")
    monkeypatch.setattr(recurring, "generate", unexpected)
    monkeypatch.setattr(main, "purge", unexpected)
    monkeypatch.setattr(main, "sweep", unexpected)
    with closing(assistant_tools.ledger()) as ro:
        assert api.bootstrap(ro)["accounts"]
    monkeypatch.setattr(service, "month_table", unexpected)
    assert client.get("/api/transactions?q=Market").json()["total"] == 1


def test_background_maintenance_generates_and_purges(world, monkeypatch):
    ran = []
    monkeypatch.setattr(main, "sweep", lambda con: ran.append(True))
    with closing(db.connect()) as con:
        con.execute("INSERT INTO recurring(label,category_id,from_account_id,amount,freq,next_date,horizon_days) "
                    "VALUES('Bill',?,?,123,'monthly',?,0)", (world["food"], world["chk"], date.today().isoformat()))
        con.execute("INSERT INTO deleted VALUES(123,'{}','2000-01-01')")
        con.commit()
        main._maintain()
        assert ran and not con.execute("SELECT 1 FROM deleted").fetchone()
        assert con.execute("SELECT amount FROM transactions").fetchone()[0] == 123


def test_insights_are_read_only_and_in_cents(client, world, monkeypatch):
    freeze(monkeypatch, date(2026, 12, 21))
    aid = client.post("/api/accounts", json={"name": "Test (owes me)", "kind": "cash"}).json()["id"]
    for m in range(8, 12):
        for d, name in [(1, "Monthly"), (2, "Another")]:
            client.post("/api/transactions", json=txn(world, date=f"2026-{m:02d}-{d:02d}", amount=10, what=name))
    client.post("/api/transactions", json=txn(world, date="2026-12-01", amount=10, what="Monthly"))
    client.post("/api/transactions", json=txn(world, date="2026-12-15", amount=130, what="Unusual"))
    client.post("/api/transactions", json=txn(world, "move", date="2026-12-14", to_id=aid, amount=22))
    with closing(assistant_tools.ledger()) as ro:
        assert api.highlights(ro)["owes"]
    result = client.get("/api/insights/highlights").json()
    assert set(result) == {"recurring", "notable", "owes"}
    monthly = next(x for x in result["recurring"] if x["name"] == "Monthly")
    assert monthly["usual_amount"] == 1000 and monthly["next_expected"] == "2027-01-01"
    assert {x["kind"] for x in result["notable"]} == {"large_charge", "running_ahead"}
    assert result["notable"][0]["amount"] == 13000
    assert result["owes"][0]["account_id"] == aid and result["owes"][0]["balance"] == 2200


def test_forgotten_zero_does_not_suppress_another_hold(client, linked, world, fake):
    with closing(bank.connect()) as b:
        b.execute("INSERT INTO forgotten VALUES(?,?,0,'Store')", (world["card"], DAY))
        b.commit()
        fake.push(added=[row("hold", "acc-card", 0, DAY, "Store", pending=True)])
        client.post("/api/bank/sync")
        fake.push(added=[row("posted", "acc-card", 3, DAY, "Store", pending_id="hold")])
        client.post("/api/bank/sync")
        assert b.execute("SELECT status FROM txns WHERE plaid_id='posted'").fetchone()[0] == "new"


def test_item_error_during_sync_survives_a_network_blip(linked, monkeypatch):
    def sync(*_):
        api_bank.handle({"webhook_type": "ITEM", "webhook_code": "ERROR", "item_id": "item-1",
                         "error": {"error_code": "ITEM_LOGIN_REQUIRED"}})
        return {"next_cursor": "2"}

    def fail(*_):
        raise plaid.PlaidError("NETWORK", "offline")

    with closing(bank.connect()) as b:
        monkeypatch.setattr(plaid, "sync", sync)
        bank.sync_item(b, 1)
        assert b.execute("SELECT error FROM items").fetchone()[0] == "ITEM_LOGIN_REQUIRED"
        monkeypatch.setattr(plaid, "sync", fail)
        with pytest.raises(plaid.PlaidError):
            bank.sync_item(b, 1)
        assert b.execute("SELECT error FROM items").fetchone()[0] == "ITEM_LOGIN_REQUIRED"


def test_an_unknown_account_with_failed_fetch_does_not_advance_cursor(linked, fake, monkeypatch):
    def unavailable(*_):
        raise plaid.PlaidError("NETWORK", "offline")
    fake.push(added=[row("new", "unknown", 1, DAY)])
    monkeypatch.setattr(plaid, "accounts", unavailable)
    with closing(bank.connect()) as b:
        before = b.execute("SELECT cursor FROM items").fetchone()[0]
        with pytest.raises(plaid.PlaidError, match="ACCOUNTS_UNAVAILABLE"):
            bank.sync_item(b, 1)
        assert b.execute("SELECT cursor FROM items").fetchone()[0] == before


def test_old_ask_actions_are_identified_during_migration():
    from app.migrate import migrate

    with closing(db.connect(":memory:")) as con:
        con.execute("ALTER TABLE connector_actions DROP COLUMN source")
        con.executemany("INSERT INTO connector_actions(id,kind,created_at,state) VALUES(?,'answer','2000','{}')",
                        [("old",), ("other",)])
        con.execute("INSERT INTO assistant_proposals(id,conversation_id,message_id,body,before,updated_at) "
                    "VALUES('card','conversation',1,'{}',?,'2000')", (json.dumps({"actions": ["old"]}),))
        con.commit()
        migrate(con)
        migrate(con)
        assert dict(con.execute("SELECT id,source FROM connector_actions")) == {"old": "ask", "other": "connector"}


def test_lifespan_starts_maintenance_and_shuts_down_ask(monkeypatch):
    started, stopped = threading.Event(), threading.Event()

    async def idle():
        await asyncio.Event().wait()

    monkeypatch.setattr(main, "sync_loop", idle)
    monkeypatch.setattr(main.tally_events, "loop", idle)
    monkeypatch.setattr(main, "_maintain", started.set)
    monkeypatch.setattr(assistant, "shutdown", stopped.set)

    async def check():
        async with main._lifespan(main.app):
            assert await asyncio.to_thread(started.wait, 3)
            assert not stopped.is_set()
        assert stopped.is_set()
    asyncio.run(check())


def test_sse_wakes_when_new_text_arrives_from_worker():
    job = assistant.Job("example")

    async def read():
        stream = job.stream(1)  # already received "running"
        try:
            pending = asyncio.create_task(anext(stream))
            await asyncio.sleep(0)
            assert not pending.done()
            await asyncio.to_thread(assistant.feed, job, {"type": "stream_event", "event": {
                "type": "content_block_delta", "delta": {"type": "text_delta", "text": "live"}}})
            assert "event: work" in await asyncio.wait_for(pending, 2)
            assert '"delta": "live"' in await asyncio.wait_for(anext(stream), 2)
        finally:
            await stream.aclose()
        assert not job._listeners

    asyncio.run(read())
