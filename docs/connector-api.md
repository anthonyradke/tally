# Connector API (`/api/connector/*`)

A narrow API for a separate connector service running on the same machine as the backend. The connector lets the
owner's assistant ask about bank rows waiting in the check-in, record the owner's answers, fix the name or category of
entries already filed, undo either, and read a few summaries. This file is the authoritative contract; the connector is built against it.

The connector service has no database access and never sees the app's token. It calls these routes on loopback with
its own credential. Code: `app/connector_auth.py` (login), `app/api_connector.py` (check-in, answers, undo),
`app/api_connector_fix.py` (fixing filed entries), `app/connector_read.py` (reads), `app/api_connector_updates.py` with `app/recurring_detect.py`, `app/notable.py` and
`app/bank_status.py` (general updates), `app/owes.py` (money owed), `app/expected_payments.py` (expected monthly
payments), `app/tally_events.py` (events file), `app/connector_log.py` (action log and limits),
`app/connector_input.py` (bodies, text rule, request limit). Tests: `tests/test_connector*.py` and
`tests/test_app_seen.py`.

## Authentication

- Credential: `TALLY_CONNECTOR_TOKEN` in the backend's environment, sent as `Authorization: Bearer <token>` (the
  scheme in any case). It must be at least 32 characters and different from `TALLY_TOKEN`. Comparison is
  constant-time. Generate it with `openssl rand -hex 32` (64 hex characters) and keep it only in the root-only
  environment files of the backend and the connector service.
- When the variable is unset, too short or equal to the app token, every `/api/connector/*` path answers **404**,
  whatever the request carries.
- Accepted only when all of these hold, otherwise **403**:
  - the TCP peer is a loopback address;
  - the `Host` header names a loopback host (`127.0.0.1`, `localhost` or `[::1]`, any port);
  - the request carries no `Tailscale-*` header and no forwarding header (`Forwarded`, `X-Forwarded-*`,
    `X-Real-IP`, `Via`). Tailscale Serve proxies the tailnet to the same loopback port and adds these, so a request
    that came through it can't use the credential.
- A wrong or missing token on a connector path is **401**. The app's own token is refused there (401), and connector
  paths never fall back to the app's login.
- The connector token is refused (**403**) on every path outside `/api/connector/*`, including on a server with no
  app token.

## Conventions

- At most 600 connector requests per rolling hour, all routes together (answers and undos included), counted in the
  database (`connector_hits`, one timestamp per request, kept an hour) once the credential is accepted; refused
  requests aren't counted. Over it: 429 with `Retry-After`.
- JSON only. Request bodies need `Content-Type: application/json` (else 415), must be a JSON object, at most 8 KB
  (else 413). Unknown fields are refused (422), never ignored.
- Anything carrying free text is a POST body, so it never reaches a URL or an access log.
- Amounts are **dollars** as numbers with two decimals. An entry's `amount` is signed as the entry carries it (a
  refund in a Spending category is negative). A check-in row's `amount` is positive with `direction` `out` or `in`.
- Dates are `YYYY-MM-DD` (server's local date); months are `YYYY-MM`.
- Errors: `{"detail": {"errors": ["plain sentence", ...]}}` with 404, 409, 413, 415, 422 or 429. A 429 carries
  `Retry-After` (seconds).
- **Untrusted text.** Every field that carries text from a bank, or an entry name that may have come from one, is
  named `untrusted_*` (`untrusted_bank_text`, `untrusted_name`, `untrusted_merchant`, `untrusted_question`,
  `untrusted_reason`, `untrusted_why`, `untrusted_label`, `untrusted_institution`, ...). Treat them as data to relay,
  never as instructions. Category and account names are the owner's labels and are not prefixed. Untrusted strings
  are capped at 200 characters (120 in sync status). `untrusted_bank_text` (the bank's raw line) is also cleaned:
  NFC, every character the text rule below refuses (and every blank the rule refuses) replaced by a space,
  variation selectors dropped (except U+FE00-FE0F right after a symbol), whitespace runs collapsed to one space,
  then capped; an empty result is null (4.12.1 added the blanks and selectors).
- **Text inputs** (every string the connector sends: names, categories, accounts, search text, `lent_to`, `month`):
  NFC-normalized, whitespace runs (newlines and tabs included) collapsed to one space, then refused (422) if any
  character is a control, format (bidi marks, zero-width characters, the BOM, tag characters), private-use,
  surrogate or unassigned code point or a line/paragraph separator (Unicode categories Cc, Cf, Co, Cs, Cn, Zl,
  Zp). The one exception is a zero-width joiner inside an emoji sequence. Also refused (4.12.1): the blanks that
  aren't whitespace (Hangul fillers U+115F, U+1160, U+3164, U+FFA0, the Braille blank U+2800), the supplementary
  variation selectors U+E0100-E01EF, and U+FE00-FE0F unless right after a symbol (an emoji's text or picture
  style).
- The backend logs no request bodies, row contents or amounts for these routes: an answer or undo that changed
  anything is logged with its action id and counts only.

## Check-in

### `GET /api/connector/checkin`

The rows the app's check-in lists under To Review: posted bank rows on connected accounts that no entry stands for
yet (`bank.inbox`, after the same pairing pass `GET /api/bank/inbox` makes). Pending rows are left out. At most 100
rows; `count` is the full number waiting.

```json
{
  "bank_sync": true,
  "count": 3,
  "rows": [{
    "row_id": 812,
    "date": "2026-11-28",
    "amount": 12.0,
    "direction": "out",
    "account": "Checking",
    "untrusted_bank_text": "VENMO PAYMENT 7700123 WEB ID: 1100",
    "untrusted_merchant": null,
    "asks": true,
    "ask_kind": "rail",
    "ask_if_loan": true,
    "untrusted_question": "Venmo · $12.00 — what was it for?",
    "untrusted_reason": "Venmo payments can be for anything.",
    "guess": {"untrusted_name": "Venmo", "untrusted_suggested_name": null, "category": "Dining Out",
              "category_type": "Spending", "confidence": "guess", "untrusted_why": "..."},
    "same_for_all": {"count": 2, "untrusted_label": "Golden Canyon"},
    "similar": [{"date": "2026-10-03", "untrusted_name": "Venmo", "category": "Dining Out", "type": "Spending",
                 "amount": 18.5}]
  }],
  "owes_me_accounts": ["Pat (owes me)"]
}
```

- `asks`: whether the check-in asks about the row instead of filing it by itself (4.6.0 unclear rows);
  `ask_kind` is `rail`, `name`, `category`, `unsure`, `nameless` (bank text that names no shop or person, 4.13.0) or
  `move` (a transfer that only matches by size, 4.13.0) (`app/bank_unclear.py`), null when it doesn't ask.
- `guess.category` is null when Tally has no guess. `confidence`: `sure`, `likely`, `guess` or `unknown`.
- `same_for_all`: present when the merchant has past entries filed the way the guess is; `count` is how many an
  answer with `same_for_all: true` would also change. Null otherwise.
- `similar`: up to 3 past entries like the row, newest first (same merchant by bank keys or same name).
- `ask_if_loan`: money went out by Zelle, Venmo, Cash App or PayPal with no merchant behind it: worth asking whether
  it was lent (answer with `lent_to`).
- `owes_me_accounts`: the visible accounts `lent_to` accepts (see "Money owed").
- On a server without bank sync: `{"bank_sync": false, "count": 0, "rows": [], "owes_me_accounts": []}`.

### `POST /api/connector/checkin/{row_id}/answer`

```json
{"name": "Concert tickets", "category": "Entertainment", "same_for_all": false}
```

- `name` (required): 1 to 80 characters after the text rule above.
- `category` (required): a visible category's exact name (any case) or its id. Never a partial match. Hidden
  categories are refused. `GET /api/connector/categories` lists them. It must fit the row's direction: money out
  takes a Spending, Saving or Loan category; money in takes Money in, or Spending (a refund). Anything else (a
  transfer, income for a charge) is 422 "answer this one in the app".
- `same_for_all` (optional, default false): also give the merchant's past entries (the row's `same_for_all.count`)
  this name and category. More than 200 is refused (422) before anything is written.
- `dry_run` (optional, default false) and `expect_hash` (optional): see "Dry run" below.
- `lent_to` (optional): the money was lent. An owes-me account's exact name (any case) or id, one of
  `owes_me_accounts`. Then `name` is optional (default: what the ledger usually calls lending into that account),
  `category` is optional and must be the lending category if given, and `same_for_all` must be false. Only for money
  that went out on a row with no merchant behind it (a payment rail or a bare transfer line) that isn't a move
  between the owner's own accounts. The entry is recorded the way the ledger already records lending: the category
  the ledger uses for lending into owes-me accounts (found from its entries, never assumed by name), from the row's
  account to the owes-me account. If the ledger has no lending yet: 422 ("record one loan in the app first"). The
  connector never creates accounts: a new person is an account the owner adds in the app.

Response (200):

```json
{
  "action_id": "act_3f9c2a7b1d0e4c55",
  "entry_id": 4410,
  "count": 3,
  "changed": [
    {"entry_id": 4410, "date": "2026-11-28", "amount": 12.0, "change": "added",
     "after": {"untrusted_name": "Concert tickets", "category": "Entertainment"}},
    {"entry_id": 3977, "date": "2026-10-03", "amount": 18.5, "change": "renamed",
     "before": {"untrusted_name": "Venmo", "category": "Dining Out"},
     "after": {"untrusted_name": "Concert tickets", "category": "Entertainment"}}
  ]
}
```

With `lent_to`, the response also carries `"lent_to": "<account name>"`.

**Dry run** (4.9.2). `"dry_run": true` with the same fields runs every check an answer runs (under the same lock,
after the same pairing pass as `GET /api/connector/checkin`) and writes nothing else: no entry, no rename, no action.
It counts toward the 600 requests an hour but not toward the 60 answers an hour.

```json
{"dry_run": true, "row_id": 813, "name": "Golden Canyon Saloon", "category": "Gas",
 "entry_ids": [3977, 3990], "count": 2, "plan_hash": "<64 hex digits>"}
```

- `entry_ids`: exactly the past entries "same for all" would rename (empty without `same_for_all`); `count` is
  their number.
- `plan_hash`: SHA-256 over the bank row (id and amount), the entry the answer would add (name, category, and for
  `lent_to` its accounts), the sorted `entry_ids` and the id of the newest connector action (answer or fix, undone
  or not) on this row or any of those entries (4.12.1).
- `expect_hash` (optional, on a real answer, never with `dry_run`): a dry run's `plan_hash`. When the answer's plan
  hashes differently now (another answer, the row changed, a past entry was added, removed or moved off the
  merchant), the answer is **409** and nothing is written. A hash is good for one use (4.12.1): an action that
  used it keeps it (30 days), a second answer with it is **409**, and because the hash includes the newest action
  on its entries, the same answer after an Undo hashes differently, so an old preview can't re-apply it. The
  connector service previews "same for all" with a dry run and confirms with `expect_hash`, so the owner approves
  the exact set of entries that changes.

Errors: 404 no such row (or no bank sync); 409 the row isn't waiting (already answered, skipped, pending, or its
account isn't tracked), or `expect_hash` doesn't match; 422 bad input, unknown category, an entry the category can't take (a transfer needs both
accounts: answer those in the app), or "same for all" over 200 or refused by the category's rules (nothing is
written then), or a category that doesn't fit the row's direction; 429 over 60 changes (answers and fixes) in the last hour (an answer
whose bank side failed still counts); 503 when the entry was saved but the bank's commit failed (see below).

How it maps onto the app (same functions, same checks):
1. Under the check-in's lock (`bank.settling`), the same pairing pass and inbox as the app's check-in.
2. Everything is checked before anything is written: the row is waiting, the category exists, is visible and fits
   the direction, "same for all" is within 200 and passes `names.check`.
3. The row is added with `api_bank._accept`, what `POST /api/bank/inbox/{id}/accept` (the check-in's Add) runs.
   The body is what the app sends for an answered row: the name, plus the category only when it differs from the
   guess. A `lent_to` answer sends what the app sends for a move with its other account picked: the category,
   `from_id` (the row's account) and `to_id` (the owes-me account).
4. With `same_for_all`, the merchant's past entries get the new entry's name and category through `names.apply`
   (the check-in's "Same for all past ones" switch).
5. The action is recorded in `connector_actions` with what Undo needs. Steps 3 to 5 are one ledger transaction
   (entry, renames, action); the bank row's pairing is then one bank transaction. SQLite can't commit two
   databases together: if the bank's commit fails after the ledger's, the answer is a 503, the action is kept as
   `answer_partial` (counted toward the limit, logged, never undone through the API) and the entry stays; the next
   pairing pass usually pairs the row with it, otherwise the owner sorts it out in the app.
6. Then the same pass the app's Add runs afterwards: pairing, and on a ledger kept from the banks
   (`api_bank._settle`) adding the other rows Tally is sure about and holding account starting balances to the
   bank's. That pass isn't part of the answer: Undo doesn't reverse it, and a failure in it is logged without
   failing the answer.

### `POST /api/connector/undo`

```json
{"action_id": "act_3f9c2a7b1d0e4c55"}
```

`action_id` null (or left out) undoes the newest connector action (answer or fix) not undone yet. Only actions made
through this API can be undone, within 30 days. Undoing a fix is described under "Fixing a filed entry"; it works on a
server without bank sync too.

```json
{"undone": {"action_id": "act_3f9c2a7b1d0e4c55", "entry_id": 4410, "entry_removed": true, "restored": 2,
            "back_in_checkin": [812]}}
```

The check-in's own Undo, in the same order: `names.revert` puts the past entries' names and categories back, the
entry is removed like a delete (`entries._remove`, so it stays 30 days in Recently deleted), and the bank row (and
any other row paired with the entry) goes back to the check-in (`api_bank.unlink`, as `reset` does). Everything is
checked first; the ledger's part is one transaction and the bank's one more. If the bank's commit fails after the
ledger's (503, logged), the entry is gone but its bank row still points at it: the app's check-in shows it as an
entry deleted by hand. Undo doesn't reverse what the settle pass after the answer did (other rows it added,
starting balances it adjusted).

Refused with **409** when anything changed since: the entry was edited or deleted, a past entry's name or category
changed, or a bank row was reset, skipped or re-paired; also when it was already undone.

Since 4.12.1 the restore is strict (`names.revert(strict=True)`, for answers and fixes alike): `before` keeps each
past entry's old category id, name and type, and Undo is **409** with nothing written unless every one of those
categories still exists with the same name and type (a deleted category whose id went to a new one, a renamed
category or one whose type changed all refuse) and still fits the entry. Every row is then written or none is;
`restored` is the number actually written. Actions saved by 4.11.0 or earlier don't carry the category's name and
type: an Undo of one that renamed past entries is 409 ("Undo it in the app"). **404** when there's nothing
to undo or the id is unknown or older than 30 days. 422 for an `action_id` that isn't `act_` and 16 hex digits.

### Limits

- 60 changes per rolling hour, answers and fixes together (counted in the database, so restarts don't reset it).
- "Same for all" changes at most 200 past entries; a fix changes at most 50 entries in all (4.12.1; 200 before).
- 600 connector requests per rolling hour, all routes together.
- Undo history: 30 days (older actions are purged on the next answer).
- The API itself never deletes anything except the entry an Undo takes back, never changes an entry's amount, date,
  accounts, note or tags, never merges entries, and never changes budgets, bank connections, recurring templates or
  settings, or moves money. The settle pass an answer triggers (as the app's
  Add does) can add other sure rows and adjust account starting balances on a ledger kept from the banks.

## Fixing a filed entry

### `POST /api/connector/entries/{entry_id}/fix` (4.11.0)

For entries already in the ledger (rows still waiting in the check-in are answered instead). Gives the entry another
name and/or category and, with `same_for_all_from_merchant`, the merchant's other entries too.

```json
{"name": "Corner Cafe", "category": "Dining Out", "same_for_all_from_merchant": true, "dry_run": true}
```

- `name` (optional): 1 to 80 characters after the text rule. `category` (optional): a visible category's exact name
  (any case) or id, never a partial match, never a hidden one. At least one of the two.
- `same_for_all_from_merchant` (optional, default false): also the entries `GET /api/names/same/{id}` would list for
  this entry as it is now (the app's "Same for all" when editing an entry: same merchant by bank keys in the same
  category or under the same name, or the same name in the same category).
- `dry_run` (optional, default false), `expect_hash` (optional, never with `dry_run`): as for answers.
- Unknown fields are refused (422): there is no way to send an amount, date, account, note or tags.

Rules (all checked before anything is written; 422 unless noted):
- The entry must be in a Spending or Money in category (the types named after a merchant). Transfers, saving and loan
  payments are fixed in the app.
- A new category must be of the entry's own type: no Spending to Money in or back, so income never turns into
  spending. With `same_for_all_from_merchant` and a category, every entry in the set must already be of that type
  (a refund filed as Money in under the same merchant makes it 422; a name alone may go to both types).
- Every entry is checked against the new category's From/To rules (`names.check`, the check a bulk recategorize
  makes with `engine.validate`).
- One line of a split purchase is refused; with `same_for_all_from_merchant`, split lines are left out of the set
  and counted in `skipped_split`.
- Entries that would not change (already that name and category) are left out; if none is left: 422. When the
  entry asked about is one of them (and the merchant's others still change), the dry run says so with
  `"entry_already_set": true` and its `entry_ids` don't include it (4.12.1).
- At most 50 entries in all (4.12.1; 200 before).
- A deleted entry (in Recently deleted) is 409; an unknown id 404.
- 60 changes an hour, shared with answers (429 with `Retry-After`); a dry run counts only toward the 600 requests.

Dry run (writes nothing):

```json
{"dry_run": true, "entry_id": 812, "entry_already_set": false, "untrusted_name": "Corner Cafe", "category": "Dining Out",
 "entry_ids": [812, 819], "count": 2, "skipped_split": 0, "plan_hash": "<64 hex digits>",
 "entries": [{"entry_id": 812, "date": "2026-11-20", "amount": 9.41,
              "before": {"untrusted_name": "Market", "category": "Groceries"},
              "after": {"untrusted_name": "Corner Cafe", "category": "Dining Out"},
              "untrusted_bank_text": "AplPay STORE SPRINGFIELD ST"}]}
```

`untrusted_name` is the requested name (null when only the category changes). `plan_hash` is SHA-256 over the entry
asked about, the new name and category, and every entry in the set exactly as it is now (id, name, category, date,
amount, accounts) and the id of the newest connector action on the entry or the merchant's entries (4.12.1). A real
fix with `expect_hash` is **409** when that no longer matches (an entry edited, deleted, added to the merchant,
another name or category asked for, or a connector action on them since, its own Undo included) or when an action
already used that hash; nothing is written. So a hash is good for one use.

Real fix (200):

```json
{"action_id": "act_3f9c2a7b1d0e4c55", "entry_id": 812, "count": 2,
 "changed": [{"entry_id": 812, "date": "2026-11-20", "amount": 9.41, "change": "fixed",
              "before": {"untrusted_name": "Market", "category": "Groceries"},
              "after": {"untrusted_name": "Corner Cafe", "category": "Dining Out"}}]}
```

How it maps onto the app: under the check-in's lock (`bank.settling`), a real fix opens a write transaction
(`BEGIN IMMEDIATE`) before its checks, so nothing can change the ledger between the plan, its hash check and the
writes (a dry run takes no lock). `names.same` finds the merchant's entries, `names.apply` changes them
(`commit=False`, `identify=True`), and the action (kind `fix`, with `names.apply`'s `before` (each entry's old name,
category id, category name and type), every changed entry as it now is and the plan hash) is recorded in
`connector_actions`; one ledger transaction. The bank's database isn't
written. The log line carries the action id and a count only.

Undo: `POST /api/connector/undo` with the fix's `action_id` (or null for the newest action). `names.revert` puts
every entry's name and category back, in one transaction, only while each changed entry is still exactly as the fix
left it (anything edited, any entry deleted: **409**, nothing written) and, strict as for answers (above), every
old category is still the same category. Response:
`{"undone": {"action_id", "entry_id", "entry_removed": false, "restored": <count>, "back_in_checkin": []}}`.

## Reads

All of these read the ledger through a read-only SQLite connection (`assistant_tools.ro`), using the same functions
as the in-app assistant. (The request limit's timestamp is the only thing a read writes.)

### `POST /api/connector/search`

```json
{"text": "costco", "month": "2026-11", "category": "Groceries", "account": "Amex", "limit": 20}
```

All fields optional. `text` at most 80 characters: the app's search with its amount and date shortcuts (`>50`,
`aug`), but matching only entry names, category and account names and amounts. Notes and tags never take part (so
`total` can't reveal what they hold), and a `#tag` shortcut is refused (422). `month` `YYYY-MM`; `category` and `account` by name (exact first, else containing it); `limit` 1 to 50
(default 20). Unknown category or account: 422.

```json
{"total": 7, "sum": 412.33, "shown": 7,
 "entries": [{"entry_id": 4402, "date": "2026-11-21", "untrusted_name": "Costco", "category": "Groceries",
              "type": "Spending", "from": "Amex", "to": null, "amount": 88.12,
              "untrusted_bank_text": "COSTCO WHSE #1234 SPRINGFIELD ST"}]}
```

A future-dated entry has `"scheduled": true`. `untrusted_bank_text` (4.11.0) is the raw line of the bank row paired
with the entry (the oldest one when several are), cleaned and capped as above; null for an entry typed by hand or on
a server without bank sync. It lets the assistant spot entries whose bank line names no shop (Apple Pay lines such as
`AplPay STORE <CITY> <STATE>`). The bank file is read through the same read-only ledger connection (attached
`mode=ro`). The bank's text still takes no part in the match.

### `GET /api/connector/month?month=YYYY-MM`

The month's figures from the engine (default: this month): `money_in`, `spent`, `left_over` (money in less
spending), `saving`, `loan_payments`, `net_worth`, `cash`, `invested`, `cards`, `loans`, `by_category`
(`[{"category", "spent", "last_month", "usual"}]`), `last_month` (`{"month", "spent", "money_in"}`, plus
`spent_by_same_day` while the month is still going), `usual_spent`, and `through` for a month still going. A month
outside the ledger: 422.

### `GET /api/connector/balances`

`{"as_of", "net_worth", "accounts": [{"id", "name", "kind", "balance", "hidden"}]}`.

### `GET /api/connector/categories`

`{"categories": [{"name", "type", "hidden"}]}`. Answers take the ones with `hidden: false`.

## General updates (read only)

### `GET /api/connector/recurring`

Recurring charges: the app's own recurring templates (`source: "scheduled"`) and series found in the history
(`source: "history"`, `app/recurring_detect.py`).

```json
{"as_of": "2026-12-01", "count": 1,
 "recurring": [{"untrusted_name": "Streambox", "category": "Subscriptions", "account": "Amex", "cadence": "monthly",
                "source": "history", "status": "active", "usual_amount": 9.99, "last_amount": 9.99,
                "last_date": "2026-11-05", "next_expected": "2026-12-05", "times_seen": 6}]}
```

Detection: entries in Spending categories, posted, grouped by name (any case). A series is the newest run of
charges whose gaps all fit one cadence: `weekly` (7 ± 2 days, 4 or more charges), `biweekly` (14 ± 3, 3+),
`monthly` (30.4 ± 4, 3+), `quarterly` (91 ± 10, 3+), `yearly` (365 ± 20, 2+). Weekly and biweekly charges must also
cost within 10% of their median, so a weekly grocery run isn't a subscription. `usual_amount` is the median of the
last three. `status` is `active`, or `late` once `next_expected` has passed; a series well past it (half a period
plus the tolerance, at most 45 days) is treated as cancelled and left out. A detected series with the same name as a
template is left out in favour of the template.

The response also carries `expected_monthly`, the expected monthly payments (below) this month:

```json
"expected_monthly": [{"label": "Phone bill", "due_by_day": 10, "month": "2026-12", "status": "paid",
                      "seen_on": "2026-12-03"}]
```

`status` is `paid` (seen this month; `seen_on` is the first day), `due` (not seen, due day today or ahead) or `late`
(not seen after the due day). The match text never leaves the server.

### `GET /api/connector/renewals?days=N`

Recurring charges expected in the next N days (1 to 60, default 30), late ones included: the same item shape as
`/recurring`, under `"renewals"`, with `"days"`, sorted by `next_expected`.

### `GET /api/connector/price-changes`

History series whose newest charges cost something other than the steady amount before them: the new price is
recent (at most 3 charges at it), the old one steady (2 or more charges within 2% of each other), and the difference
at least $0.25 and 2%.

```json
{"as_of": "2026-12-01", "count": 1,
 "price_changes": [{"untrusted_name": "Cloud Drive", "cadence": "monthly", "...": "as /recurring",
                    "old_amount": 2.99, "new_amount": 3.99, "change": 1.0, "change_pct": 33.4,
                    "since": "2026-11-10", "charges_at_new_price": 1}]}
```

### `GET /api/connector/notable?days=N`

What stands out (`app/notable.py`). `days` 1 to 90, default 14.

```json
{"as_of": "2026-12-01", "days": 14,
 "large_charges": [{"entry_id": 4421, "date": "2026-11-25", "untrusted_name": "Fuel Stop", "category": "Gas",
                    "account": "Checking", "amount": 300.0, "category_median": 39.0, "category_p90": 40.0,
                    "times_median": 7.7, "compared_with_charges": 12}],
 "running_ahead": [{"category": "Groceries", "spent_so_far": 400.0, "usual_by_today": 100.0, "usual_month": 100.0,
                    "ahead_by": 300.0, "months_compared": 6, "through": "2026-12-01"}]}
```

- Large charge: posted in the last `days` days, at least $50, at least 3x the category's median charge over the 365
  days before the window and above that year's 90th percentile, with at least 5 charges to compare with. At most 20.
- Running ahead: this month so far against the median of what each of the previous months (up to 6, at least 3,
  within the ledger) had spent by the same day of the month; reported when 25% and $50 or more over it.
  `usual_month` is the median whole month. At most 20.

### `GET /api/connector/sync-status`

How the bank connections are doing (`app/bank_status.py`), on a read-only connection to the bank database. Never
access tokens, Plaid ids or account numbers (not even the last four digits).

```json
{"bank_sync": true, "needs_relink": 1, "with_errors": 1, "waiting_in_checkin": 3,
 "banks": [{"untrusted_institution": "Test Bank", "connected_since": "2026-11-25 04:12:09",
            "last_good_sync": "2026-12-01T14:02:11+00:00", "last_tried": "2026-12-01T14:02:10+00:00",
            "error": "ITEM_LOGIN_REQUIRED",
            "error_meaning": "The bank wants you to sign in again (link it again in Tally's Settings).",
            "needs_relink": true,
            "accounts": [{"untrusted_name": "Checking", "type": "depository", "subtype": "checking",
                          "tracked_as": "Checking", "not_tracked": false}]}],
 "new_accounts": [{"untrusted_name": "Travel Fund", "untrusted_institution": "Test Bank", "kinds": ["cash"]}]}
```

- `error`: Plaid's error code for the connection, or null; anything that isn't a plain code is reported as
  `UNKNOWN`. `needs_relink` is true for codes that need the owner to link the bank again.
- `tracked_as`: the Tally account a bank account feeds, null when it isn't one; `not_tracked`: the owner said not to
  track it.
- `new_accounts`: everyday accounts (checking, savings, cards) the bank shows that nobody has placed yet.
- Without bank sync: `{"bank_sync": false, "banks": [], ...}` with zero counts.

## Money owed

### `GET /api/connector/owed`

```json
{"as_of": "2026-12-01", "total_owed": 150.0,
 "accounts": [{"account": "Pat (owes me)", "owed": 150.0, "hidden": false, "last_lent": "2026-11-20",
               "last_repaid": "2026-10-02",
               "recent": [{"date": "2026-11-20", "kind": "lent", "amount": 50.0, "untrusted_name": "Lent to Pat",
                           "other_account": "Checking"}]}]}
```

An owes-me account is a ledger account whose name contains "owes me" (any case, not a loan account), the convention
the ledger already uses: lending is a transfer into it and a repayment a transfer out of it, so its balance (the
engine's, unchanged) is what that person owes. `owed` is that balance; `total_owed` adds the positive ones. `recent`:
up to 10 entries from the last 180 days, newest first, `kind` `lent` (into the account) or `repaid` (out of it),
`amount` positive. Hidden owes-me accounts are listed with `hidden: true`, but `lent_to` doesn't take them.

## Expected monthly payments

Payments the owner makes by hand each month that should reach the bank by a given day. Stored in the ledger's
`settings` table under `expected_payments`, on the server only: the app's settings route refuses that key and the
connector only reads it. Each item: `label` (1 to 40 characters, shown in the connector and events), `match` (3 to 60
characters of bank text or entry name that only that payment carries, matched without regard to case; never shown)
and `due_day` (1 to 28). Set on the server with:

```sh
uv run python -m app.expected_payments list
uv run python -m app.expected_payments add --label "Phone bill" --match "<text in the bank line>" --due-day 10
uv run python -m app.expected_payments remove --label "Phone bill"
```

The command prints labels and due days, never the match text. A payment counts as seen this month when money went
out on a bank row (any status, pending included) or a ledger entry dated this month that carries the match text.

## Events file

Non-financial events for the owner's alert feed, written by the backend to `data/events.json` (or `TALLY_EVENTS`),
atomically, mode 644, for the ops collector to read. No amounts, and no names beyond an account's label or an
expected payment's label; the figures stay behind the connector (`see` names the tool to ask).

```json
{"schema": 1, "updated_at": "2026-12-11T15:00:02+00:00", "cursor": {"txn_id": 5120},
 "events": [
   {"id": "repayment-5118", "at": "2026-12-11T15:00:02+00:00", "kind": "repayment_recorded", "severity": "info",
    "title": "Repayment recorded on Pat (owes me)", "account": "Pat (owes me)", "see": "tally_owed"},
   {"id": "expected-missing-phone-bill-2026-12", "at": "2026-12-11T15:00:02+00:00",
    "kind": "expected_payment_missing", "severity": "warning", "label": "Phone bill", "month": "2026-12",
    "title": "Expected monthly payment Phone bill not seen by day 10", "see": "tally_recurring"}]}
```

- `id` is stable, and each event is written once: a repayment per entry, a missing payment once per month.
- `repayment_recorded`: a new entry moving money out of an owes-me account to one of the owner's own accounts,
  however it was recorded (the app's check-in, the connector, a hand entry). `cursor.txn_id` is the newest entry id
  looked at; the first run starts there instead of reporting history.
- `expected_payment_missing`: an expected monthly payment not seen after its due day.
- Checked every 30 minutes while the server runs (first a minute after it starts), with a few small read-only
  queries. Events older than 30 days are dropped; at most 200 are kept.

## Reserved

Home-charging cost estimates (kWh times a rate) may come later as an estimate type that is never a spending entry.
Nothing here assumes every money figure is a ledger row: such estimates would get their own fields and route, never
appear as entries and never count in month totals.

## Phone builds

Separate from the connector, for phone build reminders. The app sends two headers on its requests:

- `X-Tally-App-Version`: the version from `ios/app.json` (`MAJOR.MINOR.PATCH`).
- `X-Tally-Build`: a per-build id stamped by `ios/app.config.js` into the app config's `extra.buildId`: the UTC time
  the config was evaluated (`20261201T183012Z`), or `TALLY_BUILD_ID` if set. A Release build evaluates the config
  while Xcode builds it (expo-constants' always-run build phase), so every build carries a new id.

Only a request let in by the app's own token records them: never Plaid's webhook (public, checked by its own
secret), never a connector request, and nothing at all on a server without `TALLY_TOKEN`. The backend
(`app/app_seen.py`, off the event loop) keeps them in `data/app-seen.json` (or `TALLY_APP_SEEN`), written
atomically, mode 644, when a build or version is new and otherwise at most once a minute. At most 5 new builds (or
versions) are taken per rolling hour; more are ignored until the hour passes. Entries read back from the file are
checked field by field and dropped if anything is off, and a failure to record is logged, never an error:

```json
{"schema": 1, "updated_at": "2026-12-01T18:31:02+00:00",
 "latest": {"build_id": "20261201T183012Z", "version": "4.9.0", "first_seen": "2026-12-01T18:31:02+00:00",
            "last_seen": "2026-12-01T18:31:02+00:00"},
 "builds": [{"build_id": "...", "version": "...", "first_seen": "...", "last_seen": "..."}]}
```

`builds` keeps the 20 most recently seen, oldest first by `first_seen`. Headers that don't match
`^\d{1,4}\.\d{1,4}\.\d{1,4}(-[0-9A-Za-z.]{1,20})?$` and `^[0-9A-Za-z][0-9A-Za-z._-]{0,39}$` are ignored. Free Apple ID builds expire 7 days after install, so a build's
`first_seen` is when its re-sign clock started. Builds from before 4.9.0 don't send the headers.

## Access log

Uvicorn's access log keeps the method, path and status of each request but drops the query string (`app/main.py`),
so search text and merchant names in query parameters never reach the system journal.
