"""Merchant instructions, all-or-nothing review and adoption of an existing offline bank."""
from contextlib import closing
from datetime import date

import pytest

from app import bank, db, provenance, rules
from app.engine import Txn
from app.migrate import migrate
from tests import test_bank, test_setup
from tests.conftest import freeze, txn

fake, linked = test_bank.fake, test_bank.linked
INBOX = "/api/bank/inbox"
RULES = "/api/rules"
BASE = {"match_type": "key", "pattern": "m:Sweetgreen", "what": "Lunch"}


def post(client, path, **data):
    result = client.post(path, json=data)
    assert result.is_success, result.text
    return result.json()


def feed(client, fake, *rows):
    fake.push(added=list(rows))
    return post(client, "/api/bank/sync")


def charge(i, amount=10, merchant="Sweetgreen", **options):
    return test_bank.row(str(i), "acc-card", amount, "2026-09-21", merchant.upper() + " 123", merchant, **options)


def test_matchers():
    row = {"entity": "ShopID", "merchant": "Sweetgreen", "raw": "TST* Lunch Bar 442"}
    rule = dict(BASE, account_id=3, min_cents=500, max_cents=800)
    for key in ("e:SHOPID", "shopid", "sweetgreen", "M:sweetgreen", "r:lunch bar", "d:lunch bar"):
        assert rules.match_bank_row(dict(rule, pattern=key), row, 3, -500)
    for pattern in ("Green", "TST*", "442"):
        assert rules.match_bank_row(dict(rule, match_type="contains", pattern=pattern), row, 3, 800)
    for aid, amount in [(1, 650), (3, 499), (3, -801)]:
        assert not rules.match_bank_row(rule, row, aid, amount)
    entry = Txn(1, date.today(), "Old shop", 2, 1, 3, 650)
    assert rules.match_txn(rule, entry, [row])
    assert rules.match_txn(dict(rule, match_type="contains", pattern="OLD"), entry, [])
    assert not rules.match_txn(dict(rule, account_id=4), entry, [row])


def test_crud_priority_and_scope(client, world):
    with closing(db.connect()) as con:
        migrate(con)
        migrate(con)
    one = post(client, RULES, **BASE)
    assert client.post(RULES, json=dict(BASE, pattern="M:SWEETGREEN", what="Salad")).status_code == 409
    assert client.get(RULES).json()[0]["what"] == "Lunch"
    scoped = post(client, RULES, **BASE, account_id=world["card"], category_id=world["food"], priority=2)
    another = post(client, RULES, **BASE, min_cents=800, priority=2)
    items = client.get(RULES).json()
    assert [x["id"] for x in items] == [scoped["id"], another["id"], one["id"]]
    assert items[0]["account_name"] == "Card" and items[0]["category_name"] == "Groceries"
    url = f"{RULES}/{scoped['id']}"
    assert client.put(url, json={"account_id": None}).status_code == 409
    assert client.put(url, json={"enabled": False}).json()["enabled"] == 0
    with closing(db.connect()) as con:
        assert rules.best_rule(con, dict(merchant="Sweetgreen", raw="", entity=None), world["card"], 900)["id"] == another["id"]
    assert client.delete(url).is_success and client.delete(url).status_code == 404


@pytest.mark.parametrize("bad", [dict(pattern=" "), dict(what=None), dict(match_type="regex"), dict(category_id=999),
                                 dict(account_id=999), dict(min_cents=-1), dict(min_cents=2, max_cents=1),
                                 dict(auto_file="no"), dict(max_cents=0.5)])
def test_invalid(client, bad):
    assert client.post(RULES, json={**BASE, **bad}).status_code == 422
    assert not client.get(RULES).json()


def test_rule_before_history_and_ask(client, world, linked, fake):
    feed(client, fake, charge(1), charge(2))
    ids = client.get(INBOX + "/groups").json()[0]["ids"]
    post(client, INBOX + "/batch", ids=ids, action="add", what="Old", category_id=world["gas"])
    with closing(db.connect()) as con:
        db.set_setting(con, "bank_auto", "1")
        con.commit()
    rule = post(client, RULES, **BASE, category_id=world["food"])
    assert feed(client, fake, charge(3, 20))["added"] == 1
    with closing(bank.connect()) as b:
        assert b.execute("SELECT how FROM txns WHERE plaid_id='3'").fetchone()[0] == "rule"
    assert client.get("/api/bank/recent").json()[0]["what"] == "Lunch"
    assert client.put(f"{RULES}/{rule['id']}", json={"auto_file": False}).is_success
    assert feed(client, fake, charge(4, 30))["added"] == 0
    g = client.get(INBOX).json()[0]["guess"]
    assert g["unclear"] and g["source"] == "rule" and g["what"] == "Lunch" and g["category_id"] == world["food"]
    assert client.get(RULES).json()[0]["match_count"] == 3


def test_groups_atomicity_and_generic_safety(client, world, linked, fake):
    feed(client, fake, charge(1), charge(2, 11), charge(3, -10), charge(4, pending=True),
         *(test_bank.row(str(i), "acc-card", 6, "2026-09-20", name)
           for i, name in enumerate(["VENMO", "VENMO", "ZELLE", "CHECK 1001", "CHECK 1002", "APPLE PAY"], 5)))
    groups = client.get(INBOX + "/groups").json()
    assert len(groups) == 8 and len(client.get(INBOX).json()) == 10
    assert all(g["count"] == 1 and g["group_key"] == f"row:{g['ids'][0]}" for g in groups[2:])
    two = next(g for g in groups if g["count"] == 2)
    assert two["kind"] == "outflow" and two["total_cents"] == 2100 and len(two["rows"]) == 2
    ids = two["ids"]
    for invalid in [ids + [3], ids + [4], ids + [999], [1, 1], [5, 6]]:
        assert client.post(INBOX + "/batch", json={"ids": invalid, "action": "skip"}).status_code in (409, 422)
    for category in ("move", "pay"):
        assert client.post(INBOX + "/batch", json=dict(ids=ids, action="add", category_id=world[category],
                                                        save_rule=True)).status_code == 422
    assert not client.get(RULES).json() and not client.get("/api/transactions").json()["items"]
    done = post(client, INBOX + "/batch", ids=ids, action="add", what="Green", category_id=world["food"], save_rule=True)
    assert done["count"] == len(done["created_ids"]) == 2 and done["rule_id"]
    assert client.post(INBOX + "/batch", json=dict(ids=ids, action="add")).status_code == 409
    assert post(client, INBOX + "/batch", ids=[5], action="add", category_id=world["food"], save_rule=True)["rule_id"] is None
    assert post(client, INBOX + "/batch", ids=[3], action="skip")["count"] == 1
    assert len(client.get(RULES).json()) == 1


def test_rollback_on_last_invalid_row(client, world, linked, fake):
    feed(client, fake, charge(1, -10), charge(2, -12))
    with closing(bank.connect()) as b:
        b.execute("UPDATE txns SET amount=0 WHERE id=2")
        b.commit()
    resp = client.post(INBOX + "/batch", json=dict(ids=[1, 2], action="add", category_id=world["food"], save_rule=True))
    assert resp.status_code == 422
    assert not client.get(RULES).json() and not client.get("/api/transactions").json()["items"]
    assert len(client.get(INBOX).json()) == 2


def test_history_provenance_undo_and_from_txn(client, world, linked, fake):
    feed(client, fake, charge(1, entity="entity42"), charge(2, 11, entity="entity42"))
    ids = post(client, INBOX + "/batch", ids=[1, 2], action="add", what="Old", category_id=world["gas"])["created_ids"]
    rule = post(client, RULES + f"/from-txn/{ids[0]}", what="New", category_id=world["food"], auto_file=False)
    assert rule["pattern"] == "e:entity42" and not rule["auto_file"]
    with closing(db.connect()) as con:
        con.execute("UPDATE entry_source SET source=? WHERE txn_id=?", (provenance.AUTO, ids[1]))
        con.commit()
    path = f"{RULES}/{rule['id']}"
    preview = client.post(path + "/preview").json()
    assert preview["ids"] == ids[1:] and preview["kept"] == 1 and preview["samples"][0]["what"] == "Old"
    assert post(client, path + "/preview", include_manual=True)["count"] == 2
    assert client.post(path + "/backfill", json={"ids": ids}).status_code == 409
    result = post(client, path + "/backfill", ids=preview["ids"], plan_hash=preview["plan_hash"])
    assert result["count"] == 1
    assert client.get(f"/api/transactions/{ids[1]}").json()["what"] == "New"
    assert post(client, "/api/names/apply", action="revert", rows=result["before"])["count"] == 1
    assert client.get(f"/api/transactions/{ids[1]}").json()["category_id"] == world["gas"]
    assert post(client, path + "/preview") == preview
    assert client.put(path, json={"category_id": world["move"]}).is_success
    assert client.post(path + "/backfill", json={"include_manual": True}).status_code == 422
    manual = post(client, "/api/transactions", **txn(world, what="Corner Store"))
    item = client.post(RULES + f"/from-txn/{manual['id']}").json()
    assert item["match_type"] == "contains" and item["pattern"] == "corner store"


@pytest.mark.parametrize(("window", "start", "added"), [("month", "2026-09-01", 1), ("3months", "2026-07-01", 1),
                                                        ("year", "2025-10-01", 2), ("all", "2026-02-01", 2)])
def test_readopt(client, fake, monkeypatch, tmp_path, window, start, added):
    freeze(monkeypatch, date(2026, 9, 30))
    fake.push(added=[test_setup.prow(str(i), "acc-card", 20, day, "SHOP", "Market", "FOOD_AND_DRINK", "HIGH")
                     for i, day in enumerate(["2026-02-02", "2026-09-04"])])
    client.post("/api/bank/sandbox/connect")
    monkeypatch.setenv("TALLY_DB", str(tmp_path / "fresh.db"))
    setup = client.get("/api/setup").json()
    assert setup["needed"] and len(setup["items"]) == 1
    a = setup["items"][0]["accounts"][1]
    data = dict(accounts=[{"id": a["id"], "name": "Everyday", "finish": "Emerald"}], history=window,
                categories=[{"name": "Dining", "type": "Spending", "icon": "fork.knife", "color": "ff0000"},
                            {"name": "Salary", "type": "Money in"}])
    assert client.post("/api/setup", json={**data, "accounts": data["accounts"] * 2}).status_code == 422
    result = post(client, "/api/setup", **data)
    assert result["start"] == start and result["added"] == added and result["waiting"] == 0
    assert len(client.get("/api/bank").json()["items"]) == 1
    ledger = client.get("/api/bootstrap").json()
    assert ledger["accounts"][0]["color"] == "075344" and ledger["categories"][0]["icon"] == "fork.knife"
    assert not any(c["name"] == "Groceries" for c in ledger["categories"])
    assert client.post("/api/setup", json=data).status_code == 409


def test_manual_onboarding(client, monkeypatch):
    monkeypatch.delenv("PLAID_CLIENT_ID", raising=False)
    assert client.get("/api/setup").json()["linking"] is False
    assert client.post("/api/setup", json=dict(manual=True, categories=[{"name": "A", "type": "Loan"}])).status_code == 422
    assert post(client, "/api/setup", manual=True)["accounts"][0]["kind"] == "cash"
    assert not client.get("/api/setup").json()["needed"]


@pytest.mark.parametrize("manual", [True, False])
@pytest.mark.parametrize("finish", ["Liquid Glass", "Foil", "Liquid Gold"])
def test_onboarding_glass(client, fake, manual, finish):
    if manual:
        result = post(client, "/api/setup", manual=True, finish=finish)
    else:
        assert client.post("/api/bank/sandbox/connect").is_success
        accounts = client.get("/api/setup").json()["items"][0]["accounts"]
        result = post(client, "/api/setup", accounts=[{"id": accounts[0]["id"], "finish": finish},
                                                      {"id": accounts[1]["id"], "finish": "Cobalt"}])
    faces = client.get("/api/cards").json()
    cards = [faces[str(a["id"])] for a in result["accounts"]]
    assert [c["finish"] for c in cards] == ([finish] if manual else [finish, "Brushed"])
    assert [c["glass"] for c in cards] == [c["finish"] == "Liquid Glass" for c in cards]


def test_reopen_archived_path_resumes_feed(client, fake, tmp_path, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    assert client.post("/api/bank/sandbox/connect").is_success
    with closing(bank.connect()) as b:
        b.execute("UPDATE items SET synced_at=NULL")
        b.commit()
    (tmp_path / "t.db").rename(tmp_path / "archived.db")
    fake.push(added=[test_setup.prow("late", "acc-card", 8, "2026-09-06", "DINER", "Diner", "FOOD_AND_DRINK", "HIGH")])
    status = client.get("/api/setup").json()
    assert status["needed"] and not status["items"][0]["accounts"][1]["rows"]
    result = post(client, "/api/setup", accounts=[{"id": status["items"][0]["accounts"][1]["id"]}])
    assert result["added"] == 1 and result["waiting"] == 0
    assert len(client.get("/api/bank").json()["items"]) == 1


def test_rules_only_and_protected_payments(client, world, linked, fake):
    post(client, RULES, match_type="contains", pattern="Sweet", category_id=world["food"], what="Salad")
    post(client, RULES, match_type="contains", pattern="VENMO", category_id=world["food"], what="Unsafe")
    result = feed(client, fake, charge(1), charge(2, 12, "Venmo"), charge(3, 20, "Other"),
                  charge(4, 11, pfc="LOAN_PAYMENTS_CREDIT_CARD_PAYMENT"))
    assert result["added"] == 1
    assert client.get("/api/transactions").json()["items"][0]["what"] == "Salad"
    assert len(client.get(INBOX).json()) == 3
    assert all(r["guess"]["source"] != "rule" for r in client.get(INBOX).json())


def test_skip_group_and_remember_inflow(client, world, linked, fake):
    feed(client, fake, charge(1), charge(2), charge(3, -13), charge(4, -15))
    skipped = post(client, INBOX + "/batch", ids=[1, 2], action="skip")
    assert skipped.pop("operation_id") and skipped == dict(count=2, rule_id=None, created_ids=[])
    result = post(client, INBOX + "/batch", ids=[3, 4], action="add", category_id=world["pay"],
                  what="Refund", save_rule=True)
    assert result["rule_id"] and not client.get(INBOX).json()
    rows = client.get("/api/transactions").json()["items"]
    assert {r["amount"] for r in rows} == {1300, 1500}
    assert all(r["from_id"] is None and r["to_id"] == world["card"] for r in rows)
    assert feed(client, fake, charge(5, 17))["added"] == 0  # never file a charge as income
