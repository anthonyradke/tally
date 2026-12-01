# Development

How to run Tally locally, put it on a phone, set up bank sync and Ask on a server, and check and release a change.
The [README](../README.md) has the short version.

## Running the backend

```sh
uv sync
uv run python scripts/seed_demo.py data/demo.db          # made-up accounts and three months of entries
TALLY_DB=data/demo.db uv run uvicorn app.main:app --port 8000
```

`seed_demo.py` refuses to touch a file that already exists. Without `TALLY_DB` the backend uses `data/tally.db`, and
`TALLY_BANK_DB` (default `data/bank.db`) holds bank sync's rows and tokens. Other settings, all optional:

| Variable | What it does |
|---|---|
| `TALLY_TOKEN`, `TALLY_OWNER` | Require a bearer token, and the `Tailscale-User-Login` that Tailscale Serve adds |
| `TALLY_LOGOS`, `TALLY_RECEIPTS` | Where logos and receipts (and card pictures) are kept |
| `LOGO_DEV_KEY` | A logo.dev publishable key, for logos of names Plaid doesn't know |
| `TALLY_CONNECTOR_TOKEN` | Turns on the connector API ([connector-api.md](connector-api.md)) |

On a server it runs under systemd behind Tailscale Serve, bound to 127.0.0.1, with `TZ` set so the app's "today" is
local time.

## Running the app

The app needs native modules that Expo Go doesn't include, so it runs as its own build. `EXPO_PUBLIC_TALLY_URL` sets
the server it talks to first; it can be changed later in Settings › Server.

```sh
cd ios
npm install
EXPO_PUBLIC_TALLY_URL=http://localhost:8000 npx expo run:ios                 # simulator
npx expo run:ios --device --configuration Release                            # a connected iPhone
```

On a phone, `http://` works only for `localhost`; use the server's HTTPS address (Tailscale Serve gives one).

### On a phone with a free Apple ID

Run `npx expo prebuild --platform ios` once, open `ios/ios/Tally.xcworkspace`, and pick a Personal Team under Signing
& Capabilities. Then build with the command above, and trust the profile on the phone under Settings › General › VPN
& Device Management. Re-running the build installs over the old copy and keeps its cached data and queued entries.
Builds signed this way expire after 7 days. If Xcode reports that no profile was found, build with `xcodebuild
-allowProvisioningUpdates` and your team ID set as `DEVELOPMENT_TEAM`, then install the `.app` with
`xcrun devicectl device install app`.

`expo prebuild` rewrites the scripts in `ios/package.json`; leave that change uncommitted.

### Browser preview

For layout work without a phone, `npx expo start --web --port 8082` plus `node scripts/preview.mjs` serves the web
build and the API from one origin on `http://127.0.0.1:8090`. `API_PORT=8001` points it at a backend on another port.
SF Symbols draw as simple stand-ins on the web, and Face ID and Plaid Link don't run there.

## Bank sync on a server

Set `PLAID_CLIENT_ID`, `PLAID_SECRET` and `PLAID_ENV` (`sandbox` or `production`). For new transactions to arrive
within minutes, set `PLAID_WEBHOOK_URL` to a public HTTPS address that reaches `/api/bank/webhook/<secret>`, where
`<secret>` is a long random string; Tally points every connection at it when it starts. Without the webhook the server
still syncs every four hours. `TALLY_BANK_SYNC_HOURS` and `TALLY_BANK_REFRESH_HOURS` change the schedule, and 0 turns
either off. Without Plaid keys every bank route answers 404 and the app hides bank features.

## Ask on a server

Ask runs a model CLI (`TALLY_ASSISTANT_BIN`, default `~/.local/bin/claude`; `TALLY_ASSISTANT_MODEL`,
`TALLY_ASSISTANT_EFFORT`, `TALLY_ASSISTANT_TIMEOUT`, 180 s). It needs a sign-in in its environment
(`CLAUDE_CODE_OAUTH_TOKEN` from `claude setup-token`) and `CLAUDE_CONFIG_DIR` pointing at a writable folder, where the
CLI keeps its sessions. Without them `/api/assistant/status` says why and the app shows it; nothing else changes. The
tests never run the CLI: they replay `tests/fixtures/assistant_stream.jsonl`, a recorded stream on demo data.

## Checks

These run on every push to `main` (`.github/workflows/check.yml`) and should pass before a commit:

```sh
uv run ruff check . && uv run pytest -q                    # backend
cd ios && npm test && npm run typecheck && npx expo lint   # app
```

Backend tests each run against a throwaway database. App tests cover the logic behind the screens (the modules in
`ios/src/design`) with Node's test runner, without rendering anything.

## Releases

Versions follow semver and are logged in `CHANGELOG.md`. A release sets the same number in `pyproject.toml`,
`ios/app.json` and `ios/package.json` (then `uv lock` and `npm install` to update the lock files) and is tagged
`vX.Y.Z`. The app shows the version it was built with in Settings, and sends it with each request, so the server can
tell which build a phone runs.
