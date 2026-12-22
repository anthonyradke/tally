# Tally for iPhone

Open `Tally.xcodeproj` and run the shared Tally scheme on an iPhone or simulator running iOS 26 or later. Install the Metal Toolchain in Xcode Settings → Components. Xcode resolves the pinned Plaid LinkKit package. The app uses Swift 6 and SwiftUI.

## Connection

On first launch, enter the Tally server address and optional bearer token. Test the connection, then save it. You can change it later in Settings → Server & Token. The app uses HTTPS and permits HTTP for loopback development. Saved credentials stay in this device’s Keychain.

For a private build, the optional ignored `Config/Local.xcconfig` can define `TALLY_SERVER` and `DEVELOPMENT_TEAM`. For an HTTPS address in an xcconfig file, use the form `https:/$()/example.invalid` so the double slash isn’t parsed as a comment. The address becomes part of the app bundle. Keep tokens out of build settings.

## Setup and review

On an empty ledger, Tally offers the bank accounts already on the server. You can link a new bank through Plaid or start with a manual cash account. Choose account names, card finishes, the history window and categories before filing entries. Settings → Preview Onboarding shows the same steps without connecting banks or changing the ledger.

Settings → Appearance → App Icon offers Original and nine dark and light pairs. To use the emerald and sapphire finish on one card, choose Liquid Glass during setup or open the card in Accounts and turn on Liquid Glass. Turning it off restores the underlying card color. A card picture takes precedence until you remove it.

Bank Check-In groups repeated charges from the same merchant. Credits stay separate from charges. Checks, payment apps and transfers remain individual reviews. Switch to List to review a single entry in a group.

In Settings → Rules & Memory, a smaller priority number wins. Choose Ask to review a prefilled suggestion or Auto-file to file valid matches. Preview & Backfill History excludes entries you edited by hand. Undo restores their previous names and categories.

## Local demo

From the repository root, use a new temporary directory for each demo.

```sh
demo=$(mktemp -d)
export TALLY_DB="$demo/demo.db" TALLY_BANK_DB="$demo/bank.db"
export TALLY_RECEIPTS="$demo/receipts" TALLY_LOGOS="$demo/logos"
export TALLY_ASSISTANT_BIN="$demo/disabled"
uv run --frozen python scripts/seed_demo.py "$TALLY_DB"
uv run --frozen uvicorn app.main:app --host 127.0.0.1 --port 18099
```

For a Debug simulator run, add `-tallyServer http://127.0.0.1:18099` under Run → Arguments in a private scheme. This override uses separate local storage for each demo address. Leave it out of shared schemes. Demo data alone does not enable bank linking or assistant responses.

Run the tests from the repository root with the simulator of your choice.

```sh
xcodebuild test -project ios/Tally.xcodeproj -scheme Tally \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO
```

The unit tests run offline. The navigation test skips when the loopback demo API is unavailable. It checks period control placement, all four tabs, transaction entry while the keyboard is visible, Settings, and Ask. It leaves the ledger unchanged.

### Bank and motion demos

For the opt-in tests, use `uv run python -m tests.serve_demo` instead of the server above. It creates two mapped accounts, three bank reviews and a pending authorization. The bank runs offline. The tests change this temporary ledger, so restart the demo server for each run. Stopping it removes both databases.

```sh
xcodebuild test -project ios/Tally.xcodeproj -scheme Tally \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' \
  -parallel-testing-enabled NO 'SWIFT_ACTIVE_COMPILATION_CONDITIONS=DEBUG TALLY_DEMOS'
```

## Data and recovery

The server sends integer cents for ledger reads. Entry requests convert cents to decimal dollars, and assistant citations already carry dollars. The app caches bootstrap data, card metadata and the latest 2,000 transactions under Application Support with complete file protection and backup exclusion. Each manual entry is queued on disk before transmission and retains its client ID across retries. Settings → Waiting to Send shows rejected entries and offers retry or discard.

The device lock defaults to enabled when biometrics are enrolled. It uses device authentication with passcode fallback at launch and after more than five minutes in the background.
