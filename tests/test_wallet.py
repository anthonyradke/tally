"""Wallet terms, dated observations and reconciliation projections use synthetic ledgers."""
from contextlib import closing
from datetime import date

import pytest

from app import bank, bank_offsets, db
from tests.conftest import freeze
from tests.test_bank import fake as fake, linked as linked, row


@pytest.fixture(autouse=True)
def today(monkeypatch):
    freeze(monkeypatch, date(2026, 10, 10))


def terms(**changes):
    return dict({"limit": "1300.50", "statement": 23.45, "due_date": "2026-10-24",
                 "payment_account_id": None, "paid": False, "version": 0}, **changes)


def test_manual_statement_is_separate_from_credit_and_cash(client, world):
    card = world["card"]
    path = f"/api/wallet/cards/{card}"
    before = client.get("/api/bootstrap").json()
    assert client.get("/api/wallet").json()["cards"][str(card)]["statement_cents"] is None
    payload = terms(payment_account_id=world["chk"])
    saved = client.put(path, json=payload).json()
    assert saved == dict(limit_cents=130050, statement_cents=2345, due_date="2026-10-24",
                         payment_account_id=world["chk"], paid=False, version=1)
    assert client.put(path, json=payload).status_code == 409
    assert client.put(path, json=terms(version=1, paid=True)).json()["paid"] is True
    assert client.put(path, json=terms(version=2, statement=0)).json()["statement_cents"] == 0
    assert client.put(path, json=terms(version=3, statement=None, due_date=None)).json()["statement_cents"] is None
    assert client.get("/api/bootstrap").json() == before
    assert client.delete(f"/api/accounts/{card}").status_code == 204
    with closing(db.connect()) as con:
        assert not con.execute("SELECT 1 FROM settings WHERE key GLOB 'internal:wallet:*'").fetchall()


def test_bad_terms_are_not_saved(client, world):
    for changes in ({"limit": 0}, {"statement": -1}, {"statement": None}, {"due_date": "2026-02-29"},
                    {"payment_account_id": world["ira"]}, {"paid": "false"}, {"statement": True}):
        assert client.put(f"/api/wallet/cards/{world['card']}", json=terms(**changes)).status_code == 422
    assert client.put(f"/api/wallet/cards/{world['chk']}", json=terms()).status_code == 404
    assert client.get("/api/wallet").json()["cards"][str(world["card"])]["version"] == 0


def test_only_unpaid_statement_reaches_planning(client, world):
    path = f"/api/wallet/cards/{world['card']}"
    body = terms(payment_account_id=world["chk"])
    assert client.put(path, json=body).is_success
    bills = client.get("/api/planning").json()["bills"]
    assert [(b["account"], b["destination"], b["date"], b["remaining"]) for b in bills] == [
        (world["chk"], world["card"], "2026-10-24", 2345)]
    assert client.put(path, json=dict(body, version=1, paid=True)).is_success
    assert client.get("/api/planning").json()["bills"] == []
    assert client.get("/api/transactions").json()["total"] == 0


def test_saved_comparison_is_a_read_only_snapshot(client, world):
    path = f"/api/reconcile/{world['chk']}"
    for actual in (960, 995):
        assert client.post(path, json={"actual": actual, "save": True}).is_success
    wallet = client.get("/api/wallet").json()
    assert wallet["checks"][str(world["chk"])] == {
        "account_id": world["chk"], "actual": 99500, "expected": 100000, "date": "2026-10-10"}
    assert client.get("/api/bootstrap").json()["months"][-1]["cash"] == 600000


def test_observation_is_not_a_carried_or_calculated_balance(client, world):
    aid = world["ira"]
    path = f"/api/wallet/valuations/{aid}/2026-09"
    data = {"balance": 0, "expected_cents": None}
    assert client.put(path, json=data).status_code == 200
    assert client.put(path, json=data).status_code == 409
    wallet = client.get("/api/wallet").json()
    assert wallet["valuations"] == {str(aid): {"2026-09-01": 0}, str(world["loan"]): {}}
    assert [m["balances"][str(aid)] for m in client.get("/api/bootstrap").json()["months"]] == [200000, 0, 0]
    assert client.put(path, json={"balance": None, "expected_cents": 0}).status_code == 200
    assert client.get("/api/wallet").json()["valuations"][str(aid)] == {}
    assert client.get("/api/bootstrap").json()["months"][-1]["balances"][str(aid)] == 200000


def test_only_completed_open_months(client, world):
    loan = world["loan"]
    client.put(f"/api/accounts/{loan}", json={"name": "Loan", "kind": "loan", "opened": "2026-09"})
    path = f"/api/wallet/valuations/{loan}/"
    data = {"balance": "341.90", "expected_cents": None}
    for ym in ("2026-07", "2026-08", "2026-10", "9999-12"):
        assert client.put(path + ym, json=data).status_code == 422
    assert client.put(path + "2026-09", json=dict(data, balance=-10)).status_code == 422
    assert client.put(path + "2026-09", json=data).status_code == 200
    assert client.get("/api/wallet").json()["valuations"][str(loan)] == {"2026-09-01": 34190}
    assert client.put(f"/api/wallet/valuations/{world['card']}/2026-09", json=data).status_code == 404


def test_projection_uses_account_sign_cutoff_and_original_opening_amount(client, world, fake, linked):
    fake.push(added=[row("cost", "acc-card", 12, "2026-09-10", "Market"),
                     row("hold", "acc-card", 4, "2026-09-11", "Cafe", pending=True),
                     row("pay", "acc-chk", -50, "2026-09-20", "Income"),
                     row("old", "acc-chk", 20, "2026-09-01", "Earlier")])
    assert client.post("/api/bank/sync").status_code == 200
    with closing(db.connect()) as con, closing(bank.connect()) as b:
        b.execute("UPDATE accounts SET since='2026-09-10' WHERE id=?", (linked["Checking"],))
        bank_offsets.capture(b, con, world["card"], linked["Card"], date(2026, 9, 30))
        b.execute("UPDATE txns SET amount=1300 WHERE plaid_id='cost'")
        con.commit()
        b.commit()
    balances = client.get("/api/wallet").json()["banks"]
    card, cash = balances[str(world["card"])], balances[str(world["chk"])]
    assert card["count"] == card["included"] == 1
    assert card["pending"] == 400 and card["total"] == 1300 and card["projected"] == card["ledger"] + 100
    assert cash["count"] == 1 and cash["projected"] == cash["ledger"] + 5000
    assert cash["available"] == 90000 and card["available"] == 495000
    with closing(bank.connect()) as b:
        b.execute("UPDATE txns SET authorized_date='2026-10-01' WHERE plaid_id='pay'")
        b.commit()
    assert client.get("/api/wallet").json()["banks"][str(world["chk"])]["projected"] is None
