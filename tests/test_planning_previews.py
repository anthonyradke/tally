from contextlib import closing

import pytest

from app import db
from tests.test_planning import add, connect, forecast, post, read, write
from tests.test_planning import w as w


def test_scenario_is_atomic_and_month_only(client, w):
    url = f"/api/budgets/{w['food']}"
    assert client.put(url, json={"amount": 100}).is_success
    assert client.put(url, json={"amount": 90, "month": "2026-12-01"}).is_success
    post(client, w, "2026-12-10", 12)
    post(client, w, "2026-12-13", 4, category_id=w["gas"])
    old = read(client)
    limits = [{"id": w["food"], "amount": "81.01"}, {"id": w["gas"], "amount": "0"}]
    new = write(client, "scenario", month=old["month"], limits=limits)
    assert new["budget"] == 6501
    assert {r["id"]: (r["standard"], r["override"]) for r in new["categories"]} == {
        w["food"]: (10000, 8101), w["gas"]: (None, 0)}
    write(client, "scenario", 409, version=old["version"], month=old["month"], limits=limits)
    with closing(db.connect()) as con:
        assert not con.execute("SELECT * FROM settings WHERE key='internal:planning'").fetchall()


@pytest.mark.parametrize("invalid", ["duplicate", "income", "inactive", "wrong_month", "negative", "missing"])
def test_bad_scenario_never_partially_writes(client, w, invalid):
    first = {"id": w["food"], "amount": 40}
    second = {"id": w["gas"], "amount": 20}
    month = "2026-12-01"
    if invalid == "duplicate":
        second["id"] = first["id"]
    elif invalid == "income":
        second["id"] = w["pay"]
    elif invalid == "inactive":
        with closing(db.connect()) as con:
            con.execute("UPDATE categories SET active=0 WHERE id=?", (w["gas"],))
            con.commit()
    elif invalid == "wrong_month":
        month = "2027-01-01"
    elif invalid == "negative":
        second["amount"] = -1
    else:
        del second["amount"]
    write(client, "scenario", 422, limits=[first, second], month=month)
    assert read(client)["budget"] is None


def test_audit_counts_each_base_price_once_and_excludes_suggestions(client, w):
    for month in [9, 10, 11]:
        post(client, w, f"2026-{month:02}-20", what="Streaming")
    add(client, w, freq="once")
    plan = add(client, w, name="Lessons", freq="weekly", amount="9.99")
    bill = next(r for r in plan["bills"] if r["name"] == "Lessons")
    write(client, "adjust", id=bill["id"], date=bill["date"], amount="12.50")
    body = dict(label="Hosting", category_id=w["food"], amount=10, freq="yearly",
                from_account_id=w["chk"], next_date="2026-12-31", horizon_days=45)
    assert client.post("/api/recurring", json=body).is_success
    result = read(client)
    assert result["candidates"]
    assert [(r["name"], r["annual"]) for r in result["commitments"]] == [("Lessons", 999 * 52), ("Hosting", 1000)]
    second = next(r for r in result["bills"] if r["name"] == "Lessons" and not r["edited"])
    updated = write(client, "update", id=second["id"], account=w["chk"], name="Lessons", freq="quarterly",
                    amount=50, date=second["date"])["commitments"][0]
    assert updated["previous"] == 999 and updated["annual"] == 20000


def test_timeline_deposits_show_amounts_without_funding_forecast(client, w):
    connect(w)
    post(client, w, "2026-12-21", kind="in", amount="105.23")
    body = dict(label="Deposit", category_id=w["pay"], amount=50, freq="biweekly",
                to_account_id=w["chk"], next_date="2026-12-25", horizon_days=45)
    assert client.post("/api/recurring", json=body).is_success
    add(client, w, amount=200)
    result = forecast(client, w)
    assert [r["amount"] for r in result["suggestions"][:2]] == [10523, 5000]
    assert result["left"] == -2000
