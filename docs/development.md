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

Open `ios/Tally.xcodeproj` and select the Tally scheme. Install the Metal Toolchain component if Xcode asks for it.
See the [native build and test instructions](../ios/README.md). HTTP connections are limited to loopback.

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

CI runs `uv sync --frozen`, `uv run ruff check .` and `uv run pytest -q`. Run the native tests separately on a Mac.

## Releases

Update `CHANGELOG.md`, `pyproject.toml` and `ios/Config/Base.xcconfig`, then run `uv lock`.
Settings displays the app version and build number sent with each request.
