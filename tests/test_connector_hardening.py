"""4.9.1 hardening of /api/connector/*: search that can't read notes or tags, the hourly request limit, visible text
only, categories that fit the row's direction, answers and undos that land whole or not at all, a case-blind
`bearer`, and an access log without query strings. All data is made up."""
from __future__ import annotations
import logging
from datetime import datetime, timedelta, timezone
import pytest
from fastapi.testclient import TestClient
from app import connector_log, db
from tests.conftest import txn
from tests import test_connector as base
from tests.test_connector import CT, _entries
from tests.test_setup import prow

cx, fake, rows = base.cx, base.fake, base.rows  # the connector tests' fixtures


# ---------- search: names, categories and accounts only ----------

def test_search_never_matches_notes_or_tags(cx, client, rows, world):
    client.post("/api/transactions", json=txn(world, what="Market", note="zebracode", tags="hiddentag", date="2026-09-20"))
    assert client.get("/api/transactions?q=zebracode").json()["total"] == 1  # the app's own search still does
    assert client.get("/api/transactions?q=hiddentag").json()["total"] == 1
    for text in ("zebracode", "hiddentag", "zebra"):
        out = cx.post("/api/connector/search", json={"text": text}).json()
        assert out["total"] == 0 and out["entries"] == [], text
    assert cx.post("/api/connector/search", json={"text": "market"}).json()["total"] == 1
    assert cx.post("/api/connector/search", json={"text": "groceries"}).json()["total"] >= 1  # category
    assert cx.post("/api/connector/search", json={"text": "#hiddentag"}).status_code == 422  # no tag shortcut


# ---------- the hourly request limit ----------

def test_requests_are_limited_per_hour_and_answers_count(cx, rows):
    con = db.connect()
    now = datetime.now(timezone.utc)
    con.executemany("INSERT INTO connector_hits(at) VALUES(?)",
                    [((now - timedelta(minutes=30)).isoformat(timespec="seconds"),)] * (connector_log.REQUESTS_PER_HOUR - 1))
    con.commit()
    assert cx.get("/api/connector/categories").status_code == 200  # the 600th
    for r in (cx.get("/api/connector/categories"), cx.get("/api/connector/recurring"), cx.get("/api/connector/owed"),
              cx.post("/api/connector/search", json={}), cx.get("/api/connector/checkin"),
              cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": "X", "category": "Gas"}),
              cx.post("/api/connector/undo", json={})):
        assert r.status_code == 429, r.url
        assert 1700 <= int(r.headers["retry-after"]) <= 1802  # until the oldest is an hour old
    assert con.execute("SELECT COUNT(*) FROM connector_hits").fetchone()[0] == connector_log.REQUESTS_PER_HOUR
    # An hour on, they drop out.
    con.execute("UPDATE connector_hits SET at=?", ((now - timedelta(hours=2)).isoformat(timespec="seconds"),))
    con.commit()
    con.close()
    assert cx.get("/api/connector/categories").status_code == 200


def test_refused_requests_are_not_counted(cx, client, rows, monkeypatch):
    bad = TestClient(cx.app, raise_server_exceptions=False, client=("127.0.0.1", 50000),
                     base_url="http://127.0.0.1:8000")
    for _ in range(3):
        assert bad.get("/api/connector/categories", headers={"Authorization": "Bearer " + "d" * 40}).status_code == 401
    con = db.connect()
    assert con.execute("SELECT COUNT(*) FROM connector_hits").fetchone()[0] == 0
    con.close()


# ---------- visible text only ----------

@pytest.mark.parametrize("name", [
    "Bidi⁦name", "Bidi‮name", "Zero​width", "Word⁠joiner", "Soft­hyphen", "Privateuse",
    "Unassigned\U000e0080", "Tag\U000e0041chars", "BOM﻿", "Lone‍", "‍Start", "Arabic؜mark",
])
def test_invisible_characters_are_refused(cx, client, rows, name):
    n = len(_entries(client))
    r = cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": name, "category": "Gas"})
    assert r.status_code == 422, name
    assert len(_entries(client)) == n
    assert cx.post("/api/connector/search", json={"text": name}).status_code == 422


def test_text_is_nfc_and_emoji_sequences_pass(cx, client, rows):
    r = cx.post(f"/api/connector/checkin/{rows['venmo']}/answer",
                json={"name": "Café \U0001f469‍\U0001f373", "category": "Gas"})
    assert r.status_code == 200, r.text
    assert _entries(client)[r.json()["entry_id"]]["what"] == "Café \U0001f469‍\U0001f373"


def test_text_rule_covers_every_text_input(cx, rows):
    assert cx.post("/api/connector/search", json={"category": "Gas​"}).status_code == 422
    assert cx.post("/api/connector/search", json={"account": "Card‮"}).status_code == 422
    assert cx.get("/api/connector/month?month=2026-09%E2%80%8B").status_code == 422
    r = cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"lent_to": "Pat​ (owes me)"})
    assert r.status_code == 422


# ---------- the category must fit the row's direction ----------

def test_money_out_cant_be_filed_as_income_or_a_transfer(cx, client, rows, world):
    n = len(_entries(client))
    for cat in ("Paycheck", world["pay"], "Transfer"):
        r = cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": "X", "category": cat})
        assert r.status_code == 422 and "app" in r.json()["detail"]["errors"][0], cat
    assert len(_entries(client)) == n
    for cat in ("Gas", "Roth IRA"):  # spending and saving fit money going out
        r = cx.post(f"/api/connector/checkin/{rows['quill' if cat == 'Gas' else 'venmo']}/answer",
                    json={"name": "X", "category": cat})
        assert r.status_code == 200, (cat, r.text)


def test_money_in_takes_income_or_a_refund(cx, client, rows, world, fake):
    fake.push(added=[prow("pay", "acc-chk", -40.0, "2026-09-20", "ACME PAYROLL"),
                     prow("ref", "acc-card", -9.0, "2026-09-21", "QUILL AND CO REFUND", "Quill And Co")])
    client.post("/api/bank/sync")
    by = {x["untrusted_bank_text"]: x for x in cx.get("/api/connector/checkin").json()["rows"]}
    pay, ref = by["ACME PAYROLL"]["row_id"], by["QUILL AND CO REFUND"]["row_id"]
    for cat in ("Roth IRA", "Loan payment", "Transfer"):
        assert cx.post(f"/api/connector/checkin/{pay}/answer", json={"name": "X", "category": cat}).status_code == 422
    assert cx.post(f"/api/connector/checkin/{pay}/answer", json={"name": "Pay", "category": "Paycheck"}).status_code == 200
    r = cx.post(f"/api/connector/checkin/{ref}/answer", json={"name": "Refund", "category": "Groceries"})
    assert r.status_code == 200, r.text
    assert _entries(client)[r.json()["entry_id"]]["amount"] < 0  # a refund in a Spending category


# ---------- answers and undos land whole ----------

def _counts():
    con = db.connect()
    out = (con.execute("SELECT COUNT(*) FROM transactions").fetchone()[0],
           con.execute("SELECT COUNT(*) FROM connector_actions").fetchone()[0],
           sorted(tuple(r) for r in con.execute("SELECT id, what, category_id FROM transactions")))
    con.close()
    return out


def test_an_answer_that_fails_midway_writes_nothing(cx, client, rows, world, monkeypatch):
    from app import names
    before = _counts()
    def boom(*a, **kw):
        raise RuntimeError("disk went away")
    monkeypatch.setattr(names, "apply", boom)
    r = cx.post(f"/api/connector/checkin/{rows['saloon']}/answer",
                json={"name": "Saloon", "category": "Gas", "same_for_all": True})
    assert r.status_code == 500
    assert _counts() == before
    assert rows["saloon"] in {x["row_id"] for x in cx.get("/api/connector/checkin").json()["rows"]}


def test_a_failed_bank_commit_is_counted_and_logged(cx, client, rows, monkeypatch, caplog):
    """The ledger commits first; if the bank's commit then fails, the action is kept as `answer_partial`: counted
    toward the hour's answers, logged without contents, and never what a bare Undo picks."""
    from app import api_connector
    armed = []
    real_bank, real_record = api_connector._bank, connector_log.record

    class Shy:
        """The bank connection, whose commit fails once the answer's ledger side is recorded."""
        def __init__(self, b):
            self._b = b

        def __getattr__(self, k):
            return getattr(self._b, k)

        def commit(self):
            if armed:
                raise OSError("bank disk full")
            self._b.commit()
    monkeypatch.setattr(api_connector, "_bank", lambda: Shy(real_bank()))
    monkeypatch.setattr(connector_log, "record", lambda *a: armed.append(1) or real_record(*a))
    caplog.set_level(logging.INFO, logger="tally.connector")
    r = cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": "Concert", "category": "Gas"})
    assert r.status_code == 503, r.text
    con = db.connect()
    assert [x[0] for x in con.execute("SELECT kind FROM connector_actions")] == ["answer_partial"]
    assert connector_log.answers_last_hour(con) == 1
    con.close()
    assert "bank row not marked" in caplog.text and "CONCERT" not in caplog.text.upper()
    monkeypatch.setattr(api_connector, "_bank", real_bank)
    assert cx.post("/api/connector/undo", json={}).status_code == 404  # a partial answer is never "the last one"


def test_answers_are_logged_without_contents(cx, rows, caplog):
    caplog.set_level(logging.INFO, logger="tally.connector")
    a = cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": "Concert", "category": "Gas"}).json()
    cx.post("/api/connector/undo", json={})
    assert f"connector answer {a['action_id']}" in caplog.text and f"connector undo {a['action_id']}" in caplog.text
    assert "CONCERT" not in caplog.text.upper() and "VENMO" not in caplog.text.upper()


def test_an_undo_that_fails_midway_changes_nothing(cx, client, rows, monkeypatch):
    from app import api_bank
    a = cx.post(f"/api/connector/checkin/{rows['saloon']}/answer",
                json={"name": "Saloon", "category": "Gas", "same_for_all": True}).json()
    before = _counts()
    def boom(*x, **kw):
        raise RuntimeError("bank went away")
    real = api_bank.unlink
    monkeypatch.setattr(api_bank, "unlink", boom)  # after the renames and the delete, before the commit
    assert cx.post("/api/connector/undo", json={}).status_code == 500
    assert _counts() == before
    monkeypatch.setattr(api_bank, "unlink", real)
    assert cx.post("/api/connector/undo", json={"action_id": a["action_id"]}).status_code == 200  # still whole


# ---------- bearer in any case, and no query strings in the access log ----------

def test_connector_token_refused_elsewhere_whatever_the_scheme_case(cx, client, world):
    local = TestClient(cx.app, raise_server_exceptions=False, client=("127.0.0.1", 50000),
                       base_url="http://127.0.0.1:8000")
    for scheme in ("bearer", "BEARER", "Bearer", "bEaReR"):
        h = {"Authorization": f"{scheme} {CT}"}
        assert local.get("/api/bootstrap", headers=h).status_code == 403, scheme
        assert local.get("/api/connector/categories", headers=h).status_code == 200, scheme


def test_access_log_drops_query_strings():
    from app import main  # noqa: F401  (adds the filter)
    rec = logging.LogRecord("uvicorn.access", logging.INFO, __file__, 1, '%s - "%s %s HTTP/%s" %d',
                            ("127.0.0.1:5", "GET", "/api/transactions?q=secret+shop&limit=5", "1.1", 200), None)
    for f in logging.getLogger("uvicorn.access").filters:
        f.filter(rec)
    assert rec.getMessage() == '127.0.0.1:5 - "GET /api/transactions HTTP/1.1" 200'
    plain = logging.LogRecord("uvicorn.access", logging.INFO, __file__, 1, '%s - "%s %s HTTP/%s" %d',
                              ("127.0.0.1:5", "GET", "/api/health", "1.1", 200), None)
    for f in logging.getLogger("uvicorn.access").filters:
        f.filter(plain)
    assert plain.getMessage() == '127.0.0.1:5 - "GET /api/health HTTP/1.1" 200'
