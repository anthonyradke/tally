"""Phone build reminders (app/app_seen.py): the app's version and build id, recorded per build after the login check,
written atomically, at most once a minute unless something is new, and never anything else."""
from __future__ import annotations
import json
import os
import pytest
from app import app_seen

APP = {"X-Tally-App-Version": "4.9.0", "X-Tally-Build": "20261201T183012Z"}


@pytest.fixture
def seen_file(tmp_path, monkeypatch):
    p = tmp_path / "app-seen.json"
    monkeypatch.setenv("TALLY_APP_SEEN", str(p))
    return p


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


def test_default_path_is_next_to_the_database(client, tmp_path, monkeypatch):
    monkeypatch.delenv("TALLY_APP_SEEN", raising=False)
    client.get("/api/bootstrap", headers=APP)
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
def test_odd_headers_are_ignored(client, seen_file, headers):
    assert client.get("/api/bootstrap", headers=headers).status_code == 200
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
        app_seen.seen("4.9.0", f"b{i}", now=2000.0 + i)
    assert len(_read(seen_file)["builds"]) <= app_seen.KEEP + 1


def test_nothing_but_versions_and_times(client, world, seen_file):
    from tests.conftest import txn
    client.post("/api/transactions", json=txn(world, what="Secret Shop", amount=987.65), headers=APP)
    text = seen_file.read_text()
    assert "Secret" not in text and "987" not in text
