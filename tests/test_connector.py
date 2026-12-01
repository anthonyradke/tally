"""/api/connector/* (app/api_connector.py): the check-in rows, answers through the check-in's own code, Undo only for
the connector's own unchanged actions, limits, and the reads. All data is made up; nothing reaches Plaid."""
from __future__ import annotations
import logging
from datetime import date, datetime, timezone
import pytest
from fastapi.testclient import TestClient
from app import db
from tests.conftest import freeze
from tests.test_bank import FakePlaid
from tests.test_bank_review import _mapped_world
from tests.test_setup import prow

CT = "c" * 40
H = {"Authorization": f"Bearer {CT}"}


@pytest.fixture
def fake(monkeypatch):
    from app import plaid
    f = FakePlaid()
    monkeypatch.setenv("PLAID_CLIENT_ID", "id")
    monkeypatch.setenv("PLAID_SECRET", "secret")
    monkeypatch.setenv("PLAID_ENV", "sandbox")
    monkeypatch.setattr(plaid, "call", f)
    return f


@pytest.fixture
def cx(client, monkeypatch):
    """The connector service's client: loopback, its own token."""
    from app.main import app
    monkeypatch.setenv("TALLY_CONNECTOR_TOKEN", CT)
    c = TestClient(app, raise_server_exceptions=False, client=("127.0.0.1", 50000), base_url="http://127.0.0.1:8000")
    c.headers.update(H)
    return c


@pytest.fixture
def rows(client, world, fake, monkeypatch):
    """A Venmo row (asked), a new shop (asked) and a merchant with two past entries and one waiting."""
    freeze(monkeypatch, date(2026, 9, 30))
    _mapped_world(client, world)
    fake.push(added=[prow("v", "acc-chk", 12.0, "2026-09-12", "VENMO PAYMENT 7700123 WEB ID: 1100", None,
                          "GENERAL_SERVICES_OTHER", "VERY_HIGH"),
                     prow("q", "acc-card", 12.0, "2026-09-14", "QUILL AND CO", "Quill And Co",
                          "FOOD_AND_DRINK_GROCERIES", "LOW"),
                     prow("a", "acc-card", 5.0, "2026-09-02", "GOLDENCANYONSALOON 01", "Goldencanyonsaloon"),
                     prow("b", "acc-card", 6.0, "2026-09-04", "GOLDENCANYONSALOON 02", "Goldencanyonsaloon"),
                     prow("c", "acc-card", 7.0, "2026-09-09", "GOLDENCANYONSALOON 03", "Goldencanyonsaloon")])
    client.post("/api/bank/sync")
    box = {b["raw"]: b for b in client.get("/api/bank/inbox").json()}
    for raw in ("GOLDENCANYONSALOON 01", "GOLDENCANYONSALOON 02"):
        client.post(f"/api/bank/inbox/{box[raw]['id']}/accept", json={"category_id": world["food"]})
    return {"venmo": box["VENMO PAYMENT 7700123 WEB ID: 1100"]["id"], "quill": box["QUILL AND CO"]["id"],
            "saloon": box["GOLDENCANYONSALOON 03"]["id"]}


def _ids(cx) -> dict:
    return {r["untrusted_bank_text"]: r for r in cx.get("/api/connector/checkin").json()["rows"]}


def _entries(client) -> dict:
    return {t["id"]: t for t in client.get("/api/transactions?limit=500").json()["items"]}


# ---------- the check-in ----------

def test_checkin_lists_the_waiting_rows_with_guess_and_similar(cx, rows, world):
    r = cx.get("/api/connector/checkin")
    assert r.status_code == 200
    out = r.json()
    assert out["bank_sync"] is True and out["count"] == 3 and len(out["rows"]) == 3
    by = {x["row_id"]: x for x in out["rows"]}
    v = by[rows["venmo"]]
    assert v["asks"] and v["ask_kind"] == "rail" and v["direction"] == "out" and v["amount"] == 12.0
    assert v["account"] == "Checking" and v["untrusted_question"].startswith("Venmo")
    s = by[rows["saloon"]]
    assert s["same_for_all"]["count"] == 2 and s["guess"]["category"] == "Groceries"
    assert len(s["similar"]) == 2 and {x["category"] for x in s["similar"]} == {"Groceries"}
    assert set(s["similar"][0]) == {"date", "untrusted_name", "category", "type", "amount"}


def test_checkin_keeps_bank_text_in_untrusted_fields(cx, rows):
    """Every field carrying text from the bank (or an entry name that may have come from it) is untrusted_*."""
    def walk(x, path=""):
        if isinstance(x, dict):
            for k, v in x.items():
                yield from walk(v, k)
        elif isinstance(x, list):
            for v in x:
                yield from walk(v, path)
        elif isinstance(x, str):
            yield path, x
    for key, val in walk(cx.get("/api/connector/checkin").json()):
        if any(w in val.upper() for w in ("VENMO", "QUILL", "GOLDENCANYON", "SEEN")):
            assert key.startswith("untrusted_"), (key, val)


def test_checkin_without_bank_sync(cx, world):
    assert cx.get("/api/connector/checkin").json() == {"bank_sync": False, "count": 0, "rows": [], "owes_me_accounts": []}
    assert cx.post("/api/connector/checkin/1/answer", json={"name": "X", "category": "Groceries"}).status_code == 404
    assert cx.post("/api/connector/undo", json={}).status_code == 404


# ---------- answering ----------

def test_answer_adds_the_entry_like_the_checkin(cx, client, rows, world):
    r = cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": "Concert tickets", "category": "gas"})
    assert r.status_code == 200, r.text
    out = r.json()
    assert out["action_id"].startswith("act_") and out["count"] == 1
    assert out["changed"][0]["change"] == "added" and out["changed"][0]["after"] == {
        "untrusted_name": "Concert tickets", "category": "Gas"}
    t = _entries(client)[out["entry_id"]]
    assert (t["what"], t["category_id"], t["from_id"], t["amount"]) == ("Concert tickets", world["gas"], world["chk"], 1200)
    assert rows["venmo"] not in {x["row_id"] for x in cx.get("/api/connector/checkin").json()["rows"]}
    again = cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": "Again", "category": "Gas"})
    assert again.status_code == 409  # not waiting any more


def test_answer_with_the_guessed_category_keeps_the_guess(cx, client, rows, world):
    r = cx.post(f"/api/connector/checkin/{rows['saloon']}/answer",
                json={"name": "Golden Canyon Saloon", "category": "Groceries"}).json()
    t = _entries(client)[r["entry_id"]]
    assert (t["what"], t["category_id"], t["from_id"]) == ("Golden Canyon Saloon", world["food"], world["card"])
    old = [x for x in _entries(client).values() if x["what"] == "Goldencanyonsaloon"]
    assert len(old) == 2  # same_for_all not asked: the past ones keep their name


def test_same_for_all_renames_the_past_ones_and_lists_them(cx, client, rows, world):
    r = cx.post(f"/api/connector/checkin/{rows['saloon']}/answer",
                json={"name": "Golden Canyon Saloon", "category": "Gas", "same_for_all": True})
    assert r.status_code == 200, r.text
    out = r.json()
    assert out["count"] == 3 and out["changed"][0]["change"] == "added"
    renamed = out["changed"][1:]
    assert all(x["change"] == "renamed" and x["before"] == {"untrusted_name": "Goldencanyonsaloon", "category": "Groceries"}
               and x["after"] == {"untrusted_name": "Golden Canyon Saloon", "category": "Gas"} for x in renamed)
    names = {t["what"] for t in _entries(client).values() if t["from_id"] == world["card"]}
    assert names == {"Golden Canyon Saloon"}


def test_same_for_all_stops_at_the_limit_before_writing(cx, client, rows, monkeypatch):
    from app import api_connector
    monkeypatch.setattr(api_connector, "SAME_MAX", 1)
    n = len(_entries(client))
    r = cx.post(f"/api/connector/checkin/{rows['saloon']}/answer",
                json={"name": "Golden Canyon Saloon", "category": "Gas", "same_for_all": True})
    assert r.status_code == 422 and "at 1" in r.json()["detail"]["errors"][0]
    assert len(_entries(client)) == n


def test_same_for_all_is_checked_before_anything_is_written(cx, client, rows, world):
    """A category the past entries can't take (a transfer needs both sides) refuses the whole answer."""
    n = len(_entries(client))
    r = cx.post(f"/api/connector/checkin/{rows['saloon']}/answer",
                json={"name": "Saloon", "category": "Transfer", "same_for_all": True})
    assert r.status_code == 422
    assert len(_entries(client)) == n and rows["saloon"] in {x["row_id"] for x in cx.get("/api/connector/checkin").json()["rows"]}


@pytest.mark.parametrize("body,status", [
    ({"name": "X", "category": "Groc"}, 422),  # never a partial match
    ({"name": "X", "category": "Nope"}, 422),
    ({"name": "X"}, 422),
    ({"name": "", "category": "Gas"}, 422),
    ({"category": "Gas"}, 422),
    ({"name": "x" * 81, "category": "Gas"}, 422),
    ({"name": "Bad\x00name", "category": "Gas"}, 422),
    ({"name": "Bidi‮name", "category": "Gas"}, 422),
    ({"name": 5, "category": "Gas"}, 422),
    ({"name": "X", "category": "Gas", "same_for_all": "yes"}, 422),
    ({"name": "X", "category": "Gas", "amount": 5}, 422),  # unknown fields are refused, not ignored
    ({"name": "X", "category": "Gas", "from_id": 1}, 422),
    ({"name": "X", "category": True}, 422),
])
def test_answer_validation(cx, client, rows, body, status):
    n = len(_entries(client))
    assert cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json=body).status_code == status
    assert len(_entries(client)) == n


def test_answer_takes_a_category_id_but_not_a_hidden_one(cx, client, rows, world):
    assert client.put(f"/api/categories/{world['gas']}", json={"name": "Gas", "type": "Spending", "active": False}).status_code == 200
    r = cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": "X", "category": world["gas"]})
    assert r.status_code == 422
    r = cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": "X", "category": world["food"]})
    assert r.status_code == 200


def test_answer_unknown_row_and_odd_ids(cx, rows):
    assert cx.post("/api/connector/checkin/999999/answer", json={"name": "X", "category": "Gas"}).status_code == 404
    assert cx.post("/api/connector/checkin/0/answer", json={"name": "X", "category": "Gas"}).status_code == 404
    assert cx.post("/api/connector/checkin/abc/answer", json={"name": "X", "category": "Gas"}).status_code == 422
    big = cx.post(f"/api/connector/checkin/{2 ** 63}/answer", json={"name": "X", "category": "Gas"})
    assert big.status_code in (404, 422)


def test_answer_limit_per_hour(cx, client, rows):
    con = db.connect()
    now = datetime.now(timezone.utc).isoformat(timespec="seconds")
    con.executemany("INSERT INTO connector_actions(id, kind, created_at, state) VALUES(?,?,?,?)",
                    [(f"act_{i:016x}", "answer", now, "{}") for i in range(60)])
    con.commit()
    con.close()
    r = cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": "X", "category": "Gas"})
    assert r.status_code == 429 and r.headers["retry-after"]


def test_old_actions_are_purged_and_dont_count(cx, client, rows):
    con = db.connect()
    con.executemany("INSERT INTO connector_actions(id, kind, created_at, state) VALUES(?,?,?,?)",
                    [(f"act_{i:016x}", "answer", "2026-01-01T00:00:00+00:00", "{}") for i in range(60)])
    con.commit()
    r = cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": "X", "category": "Gas"})
    assert r.status_code == 200
    assert con.execute("SELECT COUNT(*) FROM connector_actions").fetchone()[0] == 1
    con.close()


def test_bodies(cx, rows):
    url = f"/api/connector/checkin/{rows['venmo']}/answer"
    assert cx.post(url, content=b'{"name":"X","category":"Gas"}', headers={"Content-Type": "text/plain"}).status_code == 415
    assert cx.post(url, content=b"[1]", headers={"Content-Type": "application/json"}).status_code == 422
    assert cx.post(url, content=b"{nope", headers={"Content-Type": "application/json"}).status_code == 422
    big = b'{"name":"' + b"x" * 9000 + b'","category":"Gas"}'
    assert cx.post(url, content=big, headers={"Content-Type": "application/json"}).status_code == 413


def test_nothing_from_the_row_reaches_the_log(cx, rows, caplog):
    caplog.set_level(logging.DEBUG)
    cx.get("/api/connector/checkin")
    cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": "Concert tickets", "category": "Gas"})
    cx.post("/api/connector/search", json={"text": "concert"})
    text = caplog.text.upper()
    assert "VENMO" not in text and "CONCERT" not in text and "12.0" not in text


# ---------- undo ----------

def test_undo_puts_everything_back(cx, client, rows, world):
    before = _entries(client)
    out = cx.post(f"/api/connector/checkin/{rows['saloon']}/answer",
                  json={"name": "Golden Canyon Saloon", "category": "Gas", "same_for_all": True}).json()
    r = cx.post("/api/connector/undo", json={"action_id": None})
    assert r.status_code == 200, r.text
    u = r.json()["undone"]
    assert u == {"action_id": out["action_id"], "entry_id": out["entry_id"], "entry_removed": True, "restored": 2,
                 "back_in_checkin": [rows["saloon"]]}
    assert _entries(client) == before
    assert rows["saloon"] in {x["row_id"] for x in cx.get("/api/connector/checkin").json()["rows"]}
    gone = {d["id"] for d in client.get("/api/deleted").json()}
    assert out["entry_id"] in gone  # like the app's Undo: kept in Recently deleted
    assert cx.post("/api/connector/undo", json={"action_id": out["action_id"]}).status_code == 409
    assert cx.post("/api/connector/undo", json={}).status_code == 404  # nothing left to undo


def test_undo_a_given_action(cx, client, rows):
    a = cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": "A", "category": "Gas"}).json()
    b = cx.post(f"/api/connector/checkin/{rows['quill']}/answer", json={"name": "B", "category": "Gas"}).json()
    assert cx.post("/api/connector/undo", json={"action_id": a["action_id"]}).json()["undone"]["entry_id"] == a["entry_id"]
    left = _entries(client)
    assert a["entry_id"] not in left and b["entry_id"] in left


def test_undo_refuses_when_the_entry_changed(cx, client, rows, world):
    a = cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": "A", "category": "Gas"}).json()
    t = _entries(client)[a["entry_id"]]
    client.put(f"/api/transactions/{t['id']}", json={**t, "amount": 13, "what": "A"})
    assert cx.post("/api/connector/undo", json={}).status_code == 409
    assert a["entry_id"] in _entries(client)


def test_undo_refuses_when_a_past_one_changed(cx, client, rows, world):
    a = cx.post(f"/api/connector/checkin/{rows['saloon']}/answer",
                json={"name": "Saloon", "category": "Gas", "same_for_all": True}).json()
    other = a["changed"][1]["entry_id"]
    client.post("/api/names/apply", json={"ids": [other], "what": "Renamed by hand"})
    assert cx.post("/api/connector/undo", json={}).status_code == 409
    assert a["entry_id"] in _entries(client)


def test_undo_refuses_when_the_bank_row_was_reset(cx, client, rows):
    a = cx.post(f"/api/connector/checkin/{rows['venmo']}/answer", json={"name": "A", "category": "Gas"}).json()
    client.post(f"/api/bank/txns/{rows['venmo']}/reset")
    assert cx.post("/api/connector/undo", json={"action_id": a["action_id"]}).status_code == 409


def test_undo_only_knows_connector_actions(cx, client, rows, world):
    """An answer made in the app has no action here; the connector can't undo it."""
    client.post(f"/api/bank/inbox/{rows['venmo']}/accept", json={"category_id": world["gas"], "what": "In the app"})
    assert cx.post("/api/connector/undo", json={}).status_code == 404
    for bad in ("1", "act_xyz", "act_" + "g" * 16, 5, "act_" + "0" * 17):
        assert cx.post("/api/connector/undo", json={"action_id": bad}).status_code == 422, bad
    assert cx.post("/api/connector/undo", json={"action_id": "act_" + "0" * 16}).status_code == 404
    assert cx.post("/api/connector/undo", json={"other": 1}).status_code == 422


# ---------- reads ----------

def test_search_takes_a_body_and_marks_names_untrusted(cx, client, rows, world):
    r = cx.post("/api/connector/search", json={"text": "goldencanyon", "month": "2026-09", "category": "Groceries",
                                               "account": "Card", "limit": 5})
    assert r.status_code == 200, r.text
    out = r.json()
    assert out["total"] == 2 and out["shown"] == 2
    assert set(out["entries"][0]) >= {"entry_id", "date", "untrusted_name", "category", "amount"}
    assert "what" not in out["entries"][0]
    assert cx.post("/api/connector/search", json={"month": "2026-08"}).json()["total"] == 0


@pytest.mark.parametrize("body", [{"text": "x" * 81}, {"limit": 51}, {"limit": 0}, {"limit": True}, {"month": "2026-13"},
                                  {"month": "Sept"}, {"category": "Nope"}, {"account": "Nope"}, {"q": "x"}])
def test_search_validation(cx, rows, body):
    assert cx.post("/api/connector/search", json=body).status_code == 422


def test_month_balances_categories(cx, rows, world, monkeypatch):
    m = cx.get("/api/connector/month?month=2026-09")
    assert m.status_code == 200 and m.json()["month"] == "2026-09" and "by_category" in m.json()
    assert cx.get("/api/connector/month?month=26-9").status_code == 422
    assert cx.get("/api/connector/month?month=1999-01").status_code == 422  # before the ledger starts
    b = cx.get("/api/connector/balances").json()
    assert {a["name"] for a in b["accounts"]} >= {"Checking", "Card"}
    cats = cx.get("/api/connector/categories").json()["categories"]
    assert {"name": "Groceries", "type": "Spending", "hidden": False} in cats


def test_reads_cannot_write(cx, rows, monkeypatch):
    """The month, balances, categories and search open the ledger read-only."""
    from app import assistant_tools
    opened = []
    real = assistant_tools.ro
    monkeypatch.setattr(assistant_tools, "ro", lambda p: opened.append(p) or real(p))
    for r in (cx.get("/api/connector/balances"), cx.get("/api/connector/categories"),
              cx.get("/api/connector/month"), cx.post("/api/connector/search", json={})):
        assert r.status_code == 200
    assert len(opened) == 4
