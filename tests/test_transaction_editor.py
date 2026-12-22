"""Activity editor, split and offline integrity checks using disposable ledgers."""
from contextlib import closing
from datetime import date

import pytest

from app import bank, db, service
from .conftest import freeze, txn

TX = "/api/transactions"


def restore(client, *rows):
    return client.post(TX + "/restore", json={"rows": [{**r, "amount": r["amount"] / 100} for r in rows]})


def split(client, world, entry):
    person = client.post("/api/accounts", json={"name": "Friend (owes me)", "kind": "cash"}).json()["id"]
    result = client.post(f"{TX}/{entry['id']}/split", json={"people": [person], "category_id": world["move"],
                         "expected_revision": entry["revision"], "expected_cents": entry["amount"]})
    assert result.status_code == 200, result.text
    return result.json()


def test_stale_edit_after_split(client, world):
    body = txn(world, amount=20, tags=["trip"])
    original = client.post(TX, json=body).json()
    url = f"{TX}/{original['id']}"
    first, second = split(client, world, original)
    for guard in ({"split_group": None}, {"expected_revision": original["revision"]}, {"expected_cents": 2000},
                  {"expected_split_group": None}, {}):
        assert client.put(url, json={**body, "note": "stale", **guard}).status_code == 409
    assert client.get(url).json() == first
    edit = txn(world, amount=10, note="fresh", expected_revision=first["revision"])
    edited = client.put(url, json=edit).json()
    assert edited["tags"] == ["trip"] and edited["split_group"] == second["split_group"]
    assert edited["revision"] != first["revision"]
    assert client.put(url, json=edit).status_code == 409
    assert client.get(TX).json()["sum"] == 2000


@pytest.mark.parametrize("replace", [False, True])
def test_edit_and_undo_rule_and_similar_entries(client, world, replace):
    if replace:
        client.post("/api/rules", json={"match_type": "contains", "pattern": "market", "what": "Old",
                                        "auto_file": False, "enabled": False})
    original = client.post(TX, json=txn(world, tags=["old"])).json()
    other = client.post(TX, json=txn(world, amount=-1)).json()
    before = client.get("/api/rules").json()
    url = f"{TX}/{original['id']}"
    body = txn(world, what="Shop", category_id=world["gas"], remember=True, others=[other["id"]],
               expected_revision=original["revision"], amount=55, note="edited")
    changed = client.post(url + "/edit", json=body)
    assert changed.status_code == 200, changed.text
    result = changed.json()
    assert result["count"] == 2 and result["entry"]["amount"] == 5500
    assert {x["what"] for x in client.get(TX).json()["items"]} == {"Shop"}
    current = client.get("/api/rules").json()
    assert len(current) == 1 and current[0]["what"] == "Shop"
    token = {"undo": result["undo"]}
    assert client.post(url + "/undo-edit", json=token).json()["entry"] == original
    assert client.get(TX).json()["items"] == [other, original]
    assert client.get("/api/rules").json() == before
    assert client.post(url + "/undo-edit", json=token).status_code == 409


def test_undo_checks_every_part_before_commit(client, world):
    original, other = [client.post(TX, json=txn(world)).json() for _ in range(2)]
    url = f"{TX}/{original['id']}"
    body = txn(world, what="New", others=[other["id"]], remember=True, expected_revision=original["revision"])
    assert client.post(url + "/edit", json={**body, "amount": 0}).status_code == 422
    assert client.get(TX).json()["items"] == [other, original]
    edit = client.post(url + "/edit", json=body).json()
    client.put(f"{TX}/{other['id']}", json=txn(world, what="Later"))
    assert client.post(url + "/undo-edit", json={"undo": edit["undo"]}).status_code == 409
    assert client.get(url).json() == edit["entry"]
    assert len(client.get("/api/rules").json()) == 1


def test_undo_respects_subsequent_rule_changes(client, world):
    original = client.post(TX, json=txn(world)).json()
    url = f"{TX}/{original['id']}"
    body = txn(world, what="Shop", remember=True, expected_revision=original["revision"])
    edit = client.post(url + "/edit", json=body).json()
    rule = client.get("/api/rules").json()[0]
    assert client.put(f"/api/rules/{rule['id']}", json={"what": "Later"}).is_success
    assert client.post(url + "/undo-edit", json={"undo": edit["undo"]}).status_code == 409
    assert client.get(url).json() == edit["entry"]
    assert client.get("/api/rules").json()[0]["what"] == "Later"


def test_failed_receipt_writes_leave_the_old_file(client, world, tmp_path):
    tid = client.post(TX, json=txn(world)).json()["id"]
    url = f"{TX}/{tid}/receipt"
    upload = lambda: client.post(url, files={"file": ("r.pdf", b"%PDF-1.7", "application/pdf")})
    original = upload().json()["receipt"]
    with closing(db.connect()) as con:
        con.execute("CREATE TRIGGER fail_receipt BEFORE UPDATE OF receipt ON transactions "
                    "BEGIN SELECT RAISE(ABORT,'write failed'); END")
        con.commit()
    assert upload().is_error
    assert client.delete(url).is_error
    assert client.get(f"{TX}/{tid}").json()["receipt"] == original
    assert [p.name for p in (tmp_path / "receipts").iterdir()] == [original]


@pytest.mark.parametrize("multiple", [False, True])
def test_outbox_delete_undo_and_forget(client, world, multiple):
    body = {"client_id": "offline-123"}
    if multiple:
        body["lines"] = [txn(world, date="2026-10-01"), txn(world)]
    else:
        body.update(txn(world))
    send = lambda: client.post(TX + ("/split" if multiple else ""), json=body)
    result = send().json()
    first = result[0] if multiple else result
    url = f"{TX}/{first['id']}"
    client.delete(url)
    assert send().status_code == 410
    assert "offline-123" not in client.get("/api/bootstrap").text + client.get("/api/admin").text
    assert restore(client, first).status_code == 201
    assert send().json() == result
    client.delete(url)
    client.delete("/api/deleted")
    assert send().status_code == 410
    assert restore(client, first).status_code == 409


@pytest.mark.parametrize("entity,field", [("accounts", "from_id"), ("categories", "category_id")])
def test_historical_ids_are_not_reused(client, world, entity, field):
    url = "/api/" + entity
    attrs = {"kind": "cash"} if field == "from_id" else {"type": "Spending"}
    create = lambda name: client.post(url, json={"name": name, **attrs}).json()["id"]
    old = create("First")
    body = txn(world, **{field: old})
    entry = client.post(TX, json=body).json()
    client.delete(f"{TX}/{entry['id']}")
    assert client.delete(f"{url}/{old}").status_code == 204
    assert create("Second") > old
    assert restore(client, entry).status_code == 422
    assert client.post(TX, json={**body, "client_id": "late-12345"}).status_code == 422


def mapped(account, tid=None, how="auto"):
    with closing(bank.connect()) as b:
        b.execute("INSERT INTO items(item_id,access_token,institution) VALUES('i','t','Example')")
        b.execute("INSERT INTO accounts(item_id,plaid_id,name,type,tally_account_id) VALUES(1,'a','Card','credit',?)",
                  (account,))
        if tid:
            b.execute("INSERT INTO txns(plaid_id,account_id,date,raw,amount,status,txn_id,how) "
                      "VALUES('p',1,'2026-09-10','Market',2000,'linked',?,?)", (tid, how))
        b.commit()


def test_mapped_delete_refused(client, world):
    mapped(world["card"])
    assert client.delete(f"/api/accounts/{world['card']}").status_code == 409
    assert client.put(f"/api/accounts/{world['card']}", json={"name": "Card", "kind": "cash"}).status_code == 409


def test_restore_rejects_retyped_account(client, world):
    entry = client.post(TX, json=txn(world)).json()
    client.delete(f"{TX}/{entry['id']}")
    assert client.put(f"/api/accounts/{world['card']}", json={"name": "Card", "kind": "cash"}).is_success
    assert restore(client, entry).status_code == 422


@pytest.mark.parametrize("how", ["accepted", "auto"])
def test_linked_split_delete_restore(client, world, how):
    entry = client.post(TX, json=txn(world, amount=20)).json()
    tid = entry["id"]
    mapped(world["card"], tid, how)
    assert client.put(f"{TX}/{tid}", json=txn(world, amount=-20)).status_code == 422
    assert client.post(TX + "/bulk", json={"action": "account", "ids": [tid], "side": "from",
                                          "account_id": world["chk"]}).status_code == 422
    first, second = split(client, world, entry)
    assert client.delete(f"{TX}/{second['id']}").status_code == 409
    deleted = client.post(TX + "/bulk", json={"action": "delete", "ids": [tid, second["id"]]}).json()
    with closing(bank.connect()) as b, closing(db.connect()) as con:
        bank.link(b, service.load(con))
        assert restore(client, first).status_code == 409
        assert restore(client, *deleted["deleted"]).status_code == 201
        bank.link(b, service.load(con))
        assert tuple(b.execute("SELECT status,txn_id FROM txns").fetchone()) == ("linked", first["id"])


def test_daily_refunds_and_type_safety(client, world, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 15))
    for kind in ("move", "in", "save", "loan"):
        assert client.post(TX, json=txn(world, kind, amount=-2)).status_code == 422
    for amount in (9, -2, -3):
        client.post(TX, json=txn(world, amount=amount))
    client.post(TX, json=txn(world, date="2026-09-16", amount=-7))
    ledger = client.get("/api/bootstrap").json()
    assert ledger["daily"] == {"2026-09-10": {str(world["food"]): 400}}
    assert ledger["daily_refunds"] == {"2026-09-10": {str(world["food"]): 500}}


def test_search_filters_and_stable_paging(client, world):
    for day, amount in [(12, 10), (10, -10), (11, 8), (13, 2)]:
        client.post(TX, json=txn(world, date=f"2026-09-{day}", tags=["trip"], amount=amount))
    client.post(TX, json=txn(world, amount=50, tags=["trip"], from_id=world["chk"]))
    params = {"accounts": f"{world['card']},{world['sav']}", "type": "Spending,Money in",
              "sort": "amount", "start": "2026-09-10", "end": "2026-09-13", "limit": 1}
    for q in ("#trip >5", "#trip >5 market"):
        pages = [client.get(TX, params={**params, "q": q, "offset": i}).json() for i in range(4)]
        assert all(p["total"] == 3 and p["by_type"] == {"Spending": 800} for p in pages)
        assert [t["date"] for p in pages for t in p["items"]] == ["2026-09-12", "2026-09-10", "2026-09-11"]
