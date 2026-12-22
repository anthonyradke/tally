from contextlib import closing
from datetime import date

import pytest

from app import db
from tests.conftest import freeze
from tests.test_planning import add, connect, forecast, post, read, write


@pytest.fixture
def w(world, monkeypatch):
    freeze(monkeypatch, date(2026, 12, 18))
    with closing(db.connect()) as con:
        db.set_setting(con, "start_month", "2024-01-01")
        con.commit()
    return world


def fields(item, **overrides):
    values = {k: item[k] for k in ("id", "name", "date", "freq", "account")}
    return {**values, "amount": item["amount"] / 100, **overrides}


def category(client, name):
    return client.post("/api/categories", json={"name": name, "type": "Spending"}).json()["id"]


def test_loan_and_variable_insurance_have_settled_history_and_one_forecast(client, w):
    connect(w)
    insurance = category(client, "Insurance")
    post(client, w, "2026-10-21", 46, what="Coverage", category_id=insurance, from_id=w["chk"])
    policy = post(client, w, "2026-11-22", 53.21, what="Coverage", category_id=insurance, from_id=w["chk"])
    post(client, w, "2026-11-10", 80, kind="loan", what="Finance")
    loan = post(client, w, "2026-12-10", 80, kind="loan", what="Finance")
    plan = forecast(client, w)
    coverage, car = plan["candidates"]
    assert coverage == dict(id=coverage["id"], name="Coverage", account=w["chk"], destination=None,
                            amount=5321, previous=4600, date="2026-12-22", freq="monthly", count=2,
                            reason=coverage["reason"], source="Expected", dismissed=False)
    assert car["destination"] == w["loan"] and car["date"] == "2027-01-10" and car["count"] == 2
    assert all(c["source"] == "Expected" and c["reason"] for c in plan["candidates"])
    assert plan["taken"] == sorted([policy, loan])
    assert plan["deductions"] == 5321
    assert len([r for r in plan["bills"] if r["date"] == "2026-12-22"]) == 1
    assert all(r["destination"] == w["loan"] for r in plan["bills"] if r["name"] == "Finance")


def test_mixed_purchases_and_price_increase(client, w):
    for month in range(5, 12):
        post(client, w, f"2026-{month:02}-05", 9.99)
    post(client, w, "2026-11-01", 42)
    plan = read(client)
    item, = plan["candidates"]
    assert item["count"] == 7 and item["amount"] == 999 and item["date"] == "2026-12-05"
    assert item["previous"] is None
    changed = post(client, w, "2026-12-05", 11.99)
    post(client, w, "2026-12-14", 22)
    plan = read(client)
    current, = plan["candidates"]
    assert current["id"] == item["id"] and current["date"] == "2027-01-05"
    assert (current["amount"], current["previous"]) == (1199, 999)
    assert plan["taken"] == [changed]
    assert [r["date"] for r in plan["bills"]][:2] == ["2026-12-05", "2027-01-05"]


def test_single_payments_only_for_review_and_exclude_unrelated_activity(client, w):
    connect(w)
    for label in ("Services", "Subscriptions"):
        post(client, w, "2026-12-01", what=label, category_id=category(client, label), from_id=w["chk"])
    post(client, w, "2026-11-21", what="Property insurance", from_id=w["chk"])
    post(client, w, "2026-12-08", kind="loan", to_id=None)
    post(client, w, "2026-12-15", kind="move")
    post(client, w, "2026-12-03", what="Cafe")
    post(client, w, "2026-12-02", -10, what="Returned membership")
    for month in (11, 12):
        post(client, w, f"2026-{month}-04", what="Market")
    for month in (4, 5, 6):
        post(client, w, f"2026-{month:02}-04", what="Old insurance")
    plan = forecast(client, w)
    assert {c["name"] for c in plan["candidates"]} == {"Loan", "Property insurance", "Services", "Subscriptions"}
    assert all(c["source"] == "Suggested" and c["count"] == 1 for c in plan["candidates"])
    assert not plan["bills"] and plan["deductions"] == 0
    new = write(client, "confirm", **fields(plan["candidates"][0]))
    assert len(new["candidates"]) == 3 and new["deductions"] == 2500


def test_suggestion_dismissed_across_posts_and_restored_with_edits(client, w):
    post(client, w, "2026-11-17", kind="loan")
    item, = read(client)["candidates"]
    hidden = write(client, "dismiss", id=item["id"])
    assert hidden["candidates"][0]["dismissed"]
    post(client, w, "2026-12-17", kind="loan")
    plan = read(client)
    assert not plan["bills"] and plan["candidates"][0]["source"] == "Expected"
    restored = write(client, "restore", id=item["id"])
    key = next(b["id"] for b in restored["bills"] if b["remaining"])
    edited = write(client, "skip", id=key)
    assert not write(client, "dismiss", id=item["id"])["bills"]
    assert write(client, "restore", id=item["id"])["bills"] == edited["bills"]
    write(client, "restore", 409, version=hidden["version"], id=item["id"])
    write(client, "dismiss", 422, id=key)
    write(client, "update", 422, **fields(item, id=key))


def test_confirm_rename_update_and_remove_preserve_matches(client, w, monkeypatch):
    post(client, w, "2026-11-10", 60, kind="loan", what="Finance")
    paid = post(client, w, "2026-12-10", 65, kind="loan", what="Finance")
    item, = read(client)["candidates"]
    plan = write(client, "confirm", **fields(item, name="Car"))
    assert not plan["candidates"] and plan["taken"] == [paid]
    assert all(b["source"] == "Confirmed" and b["destination"] == w["loan"] for b in plan["bills"])
    first = next(b for b in plan["bills"] if b["remaining"])
    assert first["previous"] == 6000 and first["amount"] == 6500
    write(client, "confirm", 422, **fields(item))
    freeze(monkeypatch, date(2027, 1, 12))
    pid = post(client, w, "2027-01-11", 65, kind="loan", what="Finance")
    plan = read(client)
    assert plan["taken"] == [paid, pid] and not plan["candidates"]
    next_bill = next(b for b in plan["bills"] if b["remaining"])
    updated = write(client, "update", **fields(next_bill, date="2027-02-12", name="Auto", amount=75))
    assert not updated["candidates"] and updated["taken"] == [paid, pid]
    assert [r["amount"] for r in updated["bills"][:3]] == [6500, 6500, 7500]
    assert {r["rule"] for r in updated["bills"]} == {first["rule"]}
    due = next(b for b in updated["bills"] if b["remaining"])
    assert due["date"] == "2027-02-12" and due["previous"] == 6500 and due["name"] == "Auto"
    removed = write(client, "remove", id=due["id"])
    assert removed["candidates"][0]["id"] == item["id"]
    assert all(b["source"] == "Expected" for b in removed["bills"])
    with closing(db.connect()) as con:
        assert con.execute("SELECT count(*) FROM transactions").fetchone()[0] == 3
        assert con.execute("SELECT count(*) FROM recurring").fetchone()[0] == 0


def test_update_preserves_manual_links_and_future_exceptions(client, w):
    plan = add(client, w, freq="monthly")
    first, second, third = plan["bills"][:3]
    pid = post(client, w, "2026-12-17", 20, from_id=w["chk"], what="Partial")
    write(client, "link", id=first["id"], ids=[pid])
    write(client, "skip", id=third["id"])
    new = write(client, "update", **fields(second, amount=30, date="2027-01-21", account=w["sav"]))
    old, changed, skipped = new["bills"][:3]
    assert old["links"] == [pid] and old["remaining"] == 500 and old["account"] == w["chk"]
    assert changed["amount"] == 3000 and changed["account"] == w["sav"]
    assert skipped["date"] == "2027-02-21" and skipped["skip"]


def test_scheduled_and_future_activity_avoid_duplicate_estimates(client, w):
    for month in (9, 10, 11):
        post(client, w, f"2026-{month:02}-20", from_id=w["chk"])
    post(client, w, "2026-12-21", from_id=w["chk"])
    plan = read(client)
    assert plan["candidates"][0]["count"] == 3
    assert [r["source"] for r in plan["bills"] if r["date"].startswith("2026-12")] == ["Activity"]
    body = dict(label="Market", category_id=w["food"], amount=25, freq="monthly",
                from_account_id=w["chk"], next_date="2027-01-20", horizon_days=45)
    assert client.post("/api/recurring", json=body).is_success
    plan = read(client)
    assert not plan["candidates"] and not any(r["source"] == "Expected" for r in plan["bills"])
