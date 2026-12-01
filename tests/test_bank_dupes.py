"""A bank signed in to again through Plaid Link is left out instead of connected twice (bank_dupes). Made-up data;
nothing reaches Plaid."""
from __future__ import annotations
import json
import pytest
from app import api_bank, bank, plaid
from tests.test_webhook import HookPlaid, sign, fake  # noqa: F401 (fixture)


class OneBank(HookPlaid):
    """Every connection is at the same bank; a token with "other" in it holds a different account."""
    def __call__(self, path, body, timeout=30):
        if path == "/item/get":
            return {"item": {"institution_id": "ins_bank"}}
        if path == "/accounts/get" and "other" in body["access_token"]:
            return {"accounts": [{"account_id": f"acc-{body['access_token']}", "name": "Joint", "mask": "9999",
                                  "type": "depository", "subtype": "savings", "balances": {"current": 5.0}}]}
        if path == "/accounts/get":
            n = body["access_token"]  # the same accounts, as Plaid gives them on a new connection: new ids
            return {"accounts": [{**a, "account_id": f"{a['account_id']}-{n}"} for a in self.accounts]}
        return super().__call__(path, body, timeout)


def result(token, mask="1111", inst="ins_bank", name="Test Bank"):
    return {"public_token": token, "institution": {"name": name, "institution_id": inst},
            "accounts": [{"id": "x", "name": "Checking", "mask": mask, "type": "depository", "subtype": "checking"}]}


@pytest.fixture
def one(monkeypatch, fake):  # noqa: F811
    f = OneBank()
    monkeypatch.setattr(plaid, "call", f)
    monkeypatch.setattr(api_bank, "_used", set())
    f.sessions["link-0"] = ["public-a"]
    return f


def items(client):
    return client.get("/api/bank").json()["items"]


def test_a_session_leaves_out_a_bank_already_connected(client, one):
    assert client.post("/api/bank/connect", json={"link_token": "link-0"}).status_code == 201
    one.sessions["link-1"] = [result("public-b"), result("public-c", inst="ins_new", name="New Bank")]
    r = client.post("/api/bank/connect", json={"link_token": "link-1"})
    assert r.status_code == 201, r.text
    first = items(client)[0]["id"]
    assert r.json()["already"] == [{"item_id": first, "institution": "Test Bank"}]
    assert len(r.json()["items"]) == 1 and len(items(client)) == 2
    assert one.exchanged == 2  # public-b was never exchanged
    # Plaid's SESSION_FINISHED for the same session changes nothing.
    msg = json.dumps({"webhook_type": "LINK", "webhook_code": "SESSION_FINISHED", "link_token": "link-1",
                      "public_tokens": ["public-b", "public-c"]}).encode()
    client.post("/api/bank/webhook/s3cret", content=msg, headers={"Plaid-Verification": sign(msg)})
    assert one.exchanged == 2 and len(items(client)) == 2


def test_the_webhook_reads_the_session_before_exchanging(client, one):
    client.post("/api/bank/connect", json={"link_token": "link-0"})
    one.sessions["link-2"] = [result("public-d")]
    msg = json.dumps({"webhook_type": "LINK", "webhook_code": "SESSION_FINISHED", "link_token": "link-2",
                      "public_tokens": ["public-d"]}).encode()
    client.post("/api/bank/webhook/s3cret", content=msg, headers={"Plaid-Verification": sign(msg)})
    assert one.exchanged == 1 and len(items(client)) == 1


def test_one_bank_signed_in_again_is_removed_at_plaid(client, one):
    client.post("/api/bank/connect", json={"link_token": "link-0"})
    r = client.post("/api/bank/connect", json={"public_token": "public-e"})
    assert r.status_code == 422 and "Test Bank is already connected" in r.text
    assert one.removed == ["access-e"] and len(items(client)) == 1


def test_another_login_at_the_same_bank_is_connected(client, one):
    client.post("/api/bank/connect", json={"link_token": "link-0"})
    one.sessions["link-3"] = [result("public-other", mask="9999")]
    r = client.post("/api/bank/connect", json={"link_token": "link-3"})
    assert r.json()["already"] == [] and len(items(client)) == 2
    assert client.post("/api/bank/connect", json={"public_token": "public-other2"}).status_code == 422  # repeats it


def test_connections_made_before_learn_their_institution(client, one):
    client.post("/api/bank/connect", json={"link_token": "link-0"})
    b = bank.connect()
    b.execute("UPDATE items SET institution_id=NULL, institution='Renamed'")
    b.commit()
    one.sessions["link-4"] = [result("public-f", name="Test Bank")]
    assert client.post("/api/bank/connect", json={"link_token": "link-4"}).json()["already"]
    assert b.execute("SELECT institution_id FROM items").fetchone()[0] == "ins_bank"
