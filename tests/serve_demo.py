"""Disposable, loopback-only ledger and bank for the optional TALLY_DEMOS simulator tests."""
from contextlib import closing
from datetime import date, datetime, timezone
import os
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory
from unittest.mock import patch

import uvicorn


def populate():
    from app import bank, db, service

    now = datetime.now(timezone.utc).isoformat(timespec="seconds")
    with closing(db.connect()) as ledger, closing(bank.connect()) as b:
        balances = service.load(ledger).current.balances
        b.execute("INSERT INTO items(item_id,access_token,institution,synced_at,tried_at,color) "
                  "VALUES('demo','demo','Juniper Bank',?,?,'436B89')", (now, now))
        for aid, kind, mask, delta in [(1, "checking", "1038", -6230), (2, "savings", "9821", -15000)]:
            b.execute("INSERT INTO accounts(item_id,plaid_id,name,mask,type,subtype,tally_account_id,current,balance_at) "
                      "VALUES(1,?,?,?,'depository',?,?,?,?)",
                      (kind, kind.title(), mask, kind, aid, balances[aid] + delta, now))
        # Three posted reviews and one pending authorization that can't be accepted.
        rows = [(2, "Branch Transfer", 15000, False, None), (1, "Pine Street Books", 3840, False, "GENERAL_MERCHANDISE"),
                (1, "Greenway Market", 4260, True, "FOOD_AND_DRINK"), (1, "Sweetgreen", 2390, False, "FOOD_AND_DRINK")]
        for i, (account, name, amount, pending, category) in enumerate(rows):
            b.execute("INSERT INTO txns(plaid_id,account_id,date,raw,merchant,amount,pending,pfc) VALUES(?,?,?,?,?,?,?,?)",
                      (f"demo{i}", account, date.today().isoformat(), name.upper(), name, amount, pending, category))
        b.commit()


def serve(folder):
    for key in list(os.environ):
        if key.startswith(("TALLY_", "PLAID_")) or key == "LOGO_DEV_KEY":
            del os.environ[key]
    for key, name in (("DB", "demo.db"), ("BANK_DB", "bank.db"), ("BACKUPS", "backups"), ("LOGOS", "logos"),
                      ("RECEIPTS", "receipts"), ("ASSISTANT_BIN", "disabled")):
        os.environ["TALLY_" + key] = str(folder / name)
    os.environ.update(TALLY_BANK_SYNC_HOURS="0", TALLY_BANK_REFRESH_HOURS="0")
    subprocess.run([sys.executable, "scripts/seed_demo.py", os.environ["TALLY_DB"]], check=True)
    from app import main, plaid

    populate()
    offline = plaid.PlaidError("DEMO", "The demo bank is offline.")
    with patch.object(plaid, "enabled", return_value=True), patch.object(plaid, "call", side_effect=offline):
        uvicorn.run(main.app, host="127.0.0.1", port=18099)


if __name__ == "__main__":
    with TemporaryDirectory(prefix="tally-demo-") as directory:
        serve(Path(directory))
