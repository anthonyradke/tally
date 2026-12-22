"""Synthetic feed regressions. All balances, account IDs and transactions are invented."""
from contextlib import closing
from datetime import date

from app import bank, db, rules
from tests import test_bank
from tests.conftest import freeze
from tests.test_bank_review import cats, entries, setup_all
from tests.test_setup import prow

fake, linked = test_bank.fake, test_bank.linked
row = test_bank.row
DAY = "2026-09-20"
INBOX = "/api/bank/inbox"


def push(client, fake, *rows, removed=()):
    fake.push(added=rows, removed=removed)
    result = client.post("/api/bank/sync")
    assert result.is_success, result.text
    return result.json()


def start(client, fake, monkeypatch, *rows):
    freeze(monkeypatch, date(2026, 9, 30))
    fake.push(added=rows)
    assert client.post("/api/bank/sandbox/connect").is_success
    return setup_all(client)


def versioned(items):
    return {"ids": [x["id"] for x in items], "versions": {str(x["id"]): x["version"] for x in items}}


def accounts(client):
    return {x["name"]: x for x in client.get("/api/bank").json()["items"][0]["accounts"]}


def undo(client, result):
    return client.post(INBOX + "/undo", json={"operation_id": result["operation_id"]})


def test_unknown_account_rolls_back_valid_rows_and_cursor(client, linked, fake):
    with closing(bank.connect()) as b:
        before = tuple(b.execute("SELECT cursor,synced_at FROM items").fetchone())
        result = push(client, fake, row("good", "acc-chk", 13, DAY), row("bad", "missing", 22, DAY))
        assert result["synced"]["1"]["error"] == "ACCOUNTS_UNAVAILABLE"
        assert tuple(b.execute("SELECT cursor,synced_at FROM items").fetchone()) == before
        assert b.execute("SELECT error FROM items").fetchone()[0] == "ACCOUNTS_UNAVAILABLE"
        assert not b.execute("SELECT 1 FROM txns").fetchone()
        fake.accounts.append(dict(fake.accounts[0], account_id="missing"))
        assert push(client, fake, row("good", "acc-chk", 13, DAY), row("bad", "missing", 22, DAY))["synced"]["1"]["added"] == 2
        assert b.execute("SELECT error FROM items").fetchone()[0] is None


def test_reissue_reuses_entry_and_unresolved_removal_is_visible(client, fake, monkeypatch):
    deposit = prow("pay", "acc-chk", -100, DAY, "SUN PAYROLL", "Sun", "INCOME_WAGES", "HIGH")
    start(client, fake, monkeypatch, deposit)
    [original] = entries(client)
    result = push(client, fake, dict(deposit, transaction_id="replacement"), removed=["pay"])
    assert result["added"] == 0 and entries(client) == [original]
    with closing(bank.connect()) as b:
        assert tuple(b.execute("SELECT plaid_id,txn_id FROM txns WHERE status='linked'").fetchone()) == (
            "replacement", original["id"])
    push(client, fake, removed=["replacement"])
    acct = accounts(client)["Checking"]
    assert acct["reversals"] == 1 and entries(client) == [original]
    audit = client.get(f"/api/bank/audit/{acct['id']}").json()
    assert audit["matched"] == 0 and audit["reversals"][0]["txn_id"] == original["id"]
    assert push(client, fake, dict(deposit, transaction_id="again"))["added"] == 0
    assert accounts(client)["Checking"]["reversals"] == 0 and entries(client) == [original]


def test_ambiguous_reissues_do_not_auto_file(client, fake, monkeypatch):
    deposit = prow("pay", "acc-chk", -100, DAY, "SUN PAYROLL", "Sun", "INCOME_WAGES", "HIGH")
    start(client, fake, monkeypatch, deposit)
    result = push(client, fake, *(dict(deposit, transaction_id=k) for k in ("r1", "r2")), removed=["pay"])
    assert result["added"] == 0 and len(entries(client)) == 1
    assert [x["eligible"] for x in client.get(INBOX).json()] == [False, False]


def test_opening_credit_undo_and_later_difference(client, fake, monkeypatch):
    receipt = start(client, fake, monkeypatch, row("credit", "acc-chk", -80, DAY, "MYSTERY"))
    assert client.get("/api/setup").json()["receipt"] == receipt
    acct = accounts(client)["Checking"]
    assert acct["opening_count"] == 1 and acct["projected_balance"] == acct["ledger_balance"] == 90000
    for attempt in range(2):
        [item] = client.get(INBOX).json()
        assert item["opening"] and item["mask"] == "1111"
        response = client.post(f"{INBOX}/{item['id']}/accept", json={
            "category_id": cats(client)["Paycheck"], "version": item["version"]})
        assert response.status_code == 201, response.text
        assert accounts(client)["Checking"]["ledger_balance"] == 90000
        if attempt == 0:
            assert undo(client, response.json()).json()["count"] == 1
            assert not entries(client) and accounts(client)["Checking"]["ledger_balance"] == 90000
    push(client, fake, prow("next", "acc-chk", -12, DAY, "SUN PAYROLL", "Sun", "INCOME_WAGES", "HIGH"))
    assert accounts(client)["Checking"]["ledger_balance"] == 91200
    assert accounts(client)["Checking"]["bank_current"] == 90000


def test_existing_ledger_anchor_flag_does_not_initialize_offsets(client, linked, world, fake):
    with closing(bank.connect()) as b:
        b.execute("UPDATE accounts SET anchor=1")
        b.commit()
    push(client, fake, row("c", "acc-card", 8, DAY, "COFFEE"))
    [item] = client.get(INBOX).json()
    assert not item["opening"]
    assert client.post(f"{INBOX}/{item['id']}/accept", json={"category_id": world["food"]}).is_success
    assert accounts(client)["Card"]["ledger_balance"] == 800


def test_remap_preview_preserves_history_and_rejects_stale_choice(client, fake, monkeypatch):
    start(client, fake, monkeypatch, row("c", "acc-chk", 23, "2026-06-02", "GIFT"))
    checking = accounts(client)["Checking"]
    path = f"/api/bank/accounts/{checking['id']}"
    assert client.put(path, json={"tally_account_id": checking["tally_account_id"]}).is_success
    assert accounts(client)["Checking"]["since"] is None and len(client.get(INBOX).json()) == 1
    other = client.post("/api/accounts", json={"name": "Second", "kind": "cash"}).json()
    change = {"tally_account_id": other["id"]}
    preview = client.put(path, json={**change, "preview": True}).json()
    assert preview["affected"] == 1 and preview["since"] is None
    push(client, fake, row("more", "acc-chk", 24, DAY, "GIFT"))
    assert client.put(path, json={**change, "version": preview["version"]}).status_code == 409
    version = client.put(path, json={**change, "preview": True}).json()["version"]
    assert client.put(path, json={**change, "version": version}).is_success
    assert all(x["account_id"] == other["id"] and not x["opening"] for x in client.get(INBOX).json())


def test_wrong_mapping_wrong_side_and_stale_skip(client, fake, linked, world):
    path = f"/api/bank/accounts/{linked['Card']}"
    assert client.put(path, json={"tally_account_id": world["ira"]}).status_code == 422
    push(client, fake, row("o", "acc-chk", 23, DAY, "AUTOPAY"), row("i", "acc-card", -23, DAY, "PAYMENT THANK YOU"))
    a, b = client.get(INBOX).json()
    assert client.post(f"{INBOX}/{a['id']}/accept", json={"category_id": world["pay"], "to_id": world["sav"]}).status_code == 422
    filed = client.post(f"{INBOX}/{a['id']}/accept", json={"version": a["version"]})
    assert filed.status_code == 201, filed.text
    assert client.post(f"{INBOX}/{b['id']}/ignore").status_code == 409
    assert client.put(path, json={"tally_account_id": None}).status_code == 409
    assert undo(client, filed.json()).json()["count"] == 2
    assert len(client.get(INBOX).json()) == 2 and not entries(client)


def test_single_leg_history_never_picks_a_source(client, fake, monkeypatch):
    rows = []
    for i in (1, 2):
        rows.extend([row(f"out{i}", "acc-chk", 20 * i, DAY, "RIVER CARD PAYMENT"),
                     row(f"in{i}", "acc-card", -20 * i, DAY, "RIVER BANK AUTOPAY", "River Bank")])
    start(client, fake, monkeypatch, *rows)
    assert len(entries(client)) == 2
    assert push(client, fake, row("single", "acc-card", -63, DAY, "RIVER BANK AUTOPAY", "River Bank"))["added"] == 0
    [item] = client.get(INBOX).json()
    assert item["guess"]["from_id"] is None and not item["eligible"]


def test_add_all_rechecks_versions_and_ask_rules(client, fake, linked, world):
    push(client, fake, *(row(k, "acc-card", 20, DAY, "ORCHARD", "Orchard", pfc="TRANSPORTATION_GAS")
                         for k in ("a", "b")))
    before = client.get(INBOX).json()
    assert all(x["eligible"] for x in before)
    with closing(db.connect()) as con:
        rules.save(con, {"pattern": "Orchard", "match_type": "contains", "what": "Ask",
                         "auto_file": False, "category_id": world["food"]})
        con.commit()
    result = client.post(INBOX + "/accept", json=versioned(before)).json()
    assert result["skipped"] == 2 and result["added"] == 0 and not entries(client)
    assert client.post(INBOX + "/accept", json={"ids": [x["id"] for x in before]}).json() == []
    assert client.post(INBOX + "/batch", json={**versioned(before), "action": "add", "reviewed": True}).status_code == 409


def test_group_review_and_undo_restore_previous_rule(client, linked, fake, world):
    with closing(db.connect()) as con:
        old = rules.save(con, {"match_type": "key", "pattern": "m:Orchard", "what": "Before",
                               "auto_file": False, "category_id": world["food"]})
        con.commit()
    push(client, fake, *(row(k, "acc-card", 20, DAY, "ORCHARD", "Orchard") for k in ("a", "b")))
    rows = client.get(INBOX).json()
    request = {**versioned(rows), "action": "add", "save_rule": True, "what": "After", "category_id": world["gas"]}
    assert client.post(INBOX + "/batch", json=request).status_code == 422
    result = client.post(INBOX + "/batch", json={**request, "reviewed": True})
    assert result.is_success, result.text
    assert len(entries(client)) == 2 and result.json()["rule_id"] == old["id"]
    assert undo(client, result.json()).json()["count"] == 2
    assert undo(client, result.json()).status_code == 409
    with closing(db.connect()) as con:
        assert rules.get(con, old["id"]) == old
    assert push(client, fake)["added"] == 0 and not entries(client)
    assert len(client.get(INBOX).json()) == 2


def test_add_all_returns_actual_claims_and_rejects_undo_after_edit(client, linked, world, fake):
    push(client, fake, row("a", "acc-card", 3, DAY, "ORCHARD", "Orchard", pfc="TRANSPORTATION_GAS"),
         row("b", "acc-card", 4, DAY, "WHAT"), row("c", "acc-card", 5, DAY, "FARM", "Farm", pfc="TRANSPORTATION_GAS"))
    rows = client.get(INBOX).json()
    assert client.post(f"{INBOX}/{rows[0]['id']}/ignore").is_success
    result = client.post(INBOX + "/accept", json=versioned(rows)).json()
    assert result["added"] == 1 and result["skipped"] == 2 and result["ids"] == [rows[-1]["id"]]
    [entry] = result["entries"]
    assert client.put(f"/api/transactions/{entry['id']}", json={
        **entry, "what": "Mine", "amount": 3}).is_success
    assert undo(client, result).status_code == 409
    assert entries(client)[0]["what"] == "Mine"


def test_past_names_and_categories_change_only_as_requested_and_undo(client, linked, world, fake):
    push(client, fake, *(row(k, "acc-card", i, DAY, "ORCHARD", "Orchard") for i, k in enumerate(("a", "b", "c"), 1)))
    for item, category in zip(client.get(INBOX).json()[:2], (world["food"], world["gas"]), strict=True):
        assert client.post(f"{INBOX}/{item['id']}/accept", json={"what": "Orchard", "category_id": category}).is_success
    before = entries(client)
    [item] = client.get(INBOX).json()
    result = client.post(f"{INBOX}/{item['id']}/accept", json={
        "version": item["version"], "what": "Market", "past_ids": item["same"]["ids"]})
    assert result.is_success, result.text
    assert {e["what"] for e in entries(client)} == {"Market"}
    assert {e["category_id"] for e in entries(client)} == {world["food"], world["gas"]}
    assert undo(client, result.json()).is_success and entries(client) == before


def test_opening_pair_is_offset_per_account_and_undo_holds_after_empty_sync(client, fake, monkeypatch):
    start(client, fake, monkeypatch, row("a", "acc-chk", 12, DAY, "FARMSTAND"),
          row("b", "acc-card", -12, DAY, "REFUND STORE"))
    a, b = client.get(INBOX).json()
    assert a["guess"]["pair_id"] == b["id"] and a["opening"] and b["opening"]
    result = client.post(f"{INBOX}/{a['id']}/accept", json={"version": a["version"]})
    assert result.is_success, result.text
    assert all(x["ledger_balance"] == x["bank_current"] for x in accounts(client).values())
    assert undo(client, result.json()).is_success
    assert push(client, fake)["added"] == 0
    assert all(x["ledger_balance"] == x["bank_current"] for x in accounts(client).values())


def test_batch_suggestion_and_rule_drift_are_atomic(client, fake, linked, world):
    push(client, fake, *(row(k, "acc-card", 20, DAY, "ORCHARD", "Orchard") for k in ("a", "b")))
    result = client.post(INBOX + "/batch", json={**versioned(client.get(INBOX).json()), "action": "add",
                                               "reviewed": True, "category_id": world["food"], "what": "Orchard",
                                               "save_rule": True, "auto_file": False}).json()
    with closing(db.connect()) as con:
        assert not rules.get(con, result["rule_id"])["auto_file"]
        rules.save(con, {"what": "Newer decision"}, result["rule_id"])
        con.commit()
    assert undo(client, result).status_code == 409 and len(entries(client)) == 2
    assert not client.get(INBOX).json()


def test_setup_exposes_reserved_names_and_requires_income(client):
    assert "Investing" in client.get("/api/setup").json()["reserved_names"]
    for categories in ([{"name": "Lunch", "type": "Spending"}],
                       [{"name": "Investing", "type": "Money in"}]):
        assert client.post("/api/setup", json={"manual": True, "categories": categories}).status_code == 422
        assert client.get("/api/setup").json()["needed"]


def test_manual_setup_requires_a_tracking_choice_and_create_is_explicit(client, fake, monkeypatch):
    freeze(monkeypatch, date(2026, 9, 30))
    assert client.post("/api/setup", json={"manual": True, "name": "Checking"}).is_success
    fake.push(added=[row("a", "acc-card", 13, DAY, "NORTH")])
    result = client.post("/api/bank/sandbox/connect").json()
    assert result["matched"] == [] and not result["made"]
    options = client.get("/api/bank").json()["ask"]
    assert len(options) == 2 and all(option["suggested"] for option in options)
    card = next(x for x in options if x["kinds"] == ["card"])
    path = f"/api/bank/accounts/{card['id']}"
    preview = client.put(path, json={"preview": True, "create": True}).json()
    assert preview["affected"] == 1 and not client.get(INBOX).json()
    assert client.put(path, json={"create": True, "version": preview["version"]}).is_success
    assert accounts(client)["Card"]["ledger_balance"] == 5000
    assert client.get(INBOX).json()[0]["opening"]


def test_removal_never_claims_an_existing_unrelated_waiting_row(client, linked, fake, world):
    push(client, fake, row("one", "acc-chk", -23, DAY, "SUN PAYROLL"), row("two", "acc-chk", -23, DAY, "SUN PAYROLL"))
    a, b = client.get(INBOX).json()
    assert client.post(f"{INBOX}/{a['id']}/accept", json={"category_id": world["pay"]}).is_success
    push(client, fake, removed=["two"])
    assert accounts(client)["Checking"]["reversals"] == 1
    assert [x["id"] for x in client.get(INBOX).json()] == [b["id"]]
    assert client.post(f"{INBOX}/{b['id']}/pair", json={"txn_id": entries(client)[0]["id"]}).is_success
    assert accounts(client)["Checking"]["reversals"] == 0


def test_opening_keeps_original_amount_and_excludes_pending(client, fake, monkeypatch):
    initial = row("c", "acc-card", 12, DAY, "MYSTERY")
    start(client, fake, monkeypatch, initial, row("p", "acc-card", 7, DAY, "PENDING", pending=True))
    fake.push(modified=[dict(initial, amount=15)], added=[row("posted", "acc-card", 7, DAY, "POSTED", pending_id="p")])
    client.post("/api/bank/sync")
    acct = accounts(client)["Card"]
    assert acct["opening_count"] == 1 and acct["projected_balance"] == 6000
    for item in client.get(INBOX).json():
        assert client.post(f"{INBOX}/{item['id']}/accept", json={"category_id": cats(client)["Shopping"]}).is_success
    assert accounts(client)["Card"]["ledger_balance"] == 6000
