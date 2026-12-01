"""Phone build reminders (app/app_seen.py): the app's version and build id, recorded per build after the login check,
written atomically, at most once a minute unless something is new, and never anything else. Only requests the app's
token let in count (4.9.1): never Plaid's public webhook, never a server without a token."""
from __future__ import annotations
import json
import os
import pytest
from app import app_seen

APP = {"X-Tally-App-Version": "4.9.0", "X-Tally-Build": "20261201T183012Z"}
TOKEN = {"Authorization": "Bearer s3cret"}


@pytest.fixture
def seen_file(tmp_path, monkeypatch):
    p = tmp_path / "app-seen.json"
    monkeypatch.setenv("TALLY_APP_SEEN", str(p))
    return p


@pytest.fixture
def token(monkeypatch):
    monkeypatch.setenv("TALLY_TOKEN", "s3cret")


def _read(p):
    return json.loads(p.read_text())


def test_records_the_build_on_an_authenticated_request(client, seen_file, monkeypatch):
    monkeypatch.setenv("TALLY_TOKEN", "s3cret")
    assert client.get("/api/bootstrap", headers=APP).status_code == 401
    assert not seen_file.exists()  # refused requests aren't recorded
    assert client.get("/api/bootstrap", headers={**APP, "Authorization": "Bearer s3cret"}).status_code == 200
    data = _read(seen_file)
    assert data["schema"] == 1 and data["latest"]["version"] == "4.9.0"
    b = data["builds"][0]
    assert set(b) == {"build_id", "version", "first_seen", "last_seen"} and b["build_id"] == "20261201T183012Z"
    assert oct(os.stat(seen_file).st_mode & 0o777) == "0o644"
    assert [f for f in os.listdir(seen_file.parent) if f.startswith(".app-seen-")] == []


def test_default_path_is_next_to_the_database(client, tmp_path, monkeypatch, token):
    monkeypatch.delenv("TALLY_APP_SEEN", raising=False)
    client.get("/api/bootstrap", headers={**APP, **TOKEN})
    assert os.path.exists(os.path.join(os.path.dirname(os.environ["TALLY_DB"]), "app-seen.json"))


@pytest.mark.parametrize("headers", [
    {"X-Tally-App-Version": "4.9.0"},
    {"X-Tally-Build": "20261201T183012Z"},
    {"X-Tally-App-Version": "latest", "X-Tally-Build": "b1"},
    {"X-Tally-App-Version": "4.9", "X-Tally-Build": "b1"},
    {"X-Tally-App-Version": "4.9.0", "X-Tally-Build": "b" * 41},
    {"X-Tally-App-Version": "4.9.0", "X-Tally-Build": "../../etc"},
    {"X-Tally-App-Version": "4.9.0", "X-Tally-Build": "a b"},
    {"X-Tally-App-Version": "4.9.0; rm", "X-Tally-Build": "b1"},
    {"X-Tally-App-Version": "4.9.0", "X-Tally-Build": "-b1"},
])
def test_odd_headers_are_ignored(client, seen_file, headers, token):
    assert client.get("/api/bootstrap", headers={**headers, **TOKEN}).status_code == 200
    assert not seen_file.exists()


def test_connector_requests_are_not_recorded(client, seen_file, monkeypatch):
    from fastapi.testclient import TestClient
    from app.main import app
    client.get("/api/bootstrap")  # makes the database
    monkeypatch.setenv("TALLY_CONNECTOR_TOKEN", "c" * 40)
    local = TestClient(app, client=("127.0.0.1", 1), base_url="http://127.0.0.1:8000")
    r = local.get("/api/connector/categories", headers={**APP, "Authorization": "Bearer " + "c" * 40})
    assert r.status_code == 200
    assert not seen_file.exists()


def test_writes_on_change_and_at_most_once_a_minute(seen_file):
    assert app_seen.seen("4.9.0", "b1", now=1000.0)
    first = _read(seen_file)["builds"][0]["first_seen"]
    assert not app_seen.seen("4.9.0", "b1", now=1010.0)  # nothing new, under a minute
    assert app_seen.seen("4.9.0", "b2", now=1020.0)  # a new build is written at once
    assert app_seen.seen("4.9.1", "b2", now=1021.0)  # so is a new version
    assert app_seen.seen("4.9.0", "b1", now=1090.0)  # a minute on: last_seen moves
    data = _read(seen_file)
    assert {b["build_id"] for b in data["builds"]} == {"b1", "b2"}
    assert next(b for b in data["builds"] if b["build_id"] == "b1")["first_seen"] == first
    assert data["latest"]["build_id"] == "b1"


def test_keeps_the_newest_builds_and_survives_a_bad_file(seen_file, monkeypatch):
    seen_file.write_text("{not json")
    monkeypatch.setattr(app_seen, "_state", {"path": None, "builds": {}, "written": 0.0})
    for i in range(app_seen.KEEP + 5):
        app_seen.seen("4.9.0", f"b{i}", now=2000.0 + i * 3600)  # an hour apart: under the new-build cap
    assert len(_read(seen_file)["builds"]) <= app_seen.KEEP + 1


def test_nothing_but_versions_and_times(client, world, seen_file, token):
    from tests.conftest import txn
    client.post("/api/transactions", json=txn(world, what="Secret Shop", amount=987.65), headers={**APP, **TOKEN})
    text = seen_file.read_text()
    assert "Secret" not in text and "987" not in text


# ---------- 4.9.1: only the app's own login, a cap on new builds, a sturdy reader ----------

def test_nothing_is_recorded_without_an_app_token(client, seen_file):
    """With TALLY_TOKEN unset the API is open, but nobody is known to be the app: nothing is recorded."""
    assert client.get("/api/bootstrap", headers=APP).status_code == 200
    assert not seen_file.exists()


def test_the_public_webhook_never_records(client, seen_file, token):
    """Plaid's webhook passes auth.refuse without a token (it has its own secret and Plaid's signature) and sits on a
    public Funnel: whatever path or headers it carries, it must not write the file."""
    for i in range(10):
        hdr = {"X-Tally-App-Version": "9.9.9", "X-Tally-Build": f"fake{i}", "X-Forwarded-For": "203.0.113.7"}
        client.post(f"/api/bank/webhook/guess{i}", json={"webhook_type": "TRANSACTIONS"}, headers=hdr)
    assert not seen_file.exists()
    assert client.get("/api/bootstrap", headers={**APP, **TOKEN}).status_code == 200
    assert [b["build_id"] for b in _read(seen_file)["builds"]] == [APP["X-Tally-Build"]]


def test_new_builds_are_capped_per_hour(seen_file):
    for i in range(app_seen.NEW_PER_HOUR):
        assert app_seen.seen("4.9.0", f"n{i}", now=5000.0 + i)
    assert not app_seen.seen("4.9.0", "one-too-many", now=5010.0)
    assert "one-too-many" not in seen_file.read_text()
    assert app_seen.seen("4.9.0", "n0", now=5070.0)  # known builds still update
    assert app_seen.seen("4.9.0", "next-hour", now=5000.0 + 3601)


def test_a_malformed_file_is_read_field_by_field(seen_file, monkeypatch):
    seen_file.write_text(json.dumps({"builds": [
        {"build_id": "good", "version": "4.9.0", "first_seen": "2026-12-01T00:00:00+00:00",
         "last_seen": "2026-12-01T00:00:00+00:00", "extra": "x" * 50},
        {"build_id": "noversion", "first_seen": "2026-12-01T00:00:00+00:00", "last_seen": "2026-12-01T00:00:00+00:00"},
        {"build_id": "badtime", "version": "4.9.0", "first_seen": 5, "last_seen": None},
        {"build_id": "../x", "version": "4.9.0", "first_seen": "2026-12-01T00:00:00+00:00",
         "last_seen": "2026-12-01T00:00:00+00:00"},
        "nope", None, 7]}))
    monkeypatch.setattr(app_seen, "_state", {"path": None, "builds": {}, "written": 0.0})
    assert app_seen.seen("4.9.1", "fresh", now=9000.0)
    data = _read(seen_file)
    assert {b["build_id"] for b in data["builds"]} == {"good", "fresh"}
    assert all(set(b) == {"build_id", "version", "first_seen", "last_seen"} for b in data["builds"])


def test_note_never_raises(seen_file, monkeypatch):
    def boom(*a, **kw):
        raise RuntimeError("anything at all")
    monkeypatch.setattr(app_seen, "seen", boom)
    app_seen.note("4.9.0", "b1")  # logged, not raised


def test_the_write_runs_off_the_event_loop(client, seen_file, token, monkeypatch):
    import asyncio
    from app import main
    calls = []
    real = asyncio.to_thread

    async def spy(fn, *a, **kw):
        calls.append(fn)
        return await real(fn, *a, **kw)
    monkeypatch.setattr(main.asyncio, "to_thread", spy)
    assert client.get("/api/bootstrap", headers={**APP, **TOKEN}).status_code == 200
    assert app_seen.note in calls and seen_file.exists()
