from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
from threading import Barrier

import pytest

from app import db
from app.api_goals import KEY

URL = "/api/goals"


def read(client):
    response = client.get(URL)
    assert response.is_success, response.text
    return response.json()


def write(client, action, status=200, **fields):
    before = read(client)
    response = client.post(URL, json={"version": before["version"], "action": action, **fields})
    assert response.status_code == status, response.text
    after = read(client)
    if status == 200:
        assert after == response.json()
        assert after["version"] != before["version"]
    else:
        assert after == before
    return after["goals"]


@pytest.fixture
def goal(client):
    assert read(client)["goals"] == []
    return write(client, "create", name="  Trip  ", target="25.10")[0]["id"]


def test_progress_history_and_privacy(client, world):
    before = client.get("/api/bootstrap").json()
    with closing(db.connect()) as con:
        assert not read(client)["goals"]
        assert not con.execute("SELECT 1 FROM settings WHERE key=?", (KEY,)).fetchone()
    created, = write(client, "create", name="  Trip  ", target="25.10")
    gid = created["id"]
    assert created == dict(id=gid, name="Trip", saved=0, target=2510, entries=[])
    first, = write(client, "allocate", id=gid, amount=".01")
    second, = write(client, "allocate", id=gid, amount=25.09)
    released, = write(client, "release", id=gid, amount=10)
    assert released["saved"] == 1510
    entries = released["entries"]
    assert [a["amount"] for a in entries] == [1, 2509, -1000]
    assert len({a["id"] for a in entries}) == 3 and all(a["at"] > 0 for a in entries)
    write(client, "undo", 409, id=gid, entry=entries[0]["id"])
    assert write(client, "undo", id=gid, entry=entries[2]["id"]) == [second]
    assert write(client, "undo", id=gid, entry=entries[1]["id"]) == [first]
    assert write(client, "undo", id=gid, entry=entries[0]["id"]) == [created]
    write(client, "undo", 409, id=gid, entry=entries[0]["id"])
    assert client.get("/api/bootstrap").json() == before
    assert KEY not in client.get("/api/admin").json()["settings"]
    assert client.put("/api/settings", json={KEY: "reset"}).status_code == 422
    with closing(db.connect()) as con:
        assert KEY not in db.public_settings(con)
        assert con.execute("SELECT count(*) FROM transactions").fetchone()[0] == 0


def test_edit_delete_and_target_limits(client, goal):
    _, other = write(client, "create", name="Roof", target=900)
    write(client, "create", 422, name="TRIP", target=1)
    write(client, "edit", 422, id=goal, target=1, name="roof")
    write(client, "release", 422, id=goal, amount="0.01")
    write(client, "allocate", 422, id=goal, amount="25.11")
    write(client, "allocate", id=goal, amount=25.10)
    write(client, "edit", 422, id=goal, target=25, name="Train")
    changed = write(client, "release", id=goal, amount=5)[0]
    edited, untouched = write(client, "edit", id=goal, name="Train", target=21)
    assert edited == {**changed, "name": "Train", "target": 2100}
    assert untouched == other
    write(client, "undo", 422, id=goal, entry=edited["entries"][-1]["id"])
    assert write(client, "delete", id=goal) == [other]
    write(client, "allocate", 404, id=goal, amount=5)


def test_empty_book_never_reuses_a_revision(client):
    version = read(client)["version"]
    created, = write(client, "create", name="Family 👨‍👧", target="2.03")
    assert write(client, "delete", id=created["id"]) == []
    write(client, "create", 409, version=version, name="Family 👨‍👧", target="2.03")


@pytest.mark.parametrize("amount", [None, True, False, 0, -1, "0.001", "1.005", "nan", "Infinity",
                                    "1e9", "$7", {}, [], "10000000000.01"])
def test_invalid_amounts(client, goal, amount):
    write(client, "create", 422, name="Roof", target=amount)
    write(client, "allocate", 422, id=goal, amount=amount)
    write(client, "release", 422, id=goal, amount=amount)


def test_invalid_requests(client, goal):
    for name in (None, 1, " ", "\u200d", "a\nb", "x" * 61):
        write(client, "create", 422, name=name, target=10)
    write(client, "deposit", 422, id=goal, amount=10)
    assert client.post(URL, json={"action": "delete", "id": goal}).status_code == 409
    assert client.post(URL, content="{}").status_code == 415


def test_simultaneous_writes_and_old_retries(client, goal):
    request = dict(version=read(client)["version"], action="allocate", id=goal, amount="2.95")
    barrier = Barrier(2)

    def allocate():
        barrier.wait(timeout=5)
        return client.post(URL, json=request).status_code

    with ThreadPoolExecutor(2) as workers:
        responses = [workers.submit(allocate) for _ in range(2)]
        assert sorted(r.result() for r in responses) == [200, 409]
    saved, = read(client)["goals"]
    assert saved["saved"] == 295 and len(saved["entries"]) == 1
    write(client, "undo", id=goal, entry=saved["entries"][0]["id"])
    assert client.post(URL, json=request).status_code == 409
    assert read(client)["goals"][0]["saved"] == 0
