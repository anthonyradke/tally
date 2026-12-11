<p align="center">
  <img src="docs/icon.png" width="112" height="112" alt="Tally icon">
</p>

<h1 align="center">Tally</h1>

<p align="center">A personal finance app for iPhone with bank sync, backed by a small self-hosted server.</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-Expo%20SDK%2057-000?logo=apple" alt="iOS, Expo SDK 57">
  <img src="https://img.shields.io/badge/Python-3.13-3776AB?logo=python&logoColor=white" alt="Python 3.13">
  <img src="https://img.shields.io/badge/FastAPI-SQLite-009688?logo=fastapi&logoColor=white" alt="FastAPI and SQLite">
  <img src="https://img.shields.io/github/v/tag/anthonyradke/tally?label=version" alt="Latest version">
</p>

Tally is a ledger for one person's money. Every entry is one row with a date, a name, a category, an amount and a
From and/or To account, and account balances are never stored: they are worked out from the entries each time
they're read, so nothing can drift out of sync. Transactions arrive from the bank through Plaid, Tally files the ones
it is sure of, and a short daily check-in covers the rest. It replaced a spreadsheet and is in daily use.

The backend (`app/`) holds the data and enforces every money rule; the iPhone app (`ios/`) keeps only a cache and
talks to it over a private network.

```mermaid
flowchart LR
  bank["Banks"] --> plaid["Plaid"]
  plaid -- "signed webhook" --> api["FastAPI backend"]
  api -- "/transactions/sync" --> plaid
  api --> db[("SQLite ledger<br/>integer cents")]
  app["iPhone app"] -- "HTTPS, bearer token" --> api
```

## Features

**Bank sync**
- Connects banks through Plaid Link, several in one session, and builds the ledger from up to two years of history.
- New transactions arrive through a signed webhook, with scheduled checks as a fallback. Rows Tally is sure of are
  added on their own, and each connected account is held at the bank's balance.
- The check-in lists what Tally wasn't sure of: swipe right to add a row as guessed, left to skip it. Payments to
  people (Venmo, Zelle) and merchants it hasn't seen ask a question first, and a fix can apply to the merchant's
  past entries too.

**Reading your money**
- Summary shows spending, income and what was left over for a day, week, month or year. Step back in time,
  pin a date for a side-by-side comparison or tap a month in the year chart.
- A month can be watched as a story: full-screen pages for where the money went, the biggest day, net worth and more.
- Insights opens on this month's category wheel. Trace the ring to compare shares and tap the center to see
  entries. Switch to Trends to compare days or months.
- Activity groups posted entries by day and folds scheduled entries into a separate row. Account filters can
  be renamed and reordered. Tap the magnifier or pull down gently to search. Search also matches the bank's own
  text and an entry's kind ("transfer", "refund"), and forgives plurals and typos.
- Accounts shows net worth, assets and debt over time. Expand the wallet to see full cards, hold one to change
  its position or open it for the account history. A custom photo can replace the engraved card face.
- An optional balance ticker at the top of every tab shows changes this month. Set its order, symbols and speed.

**Ask**
- A chat that answers questions about the ledger ("dining in November against October") from read-only tools. Changes
  it suggests, such as renaming a merchant everywhere or adding an entry, come back as cards with Apply and Undo.
- Entries can be attached to a question from a row's menu or select mode (up to 20), shown as chips like a quoted
  message.

**Everyday use**
- A keypad for entries typed by hand; offline ones wait on the phone and are sent exactly once.
- Eight themes (Classic, plus seven with a color glow and tinted backgrounds), each in light and dark, and a choice
  of app icons.
- Face ID lock and a blurred app-switcher cover.
- A separate connector API so another assistant can read the check-in and record answers (see
  [docs/connector-api.md](docs/connector-api.md)).

## Requirements

- A machine to run the backend: Python 3.13 and [uv](https://docs.astral.sh/uv/). SQLite is the only datastore.
- A Mac with Xcode to build the app, and an iPhone on iOS 16.4 or later. The design targets iOS 26 (Liquid Glass
  bars and tabs). The app uses native modules that Expo Go doesn't include, so it runs as its own build.
- A private network between the phone and the server, such as Tailscale.
- For bank sync, Plaid API keys and a public HTTPS path for the webhook. Without them the bank routes answer 404 and
  entries are added by hand.
- For Ask, a model CLI installed and signed in on the server (see [docs/development.md](docs/development.md)).

## Install

There is no App Store or TestFlight build and no packaged release: the backend runs from a checkout, and the app is
built and installed from Xcode. Both are under Build from source, with the full steps in
[docs/development.md](docs/development.md).

Without `TALLY_TOKEN` the backend has no login, which suits a local copy. With it, every request needs
`Authorization: Bearer <token>`, and `TALLY_OWNER` also requires the `Tailscale-User-Login` header that Tailscale Serve
adds. The app keeps the token in the iOS keychain.

## How it works

```mermaid
flowchart LR
  app["iPhone app<br/>Expo Router"] -- "HTTPS, bearer token" --> serve["Tailscale Serve"]
  outbox["Outbox<br/>offline entries"] --> app
  serve --> api["FastAPI<br/>validates every entry"]
  plaid["Plaid"] -- "webhook, one public path" --> api
  api -- "/transactions/sync" --> plaid
  api --> db[("tally.db<br/>entries in cents")]
  api --> bank[("bank.db<br/>bank rows, tokens")]
  db --> engine["engine.py<br/>balances on read"]
  api -- "read-only tools" --> ask["Ask<br/>model CLI"]
```

- The category type decides which accounts an entry needs (spending has a From, money in has a To, a transfer has
  both), and the API refuses anything else. Money is integer cents everywhere; dollars appear only in request
  bodies.
- Balances come from `app/engine.py`, which has no database access and is tested on its own.
- Bank rows live in their own database, which also holds Plaid's access tokens, never in the ledger. A row points at
  the entry it became, and every sync checks those pointers, so the two can't drift apart.
- The webhook route skips the API login and proves itself instead: its URL carries a secret, and each message must
  carry Plaid's ES256 signature over its exact body.
- Ask runs a model CLI on the server with its built-in tools turned off. Its only tools come from a small MCP server
  that opens the ledger read-only, and a suggested change is applied through the same route the app uses.
- The app stores nothing it can't rebuild. Entries made offline wait in an outbox keyed by a client-generated id,
  which the server treats as idempotent, so a retry never makes a duplicate.

[docs/architecture.md](docs/architecture.md) covers each subsystem.

## Build from source

```sh
uv sync && uv run pytest -q                                   # backend and its tests
uv run python scripts/seed_demo.py data/demo.db               # made-up demo data
TALLY_DB=data/demo.db uv run uvicorn app.main:app --port 8000 # serve it
cd ios && npm install && npm test && npm run typecheck        # app tests
EXPO_PUBLIC_TALLY_URL=http://localhost:8000 npx expo run:ios  # build into the simulator
```

[docs/development.md](docs/development.md) covers installing on a phone, the browser preview, Ask and Plaid on a
server, the full checks and releases.

## Layout

| Path | Contents |
|---|---|
| `app/engine.py` | Balance calculations, with no database access |
| `app/api*.py`, `app/main.py` | The JSON API, login and CSV export |
| `app/db.py`, `app/migrate.py` | Schema, connections and migrations |
| `app/bank*.py`, `app/plaid.py` | Bank sync: Plaid client, webhook, pairing, guesses and the check-in |
| `app/names.py`, `app/cleanup.py` | Renaming a merchant everywhere, and cleanup suggestions |
| `app/assistant*.py` | Ask: the CLI runner, read-only ledger tools, conversations and cards |
| `app/connector_*.py` | The connector API's login, answers and reads |
| `app/logos.py` | Merchant and bank logos and their brand colors |
| `tests/` | Backend tests, each against a throwaway database |
| `ios/src/app` | Screens, one file per route (Expo Router) |
| `ios/src/design` | Colors, themes, type and motion, the shared views, and the logic behind each screen |
| `ios/src/lib` | API client, outbox, server settings and lock |
| `ios/test` | App tests for the logic behind the screens |
| `scripts/` | Demo data and backups |
| `docs/` | Architecture, development and the connector API |

Release notes are in [CHANGELOG.md](CHANGELOG.md), and the app's design notes in [ios/DESIGN.md](ios/DESIGN.md).

## Known limitations

- Single user and single currency (USD). One shared token, not user accounts: the backend is meant for a private
  network and shouldn't be exposed to the internet as is.
- Apps signed with a free Apple ID expire after 7 days and have to be reinstalled from Xcode.
- Plaid checks most banks one to four times a day, so a purchase can take hours to appear even with the webhook.
  Plaid's Trial plan allows ten bank connections in total.
- Investment and loan accounts take their balances from the bank but not their transactions.
- Ask answers one question at a time.

## Credits

- The Ask chat's layout and motion follow the chat in [T3 Code](https://github.com/pingdotgg/t3code) (MIT). See
  [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

MIT. See [LICENSE](LICENSE).
