# Architecture

How each part of Tally works, for anyone reading or changing the code. The [README](../README.md) has the overview.

## The ledger

Every entry is one row: a date, a name, a category, an amount in integer cents, and a From and/or To account. The
category's type decides which accounts an entry needs, and the API refuses anything that breaks the rule:

| Category type | From | To |
|---|---|---|
| Money in | no | yes |
| Spending | yes | no |
| Transfer | yes | yes |
| Saving, Loan | yes | optional |

Balances are never stored. `app/engine.py` works them out from the entries each time they're read, month by month,
and has no database access of its own, so it's tested directly. A loan or investment can carry a typed statement
balance for a month, which the engine takes as given from then on. Dollars appear only in request bodies and are
converted to cents once, on the way in.

Deleted entries go to Recently deleted for 30 days. Recurring templates post their entries ahead of time and can be
paused or skipped.

Search (`app/search.py`) takes shortcuts (`>50`, `aug`, `last week`, `#trip`) and plain words, every one of which has
to match the entry somewhere: its name, note, tags, category and accounts, the accounts' banks and kinds, words for its
kind ("transfer" finds transfers, saving and loan payments; "income", "refund"), and the bank's own text for the row it
came from. A word that matches no entry as typed is tried again without a plural or verb ending, then allowing one or
two slipped letters; a word that does match somewhere is never guessed at.

## Bank sync

`app/plaid.py` is a small client for Plaid's REST API using only the standard library. `app/bank.py` runs the sync:
it stores what Plaid sends in its own database (`TALLY_BANK_DB`, default `data/bank.db`, mode 600, which also holds
the access tokens), never in the ledger, and decides what each row becomes.

A row becomes an entry, best match first:

1. It pairs with an entry already in the ledger: same account, same size and direction, within a few days.
2. Its merchant has been seen before: the most common name and category among that merchant's earlier rows.
3. It is one side of a transfer: a row of the opposite sign and the same size on another connected account
   (`app/bank_moves.py`), so a card payment becomes one entry, not two.
4. Plaid's own category, mapped onto the ledger's by what earlier answers did with it.

Rows Tally is sure of are added on their own; the rest wait in the check-in. Payments to people (Venmo, Zelle), names
that are still the bank's raw text and new merchants under a catch-all category always ask (`app/bank_unclear.py`).
So does text that names no shop or person (`app/bank_nameless.py`: an Apple Pay line with only "STORE" and a town, a
bare deposit or check, a payment processor alone): such a row gets a neutral name ("Apple Pay purchase") and teaches
nothing, so one answer is never reused for the next row with the same text. A wire or real-time payment is known by
its sender. A transfer is filed by itself only when both rows say so in their own text, name the other side's bank,
or are text the owner's history always files as that move (`bank_moves.obvious`); a pair that only matches by size
is asked about ("was this a transfer from Savings, or money from someone?"), and a payment-app row is never paired
with a transfer between the owner's own accounts.
A row points at the entry it became, and every sync checks those pointers, so the ledger can be replaced without the
two drifting apart. Each connected cash or card account is anchored to the bank's balance.

New rows arrive through Plaid's webhook. Its route is the only one outside the API login: the URL carries a secret
(the last part of `PLAID_WEBHOOK_URL`), and each message must carry Plaid's ES256 signature over its exact body, under
five minutes old. As a fallback the server syncs every four hours (`TALLY_BANK_SYNC_HOURS`) and asks Plaid to check
the banks every two hours through the day (`TALLY_BANK_REFRESH_HOURS`). Opening the app asks again at most hourly.

First-time setup (`app/api_setup.py`) links banks in one Plaid Link session where Plaid allows it, proposes a ledger
account for each bank account, and builds the ledger from up to two years of history with a starter set of
categories.

## Names, logos and cleanup

`app/bank_names.py` turns bank text ("PURCHASE AUTHORIZED ON 09/12 TRADER JOE S #123") into a merchant's name.
Renaming an entry can rename every entry of that merchant (`app/names.py`), with Undo, and `app/cleanup.py` lists
merchants filed under several names or split across categories. `app/provenance.py` records who set each entry's
name and category (Tally by itself, the owner adding a guess as it was, or the owner by hand); Cleanup leaves the
owner's own entries out of every fix, and nothing it suggests applies without a tap.

Logos come from Plaid's logo for the merchant or bank first, then from logo.dev by the merchant's website
(`LOGO_DEV_KEY`), never by a fuzzy name search. They're cached in `TALLY_LOGOS` (default `data/logos`), a miss is
remembered for a month, and each logo's brand color is read from the PNG with the standard library
(`app/logo_color.py`) to tint an entry's page and a card's face. Pictures of real cards are stored with receipts.

## Ask

Ask is a chat about the ledger. Each question runs a model CLI on the server (`TALLY_ASSISTANT_BIN`) as a subprocess
with its built-in tools off and only one MCP server, `app/assistant_mcp.py`, which opens the databases read-only. The
CLI signs in from its own environment; Tally never reads that credential, and the child process gets an allowlist of
environment variables, so the app's token and the Plaid keys never reach it.

A suggested change (rename or recategorize entries, rename a merchant everywhere, add an entry) is checked with the
same code as the route that would make it and comes back as a card. Apply goes through that route and keeps what it
replaced, for Undo. React Native's `fetch` can't read a streamed body, so the app polls the answer every 250 ms; each
poll sends the last event it saw and gets back only what changed (`app/assistant_events.py`), which is how tool calls
show live as rows. One answer runs at a time, stopped after 180 seconds or 30 seconds without a poll.

A question can carry entries ("Ask about this", `app/assistant_cite.py`). The app sends only their ids (`cited`, at
most 20); the server checks them against the ledger, stores a snapshot of each from the ledger with the question, and
puts a line naming the ids before the question. The model reads them with the read-only `get_entries` tool, which
adds the bank rows each entry came from; text the bank wrote is passed in `untrusted_*` fields, and the system prompt
says to treat it as data.

## Connector API

A separate service on the same machine can read the check-in and money owed, and record answers, through
`/api/connector/*`. It has its own credential (`TALLY_CONNECTOR_TOKEN`), accepted only from a loopback peer with a
loopback `Host` and no forwarding headers, so it can't be reached through Tailscale Serve, and the app's token is
refused there. Answers reuse the check-in's own functions, at most 60 an hour, and only the connector's own unchanged
actions can be undone. Without the variable every connector path is 404. The contract is in
[connector-api.md](connector-api.md).

## Login and safety

With `TALLY_TOKEN` set, every request needs `Authorization: Bearer <token>`; with `TALLY_OWNER` too, the
`Tailscale-User-Login` header Tailscale Serve adds must match. Request bodies must be JSON, uploads are checked by
their magic bytes, and `/docs` and `/openapi.json` are off. Writes run in a thread pool, and a locked database answers
503 with `Retry-After` rather than failing.

## The app

The app is Expo Router, one file per screen under `ios/src/app`, with four tabs (Summary, Activity, Insights,
Accounts) and sheets for adding, the check-in, Ask and Settings. The logic behind each screen lives in plain modules
under `ios/src/design` (`trends.ts`, `period.ts`, `story.ts`, `ticker.ts`, `ledger.ts`), which the tests in `ios/test`
cover without rendering anything.

### Data

React Query caches every answer and keeps the last good ones on the phone, so a cold start paints at once and works
offline. Entries made offline wait in an outbox keyed by a client-generated id; the server treats that id as
idempotent, so a retry after a dropped response never adds a duplicate.

### The top of each tab

All four tabs share a title bar with Settings, Ask and Add (`ios/src/design/ui/TopBar.tsx`). Each tab starts
with an optional balance ticker that scrolls with the page. The tickers share one position across tabs.
Only the focused tab advances it. Activity keeps search and filters together below the ticker.

### Themes

`ios/src/design/theme.ts` builds one palette per theme and mode from Apple's system colors and the theme's own accent,
background, cards and glow (`themes.ts`). Summary and Accounts use the dark accent on a shared dark chart
surface in both modes. The glow sits behind each tab's stack so iOS can follow the page's scroll view.

### Order and names you set

The wallet's card order, Activity's filter order, names and visible accounts, and the ticker's order, symbols, shown
items and speed are kept on the phone
(`ios/src/design/prefs.ts`), like the theme. Dragging uses one component (`Sortable.tsx`) that runs the move on the UI
thread and hands back the new order when the item lands.

### Summary's periods

`/api/bootstrap` includes `daily`, a map from ISO dates to category IDs and signed cents. It groups posted
Spending and Money in rows from the same ledger snapshot as the monthly balances. Refunds reduce spending,
inactive categories retain their history and scheduled rows wait for their posting date. This lets Summary
and Insights change periods offline without storing transaction descriptions for every day. For older
servers, `useDaily` pages through the requested dates and keeps only dates, category IDs and amounts.

A day, week, month or year is compared with the periods just before it (28 days, 4 weeks, 3 months or 2 years), each
wholly inside the ledger, by the same point in the period, so rent on the 1st doesn't read as running ahead.

### Face ID

With the lock on, screens mount only after Face ID passes on a cold start, and links that arrive while locked wait
until it does.

## Backups

`scripts/backup-x1.sh` snapshots the live database with SQLite's online backup API, checks the copy with
`PRAGMA quick_check` before it replaces anything, and keeps the newest 30 nightly snapshots. Named snapshots, taken by
hand before a risky change, are never pruned.
