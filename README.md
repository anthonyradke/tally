<p align="center">
  <img src="docs/icon.png" width="112" height="112" alt="Tally icon">
</p>

<h1 align="center">Tally</h1>

<p align="center">A personal finance app for iPhone with bank sync, backed by a small self-hosted server.</p>

<p align="center">
  <img src="https://img.shields.io/badge/iOS-SwiftUI%2026-000?logo=apple" alt="iOS, SwiftUI 26">
  <img src="https://img.shields.io/badge/Python-3.13-3776AB?logo=python&logoColor=white" alt="Python 3.13">
  <img src="https://img.shields.io/badge/FastAPI-SQLite-009688?logo=fastapi&logoColor=white" alt="FastAPI and SQLite">
  <img src="https://img.shields.io/github/v/tag/anthonyradke/tally?label=version" alt="Latest version">
</p>

Tally tracks spending, income and transfers for one person in US dollars. The ledger stores amounts in cents.
Each entry has a date, a name, a category and a source or destination account. The server calculates balances
from the ledger and shows bank balances separately so you can investigate differences.

## On iPhone

- **Summary** compares a day, week, month or year with the previous period. Drag across the chart or the curved
  scale to inspect a point. Tap Watch for a short recap of the month.
- **Activity** groups transactions by day. Pull down to search, filter by account or swipe to delete and undo.
  When you split a purchase, Tally keeps your share in spending and transfers the others to their
  `(owes me)` accounts. The first shares receive any extra cents.
- **Insights** shows the category mix, six-month trends, upcoming recurring bills, unusual spending and money owed.
- **Accounts** shows net worth, assets and debts. Fan out the wallet or hold a card to reorder it. Open a card
  to compare the bank balance, ledger balance, pending charges and entries waiting for review.
- **Bank Check-In** lets you add or skip posted entries individually or review them as a list. Pending charges
  stay separate until they post. Connecting banks requires Plaid.
- **Ask** streams replies and tool activity. Review suggested changes before applying them. Ask is optional.
- **Settings** controls appearance, app icons, Face ID, exports, bank connections and the offline queue.

## Run a local demo

Use Python 3.13 or later, [uv](https://docs.astral.sh/uv/) and a fresh temporary directory. The demo uses
synthetic transactions. Leave bank credentials unset.

```sh
uv sync --frozen
demo=$(mktemp -d)
export TALLY_DB="$demo/demo.db" TALLY_BANK_DB="$demo/bank.db"
export TALLY_RECEIPTS="$demo/receipts" TALLY_LOGOS="$demo/logos"
export TALLY_ASSISTANT_BIN="$demo/disabled"
uv run python scripts/seed_demo.py "$TALLY_DB"
uv run uvicorn app.main:app --host 127.0.0.1 --port 18099
```

On a Mac, open `ios/Tally.xcodeproj` in Xcode with the iOS 26 SDK or newer and the Metal Toolchain component.
Choose the Tally scheme and an iPhone simulator running iOS 26 or later. Xcode resolves the pinned LinkKit
package. Add `-tallyServer http://127.0.0.1:18099` to the private Debug scheme’s launch arguments, then run.
For a physical device, select your signing team and set the HTTPS address and token in the app.

Keep the API private. Without `TALLY_TOKEN` the local server has no login. When configured, the app stores its
token in Keychain. Manual entries are queued on disk and retried with a stable client ID.

See [iPhone setup and tests](ios/README.md), [server configuration](docs/development.md) and
[the connector API](docs/connector-api.md).

## Checks

```sh
uv run ruff check .
uv run pytest -q
# With the demo running and a matching simulator installed
xcodebuild test -project ios/Tally.xcodeproj -scheme Tally \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -parallel-testing-enabled NO
```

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
| `ios/Tally/` | SwiftUI screens, Metal shaders, networking and local storage |
| `ios/TallyTests/`, `ios/TallyUITests/` | Unit and simulator tests |
| `scripts/` | Demo data and backups |

See the [release notes](CHANGELOG.md) and [architecture](docs/architecture.md).

## Credits

- The Ask chat's layout and motion follow the chat in [T3 Code](https://github.com/pingdotgg/t3code) (MIT). See
  [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## License

MIT. See [LICENSE](LICENSE).
