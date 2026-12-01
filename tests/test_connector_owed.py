"""Money owed, lending answers, expected monthly payments and the events file (owes.py, api_connector.py lent_to,
expected_payments.py, tally_events.py). All names and amounts are made up."""
from __future__ import annotations
import json
from datetime import date
import pytest
from fastapi.testclient import TestClient
from app import bank, db, expected_payments as expected, tally_events
from tests.conftest import freeze
from tests.test_bank import FakePlaid
from tests.test_bank_review import _mapped_world
from tests.test_setup import prow

CT = "c" * 40
TODAY = date(2026, 9, 30)
ZELLE = "Zelle payment to PAT LEE 4400123"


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
    from app.main import app
    monkeypatch.setenv("TALLY_CONNECTOR_TOKEN", CT)
    c = TestClient(app, raise_server_exceptions=False, client=("127.0.0.1", 50000), base_url="http://127.0.0.1:8000")
    c.headers.update({"Authorization": f"Bearer {CT}"})
    return c


@pytest.fixture
def lending(client, world, fake, monkeypatch):
    """An owes-me account with one loan already in the ledger, and a Zelle out, a Zelle in and a shop row waiting."""
    freeze(monkeypatch, TODAY)
    w = dict(world)
    w["pat"] = client.post("/api/accounts", json={"name": "Pat (owes me)", "kind": "cash"}).json()["id"]
    w["lend"] = client.post("/api/categories", json={"name": "Lent / Paid Back", "type": "Transfer"}).json()["id"]
    r = client.post("/api/transactions", json={"date": "2026-09-01", "what": "Lent to Pat", "category_id": w["lend"],
                                               "from_id": w["chk"], "to_id": w["pat"], "amount": 100})
    assert r.status_code == 201, r.text
    _mapped_world(client, world)
    fake.push(added=[prow("z", "acc-chk", 50.0, "2026-09-20", ZELLE, None, "TRANSFER_OUT_ACCOUNT_TRANSFER", "HIGH"),
                     prow("zi", "acc-chk", -20.0, "2026-09-22", "Zelle payment from PAT LEE 5511", None,
                          "TRANSFER_IN_ACCOUNT_TRANSFER", "HIGH"),
                     prow("q", "acc-card", 12.0, "2026-09-14", "QUILL AND CO", "Quill And Co",
                          "FOOD_AND_DRINK_GROCERIES", "LOW")])
    client.post("/api/bank/sync")
    box = {b["raw"]: b["id"] for b in client.get("/api/bank/inbox").json()}
    return {**w, "zelle": box[ZELLE], "zelle_in": box["Zelle payment from PAT LEE 5511"], "quill": box["QUILL AND CO"]}


def _entries(client) -> dict:
    return {t["id"]: t for t in client.get("/api/transactions?limit=500").json()["items"]}


def test_checkin_flags_person_to_person_rows(cx, lending):
    out = cx.get("/api/connector/checkin").json()
    assert out["owes_me_accounts"] == ["Pat (owes me)"]
    flags = {r["row_id"]: r["ask_if_loan"] for r in out["rows"]}
    assert flags[lending["zelle"]] is True
    assert flags[lending["zelle_in"]] is False  # money in: not a loan made
    assert flags[lending["quill"]] is False


def test_lent_to_records_it_as_the_ledger_records_lending(cx, client, lending):
    r = cx.post(f"/api/connector/checkin/{lending['zelle']}/answer", json={"lent_to": "pat (OWES me)"})
    assert r.status_code == 200, r.text
    out = r.json()
    assert out["lent_to"] == "Pat (owes me)"
    t = _entries(client)[out["entry_id"]]
    assert (t["what"], t["category_id"], t["from_id"], t["to_id"], t["amount"]) == \
        ("Lent to Pat", lending["lend"], lending["chk"], lending["pat"], 5000)
    owed = cx.get("/api/connector/owed").json()
    assert owed["total_owed"] == 150.0
    pat = owed["accounts"][0]
    assert pat["account"] == "Pat (owes me)" and pat["owed"] == 150.0 and pat["last_lent"] == "2026-09-20"
    assert pat["recent"][0] == {"date": "2026-09-20", "kind": "lent", "amount": 50.0, "untrusted_name": "Lent to Pat",
                                "other_account": "Checking"}
    # Undo takes it back like any answer.
    assert cx.post("/api/connector/undo", json={}).status_code == 200
    assert cx.get("/api/connector/owed").json()["total_owed"] == 100.0


def test_lent_to_takes_a_name_and_the_matching_category(cx, client, lending):
    r = cx.post(f"/api/connector/checkin/{lending['zelle']}/answer",
                json={"lent_to": "Pat (owes me)", "name": "Concert ticket for Pat", "category": "Lent / Paid Back"})
    assert r.status_code == 200, r.text
    assert _entries(client)[r.json()["entry_id"]]["what"] == "Concert ticket for Pat"


@pytest.mark.parametrize("body", [
    {"lent_to": "Nobody (owes me)"},
    {"lent_to": "Savings"},  # not an owes-me account
    {"lent_to": "Pat"},  # never a partial match
    {"lent_to": "Pat (owes me)", "category": "Gas"},
    {"lent_to": "Pat (owes me)", "same_for_all": True},
    {"lent_to": True},
    {"lent_to": ["Pat (owes me)"]},
    {"lent_to": ""},
])
def test_lent_to_validation(cx, client, lending, body):
    n = len(_entries(client))
    assert cx.post(f"/api/connector/checkin/{lending['zelle']}/answer", json=body).status_code == 422
    assert len(_entries(client)) == n


def test_lent_to_only_for_money_sent_to_a_person(cx, client, lending):
    assert cx.post(f"/api/connector/checkin/{lending['zelle_in']}/answer", json={"lent_to": "Pat (owes me)"}).status_code == 422
    assert cx.post(f"/api/connector/checkin/{lending['quill']}/answer", json={"lent_to": "Pat (owes me)"}).status_code == 422


def test_lent_to_never_creates_accounts_or_guesses_a_category(cx, client, lending):
    new = client.post("/api/accounts", json={"name": "Sam (owes me)", "kind": "cash"}).json()["id"]
    before = len(client.get("/api/bootstrap").json()["accounts"])
    # No lending into Sam yet: the category comes from lending into any owes-me account.
    r = cx.post(f"/api/connector/checkin/{lending['zelle']}/answer", json={"lent_to": "Sam (owes me)", "name": "Lent to Sam"})
    assert r.status_code == 200, r.text
    assert _entries(client)[r.json()["entry_id"]]["to_id"] == new
    assert len(client.get("/api/bootstrap").json()["accounts"]) == before


def test_lent_to_needs_lending_in_the_ledger_first(cx, client, world, fake, monkeypatch):
    freeze(monkeypatch, TODAY)
    client.post("/api/accounts", json={"name": "Pat (owes me)", "kind": "cash"})
    _mapped_world(client, world)
    fake.push(added=[prow("z", "acc-chk", 50.0, "2026-09-20", ZELLE, None, "TRANSFER_OUT_ACCOUNT_TRANSFER", "HIGH")])
    client.post("/api/bank/sync")
    bid = client.get("/api/bank/inbox").json()[0]["id"]
    r = cx.post(f"/api/connector/checkin/{bid}/answer", json={"lent_to": "Pat (owes me)"})
    assert r.status_code == 422 and "Record one loan" in r.json()["detail"]["errors"][0]


def test_hidden_owes_me_accounts_are_not_offered(cx, client, lending):
    client.put(f"/api/accounts/{lending['pat']}", json={"name": "Pat (owes me)", "kind": "cash", "active": False})
    assert cx.get("/api/connector/checkin").json()["owes_me_accounts"] == []
    assert cx.post(f"/api/connector/checkin/{lending['zelle']}/answer", json={"lent_to": "Pat (owes me)"}).status_code == 422
    assert cx.get("/api/connector/owed").json()["accounts"][0]["hidden"] is True


def test_owed_counts_repayments(cx, client, lending):
    client.post(f"/api/bank/inbox/{lending['zelle_in']}/accept",
                json={"category_id": lending["lend"], "from_id": lending["pat"], "to_id": lending["chk"], "what": "Pat paid back"})
    pat = cx.get("/api/connector/owed").json()["accounts"][0]
    assert pat["owed"] == 80.0 and pat["last_repaid"] == "2026-09-22"
    assert pat["recent"][0]["kind"] == "repaid" and pat["recent"][0]["other_account"] == "Checking"


def test_owed_without_owes_me_accounts(cx, world):
    assert cx.get("/api/connector/owed").json()["accounts"] == []


# ---------- expected monthly payments ----------

def test_expected_payments_command(client, world, capsys):
    assert expected.main(["add", "--label", "Phone bill", "--match", "PAT LEE", "--due-day", "10"]) == 0
    out = capsys.readouterr().out
    assert "Phone bill: due by day 10" in out and "PAT" not in out  # the match text stays off the screen
    assert expected.main(["add", "--label", "Phone bill", "--match", "PAT LEE", "--due-day", "12"]) == 0  # replaces
    con = db.connect()
    assert expected.load(con) == [{"label": "Phone bill", "match": "PAT LEE", "due_day": 12}]
    assert expected.main(["add", "--label", "x", "--match", "ab", "--due-day", "40"]) == 2
    assert expected.main(["remove", "--label", "Nope"]) == 1
    assert expected.main(["remove", "--label", "phone bill"]) == 0
    assert expected.load(con) == []
    con.close()


def test_the_app_cannot_set_expected_payments(client, world):
    r = client.put("/api/settings", json={"expected_payments": "[]"})
    assert r.status_code == 422


def test_expected_status_this_month(client, world, lending):
    con = db.connect()
    expected.save(con, [{"label": "Phone bill", "match": "pat lee", "due_day": 25},
                        {"label": "Rent share", "match": "LANDLORD CO", "due_day": 5},
                        {"label": "Gym", "match": "IRON HALL", "due_day": 28}])
    b = bank.connect()
    got = {p["label"]: p for p in expected.status(con, b, date(2026, 9, 27))}
    assert got["Phone bill"]["status"] == "paid" and got["Phone bill"]["seen_on"] == date(2026, 9, 20)
    assert got["Rent share"]["status"] == "late" and got["Gym"]["status"] == "due"
    # Seen through a ledger entry's name as well (a server without bank rows for it).
    client.post("/api/transactions", json={"date": "2026-09-03", "what": "Landlord Co share", "category_id": world["gas"],
                                           "from_id": world["chk"], "to_id": None, "amount": 300})
    assert {p["label"]: p["status"] for p in expected.status(con, b, TODAY)}["Rent share"] == "paid"
    b.close()
    con.close()


def test_recurring_route_shows_expected_without_the_match_text(cx, client, lending):
    con = db.connect()
    expected.save(con, [{"label": "Phone bill", "match": "PAT LEE", "due_day": 10}])
    con.close()
    r = cx.get("/api/connector/recurring")
    assert r.status_code == 200
    assert r.json()["expected_monthly"] == [{"label": "Phone bill", "due_by_day": 10, "month": "2026-09",
                                             "status": "paid", "seen_on": "2026-09-20"}]
    assert "PAT LEE" not in r.text.upper().replace("ZELLE PAYMENT TO PAT LEE", "")


# ---------- events file ----------

def test_events_report_repayments_once_and_missing_payments(client, lending, tmp_path):
    p = str(tmp_path / "events.json")
    con, b = db.connect(), bank.connect()
    assert tally_events.check(con, b, TODAY, p) == 0  # first run: starts from the newest entry
    client.post(f"/api/bank/inbox/{lending['zelle_in']}/accept",
                json={"category_id": lending["lend"], "from_id": lending["pat"], "to_id": lending["chk"]})
    expected.save(con, [{"label": "Phone bill", "match": "NOT THERE", "due_day": 10}])
    assert tally_events.check(con, b, TODAY, p) == 2
    assert tally_events.check(con, b, TODAY, p) == 0  # each once
    d = json.loads(open(p).read())
    kinds = {e["kind"]: e for e in d["events"]}
    assert kinds["repayment_recorded"]["title"] == "Repayment recorded on Pat (owes me)"
    assert kinds["repayment_recorded"]["see"] == "tally_owed" and kinds["repayment_recorded"]["severity"] == "info"
    m = kinds["expected_payment_missing"]
    assert m["title"] == "Expected monthly payment Phone bill not seen by day 10" and m["month"] == "2026-09"
    text = open(p).read()
    assert all(set(e) <= {"id", "at", "kind", "severity", "title", "account", "label", "month", "see"} for e in d["events"])
    for leak in ("NOT THERE", "PAT LEE", "$", "20.0", "amount"):
        assert leak not in text, leak
    # Lending isn't a repayment.
    before = len(d["events"])
    client.post("/api/transactions", json={"date": "2026-09-29", "what": "Lent", "category_id": lending["lend"],
                                           "from_id": lending["chk"], "to_id": lending["pat"], "amount": 5})
    tally_events.check(con, b, TODAY, p)
    assert len(json.loads(open(p).read())["events"]) == before
    con.close()
    b.close()


def test_events_file_default_path_and_mode(client, world, monkeypatch):
    import os
    monkeypatch.delenv("TALLY_EVENTS", raising=False)
    con = db.connect()
    tally_events.check(con, None, TODAY)
    p = os.path.join(os.path.dirname(os.environ["TALLY_DB"]), "events.json")
    assert os.path.exists(p) and oct(os.stat(p).st_mode & 0o777) == "0o644"
    assert json.loads(open(p).read())["schema"] == 1
    con.close()
