from contextlib import closing
from datetime import date

import pytest

from app import bank, db
from tests.conftest import freeze, txn


@pytest.fixture
def w(world, monkeypatch):
    freeze(monkeypatch, date(2026, 12, 18))
    with closing(db.connect()) as con:
        db.set_setting(con, "start_month", "2024-01-01")
        con.commit()
    return world


def read(client):
    response = client.get("/api/planning")
    assert response.is_success, response.text
    return response.json()


def write(client, action, status=200, **payload):
    data = {"version": read(client)["version"], "action": action, **payload}
    response = client.post("/api/planning", json=data)
    assert response.status_code == status, response.text
    return response.json()


def post(client, w, when, amount=25, **kwargs):
    data = txn(w, date=when, amount=amount, **kwargs)
    response = client.post("/api/transactions", json=data)
    assert response.is_success, response.text
    return response.json()["id"]


def connect(w):
    with closing(bank.connect()) as feed:
        feed.execute("INSERT INTO items(item_id,access_token,synced_at) VALUES('fake','none',?)", (bank._now(),))
        feed.execute("INSERT INTO accounts(item_id,plaid_id,name,type,current,available,tally_account_id,balance_at)"
                     " VALUES(1,'check','Cash','depository',20000,19000,?,?)", (w["chk"], bank._now()))
        feed.commit()


def add(client, w, **kw):
    data = dict(name="Market", amount=25, date="2026-12-20", account=w["chk"], freq="once")
    return write(client, "add", **{**data, **kw})


def forecast(client, w):
    return write(client, "forecast", pool=[w["chk"]], payday="2026-12-25", reserve=10)


def test_read_and_adjust_leave_schedule_and_ledger_untouched(client, w):
    body = dict(label="Monthly", category_id=w["food"], amount=10, freq="monthly",
                from_account_id=w["chk"], next_date="2026-12-31", horizon_days=45)
    assert client.post("/api/recurring", json=body).is_success
    bills = read(client)["bills"]
    assert [b["date"] for b in bills[:4]] == ["2026-12-31", "2027-01-31", "2027-02-28", "2027-03-31"]
    key = bills[0]["id"]
    edited = write(client, "adjust", id=key, date="2026-12-29", amount=12)
    assert edited["bills"][0]["amount"] == 1200
    assert write(client, "skip", id=key)["bills"][0]["remaining"] == 0
    assert write(client, "reset", id=key)["bills"] == bills
    with closing(db.connect()) as con:
        assert con.execute("SELECT count(*) FROM transactions").fetchone()[0] == 0
        assert con.execute("SELECT next_date FROM recurring").fetchone()[0] == "2026-12-31"
        assert not con.execute("SELECT * FROM recurring_skips").fetchall()
        assert "internal:planning" not in db.public_settings(con)


def test_wallet_cash_only_and_no_double_count(client, w):
    connect(w)
    with closing(db.connect()) as con:
        db.set_setting(con, "internal:wallet:" + str(w["card"]),
                       '{"statement_cents":5000,"payment_account_id":%d,"due_date":"2026-12-23"}' % w["chk"])
        con.commit()
    post(client, w, "2026-12-21", 50, kind="move", to_id=w["card"])
    post(client, w, "2026-12-19", 20)  # card purchase
    post(client, w, "2026-12-25", 40, from_id=w["chk"])  # on payday
    post(client, w, "2026-12-22", 200, kind="in")
    result = forecast(client, w)
    assert result["left"] == 13000
    assert result["days"] == 7
    assert result["deductions"] == 5000
    assert result["suggestions"][0]["date"] == "2026-12-22"
    assert [r["amount"] for r in result["bills"] if r["included"]] == [5000]


def test_stale_missing_or_pending(client, w):
    assert forecast(client, w)["left"] is None
    connect(w)
    add(client, w)
    with closing(bank.connect()) as feed:
        feed.execute("INSERT INTO txns(plaid_id,account_id,date,amount,pending) VALUES('hold',1,'2026-12-18',2500,1)")
        feed.commit()
        assert read(client)["left"] is None
        feed.execute("UPDATE txns SET amount=1500,pending=0")
        feed.commit()
        plan = read(client)
        assert plan["left"] == 15500 and any("unreviewed" in i for i in plan["warnings"])
        feed.execute("UPDATE accounts SET balance_at='2001-01-01T00:00:00+00:00'")
        feed.commit()
        assert read(client)["left"] is None
        feed.execute("UPDATE accounts SET balance_at=?,available=NULL", (bank._now(),))
        feed.commit()
        assert read(client)["available"] is None


def test_weekend_payment_and_manual_paid_then_posted(client, w):
    connect(w)
    forecast(client, w)
    key = add(client, w)["bills"][0]["id"]
    write(client, "paid", id=key)
    pid = post(client, w, "2026-12-18", from_id=w["chk"])
    result = read(client)
    assert result["left"] == 18000
    assert result["bills"][0]["links"] == [pid]
    assert write(client, "distinct", id=key)["left"] == 15500


def test_ambiguous_and_split_payments(client, w):
    connect(w)
    forecast(client, w)
    first = add(client, w)["bills"][0]["id"]
    second = next(r["id"] for r in add(client, w)["bills"] if r["id"] != first)
    p1, p2 = [post(client, w, "2026-12-18", value, from_id=w["chk"]) for value in [10, 15]]
    result = read(client)
    assert result["left"] is None and all(r["issue"] for r in result["bills"])
    partial = write(client, "link", id=first, ids=[p1])
    assert next(r for r in partial["bills"] if r["id"] == first)["remaining"] == 1500
    write(client, "link", 422, id=second, ids=[p1])
    final = write(client, "link", id=first, ids=[p1, p2])
    assert final["left"] == 15500
    assert sorted(final["taken"]) == [p1, p2]
    write(client, "link", 422, id=second, ids=[p2, p2])


def test_history_groups_by_account_and_price_change(client, w):
    other = client.post("/api/accounts", json={"name": "Other", "kind": "card"}).json()["id"]
    for account in [w["card"], other]:
        post(client, w, "2024-12-14", from_id=account)
        post(client, w, "2025-12-14", from_id=account)
        post(client, w, "2026-12-14", 30, from_id=account)
    result = read(client)
    renewals = [r for r in result["bills"] if r["remaining"]]
    assert len(renewals) == 2
    assert all(r["date"] == "2027-12-14" and r["previous"] == 2500 for r in renewals)
    assert {r["account"] for r in renewals} == {other, w["card"]}


def test_budget_override_refund_and_conflicts(client, w):
    url = f"/api/budgets/{w['food']}"
    assert client.put(url, json={"amount": 100}).is_success
    old = read(client)
    post(client, w, "2026-12-01", 12)
    post(client, w, "2026-12-02", -5)
    assert read(client)["budget"] == 9300
    assert client.put(url, json={"amount": 0, "month": "2026-12-01"}).is_success
    result = read(client)
    assert result["budget"] == -700 and result["monthDays"] == 14
    write(client, "add", 409, version=old["version"])
    write(client, "forecast", 422, pool=[w["card"]], reserve=0, payday="2026-12-28")
    write(client, "forecast", 422, pool=[w["chk"]], reserve=0, payday="2026-12-18")


def test_cash_pool_ignores_internal_transfers_and_missing_accounts_block(client, w):
    connect(w)
    with closing(bank.connect()) as feed:
        feed.execute("INSERT INTO accounts(item_id,plaid_id,name,type,current,available,tally_account_id,balance_at)"
                     " VALUES(1,'saving','Cash','depository',10000,8000,?,?)", (w["sav"], bank._now()))
        feed.commit()
    post(client, w, "2026-12-20", kind="move")
    assert forecast(client, w)["left"] == 15500
    result = write(client, "forecast", pool=[w["chk"], w["sav"], w["sav"]], payday="2026-12-25", reserve=10)
    assert result["left"] == 26000 and result["deductions"] == 0
    with closing(db.connect()) as con:
        con.execute("UPDATE accounts SET active=0 WHERE id=?", (w["sav"],))
        con.commit()
    assert read(client)["left"] is None


def test_future_activity_overlaps_and_removal(client, w):
    connect(w)
    forecast(client, w)
    key = add(client, w)["bills"][0]["id"]
    post(client, w, "2026-12-21", from_id=w["chk"])
    assert read(client)["left"] is None
    assert write(client, "distinct", id=key)["left"] == 13000
    assert write(client, "skip", id=key)["left"] == 15500
    assert write(client, "remove", id=key)["left"] == 15500


def test_confirmed_prediction_survives_shift_and_posting(client, w):
    for month in [9, 10, 11]:
        post(client, w, f"2026-{month:02}-20", from_id=w["chk"])
    plan = read(client)
    next_bill = next(r for r in plan["bills"] if r["remaining"])
    assert next_bill["source"] == "Expected"
    write(client, "adjust", id=next_bill["id"], date="2026-12-19", amount=28)
    pid = post(client, w, "2026-12-18", amount=28, from_id=w["chk"])
    result = read(client)
    december = [r for r in result["bills"] if r["date"].startswith("2026-12")]
    assert len(december) == 1
    assert december[0]["links"] == [pid] and december[0]["remaining"] == 0
    assert december[0]["confirmed"]


def test_wallet_manual_statement_partial_coverage(client, w):
    connect(w)
    with closing(db.connect()) as con:
        db.set_setting(con, "internal:wallet:" + str(w["card"]),
                       '{"statement_cents":5000,"payment_account_id":%d,"due_date":"2026-12-23"}' % w["chk"])
        con.commit()
    result = forecast(client, w)
    assert result["left"] == 13000 and result["bills"][0]["source"] == "Wallet"
    post(client, w, "2026-12-20", 15, kind="move", to_id=w["card"])
    result = read(client)
    assert result["left"] == 13000 and [r["amount"] for r in result["bills"]] == [1500, 3500]


def test_link_cannot_reuse_payment_after_account_change(client, w):
    key = add(client, w)["bills"][0]["id"]
    pid = post(client, w, "2026-12-18", amount=25, what="Utility", from_id=w["chk"])
    write(client, "link", id=key, ids=[pid])
    with closing(db.connect()) as con:
        con.execute("UPDATE transactions SET from_account_id=? WHERE id=?", (w["sav"], pid))
        con.commit()
    bill = read(client)["bills"][0]
    assert not bill["links"] and bill["remaining"] == 2500 and bill["issue"]
    write(client, "link", 422, id=key, ids=[pid])
