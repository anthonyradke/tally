"""4.9.2: a dry run of a connector answer (the exact past entries "same for all" would change, and a hash of the
whole plan, with nothing written), and `expect_hash`, which refuses a real answer whose plan no longer matches.
All data is made up."""
from __future__ import annotations
from datetime import datetime, timezone
import pytest
from app import db
from tests import test_connector as base
from tests.test_connector import _entries

cx, fake, rows = base.cx, base.fake, base.rows  # the connector tests' fixtures

SAME = {"name": "Golden Canyon Saloon", "category": "Gas", "same_for_all": True}


def _actions() -> int:
    con = db.connect()
    try:
        return con.execute("SELECT COUNT(*) FROM connector_actions").fetchone()[0]
    finally:
        con.close()


def test_dry_run_names_the_entries_and_writes_nothing(cx, client, rows):
    before = _entries(client)
    r = cx.post(f"/api/connector/checkin/{rows['saloon']}/answer", json={**SAME, "dry_run": True})
    assert r.status_code == 200, r.text
    out = r.json()
    saloons = sorted(t["id"] for t in before.values() if t["what"] == "Goldencanyonsaloon")
    assert out["dry_run"] is True and out["row_id"] == rows["saloon"]
    assert out["entry_ids"] == saloons and out["count"] == 2
    assert out["name"] == "Golden Canyon Saloon" and out["category"] == "Gas"
    assert len(out["plan_hash"]) == 64
    assert _entries(client) == before and _actions() == 0
    assert rows["saloon"] in {x["row_id"] for x in cx.get("/api/connector/checkin").json()["rows"]}
    again = cx.post(f"/api/connector/checkin/{rows['saloon']}/answer", json={**SAME, "dry_run": True}).json()
    assert again["plan_hash"] == out["plan_hash"]  # the same plan hashes the same
    other = cx.post(f"/api/connector/checkin/{rows['saloon']}/answer",
                    json={**SAME, "name": "Saloon", "dry_run": True}).json()
    assert other["plan_hash"] != out["plan_hash"]  # and a different answer differently


def test_dry_run_runs_every_check_an_answer_runs(cx, rows):
    r = cx.post(f"/api/connector/checkin/{rows['saloon']}/answer",
                json={"name": "Saloon", "category": "Transfer", "same_for_all": True, "dry_run": True})
    assert r.status_code == 422
    assert cx.post("/api/connector/checkin/999999/answer", json={**SAME, "dry_run": True}).status_code == 404


def test_dry_run_does_not_count_as_an_answer(cx, rows):
    con = db.connect()
    now = datetime.now(timezone.utc).isoformat(timespec="seconds")
    con.executemany("INSERT INTO connector_actions(id, kind, created_at, state) VALUES(?,?,?,?)",
                    [(f"act_{i:016x}", "answer", now, "{}") for i in range(60)])
    con.commit()
    con.close()
    assert cx.post(f"/api/connector/checkin/{rows['saloon']}/answer", json={**SAME, "dry_run": True}).status_code == 200
    assert cx.post(f"/api/connector/checkin/{rows['saloon']}/answer", json=SAME).status_code == 429


def test_dry_run_counts_toward_the_request_limit(cx, rows, monkeypatch):
    from app import connector_log
    monkeypatch.setattr(connector_log, "REQUESTS_PER_HOUR", 2)
    con = db.connect()
    con.execute("DELETE FROM connector_hits")
    con.commit()
    con.close()
    url = f"/api/connector/checkin/{rows['saloon']}/answer"
    assert cx.post(url, json={**SAME, "dry_run": True}).status_code == 200
    assert cx.post(url, json={**SAME, "dry_run": True}).status_code == 200
    assert cx.post(url, json={**SAME, "dry_run": True}).status_code == 429


def test_expect_hash_applies_only_the_previewed_plan(cx, client, rows):
    url = f"/api/connector/checkin/{rows['saloon']}/answer"
    plan = cx.post(url, json={**SAME, "dry_run": True}).json()
    r = cx.post(url, json={**SAME, "expect_hash": plan["plan_hash"]})
    assert r.status_code == 200, r.text
    renamed = sorted(x["entry_id"] for x in r.json()["changed"] if x["change"] == "renamed")
    assert renamed == plan["entry_ids"]


def test_expect_hash_refuses_when_the_set_changed(cx, client, rows):
    url = f"/api/connector/checkin/{rows['saloon']}/answer"
    plan = cx.post(url, json={**SAME, "dry_run": True}).json()
    client.delete(f"/api/transactions/{plan['entry_ids'][0]}")  # one past entry goes away in the app
    before = _entries(client)
    r = cx.post(url, json={**SAME, "expect_hash": plan["plan_hash"]})
    assert r.status_code == 409 and "dry run" in r.json()["detail"]["errors"][0]
    assert _entries(client) == before and _actions() == 0
    fresh = cx.post(url, json={**SAME, "dry_run": True}).json()
    assert fresh["count"] == 1
    assert cx.post(url, json={**SAME, "expect_hash": fresh["plan_hash"]}).status_code == 200


def test_expect_hash_refuses_another_answer(cx, client, rows):
    url = f"/api/connector/checkin/{rows['saloon']}/answer"
    plan = cx.post(url, json={**SAME, "dry_run": True}).json()
    assert cx.post(url, json={**SAME, "category": "Groceries", "expect_hash": plan["plan_hash"]}).status_code == 409
    assert _actions() == 0


@pytest.mark.parametrize("extra", [
    {"dry_run": "yes"},
    {"dry_run": 1},
    {"expect_hash": "abc"},
    {"expect_hash": "G" * 64},
    {"expect_hash": 5},
    {"dry_run": True, "expect_hash": "a" * 64},
])
def test_dry_run_and_expect_hash_validation(cx, client, rows, extra):
    n = len(_entries(client))
    assert cx.post(f"/api/connector/checkin/{rows['saloon']}/answer", json={**SAME, **extra}).status_code == 422
    assert len(_entries(client)) == n
