# Claude connector: coverage and the phone command inbox

<!-- COVERAGE-TABLE -->

## Phone command inbox (contract)

Phone-only data cannot be changed by the Worker: it lives in the app's Documents folder and only reaches R2 as a
backup. The connector's write tools for those sections queue **commands** in `commands/inbox.json`; the app applies
them through the section's own store and reports a result per command.

- `GET /commands/inbox` (app token) → `{ "commands": [Command] }`, oldest first.
- `POST /commands/ack` (app token) with `{ "results": [{ "id", "status": "applied" | "failed" | "rejected", "message"? }], "timeZone": "Europe/Rome" }`
  → `{ "recorded", "left" }`. Acknowledged commands leave the inbox; results go to `commands/results.json` (last 300),
  which the `command_status` tool shows to Claude. Acks of ids no longer in the inbox change nothing.
- `GET /commands/results` (app token) → `{ "results": [...] }`, newest first.

```
Command = { "id": UUID, "type": "<section>.<action>", "args": { ... }, "summary": "one readable line", "addedAt": ISO-8601 }
```

Rules for the app (`ClaudeCommandApplier` in NowfrogCore):

1. Apply in order, oldest first. Before applying, look the id up in the persisted ledger of applied ids: a known id is
   **not** applied again, its stored result is acknowledged again.
2. An unknown `type` is `rejected` ("unknown command type"). Any type whose section is `journal` or `diary` (any case)
   is `rejected` before anything else, even if a handler were registered: there is no Journal command.
3. A command whose target is missing (deleted on the phone meanwhile), locked (notes), or whose args do not decode is
   `failed` with a short reason; it is never retried.
4. Changes go through the section stores the screens use, so local notifications (Reminders, Calendar,
   Subscriptions), activity logs, search and the next backup follow as for a change made by hand.
5. Pull at launch (after the stores loaded) and every time the app becomes active; acknowledge in one POST, always
   with `timeZone` (`TimeZone.current.identifier`), also when there was nothing to apply (`results: []`), so the
   Worker can show Claude local times. After at least one command was applied, start a backup so the listing tools
   see the change soon.

Conventions: `day` = `"YYYY-MM-DD"`, `time` = `"HH:MM"` (24 h), both wall-clock in the phone's current time zone.
Amounts are decimal strings (`"12.50"`); transactions are signed (negative = money out). Colours `"#RRGGBB"`.
Ids are UUID strings. Items Claude creates get their UUID from the Worker (`reminderId`, `eventId`, …) and the app
must create them **with that id**. Optional fields that are absent are left unchanged on update; the explicit
`clearX: true` flags clear a value. `?` marks optional fields.

### Reminders (`Documents/Reminders`)

| type | args |
|---|---|
| `reminders.list_create` | `listId, name, colorHex?` |
| `reminders.list_update` | `listId, name?, colorHex?` |
| `reminders.list_delete` | `listId` (its reminders go with it, as in the app) |
| `reminders.create` | `reminderId, listId?` (absent: the default list)`, title, notes?, due?: {day, time?}, repeat?: Repeat, priority?: "none"\|"low"\|"medium"\|"high", flagged?, subtasks?: [string], link?` |
| `reminders.update` | `reminderId, listId?, title?, notes?, due?, clearDue?, repeat?, clearRepeat?, priority?, flagged?, subtasks?` (replaces all)`, link?, clearLink?` |
| `reminders.complete` | `reminderId, done` (completing a repeating reminder moves it to its next occurrence, as the app does) |
| `reminders.delete` | `reminderId` |

`Repeat = { frequency: "daily"|"weekly"|"monthly"|"yearly"|"every", weekdays?: [1-7] (weekly; 1 = Sunday),
monthDay?: 1-31 (monthly), unit?: "day"|"week"|"month"|"year" and n?: 1-999 (every), end?: day }`

### Calendar (`Documents/Calendar`)

| type | args |
|---|---|
| `calendar.calendar_create` | `calendarId, name, colorHex?` |
| `calendar.calendar_update` | `calendarId, name?, colorHex?, hidden?` |
| `calendar.calendar_delete` | `calendarId` (its events go with it) |
| `calendar.create` | `eventId, calendarId?` (absent: default)`, title, allDay, startDay, startTime?` (timed)`, endDay?, endTime?` (timed default: start + 1 h; all-day default: startDay)`, location?, notes?, alerts?: [minutesBefore], repeat?: EventRepeat` |
| `calendar.update` | `eventId, calendarId?, title?, allDay?, startDay?, startTime?, endDay?, endTime?, location?, notes?, alerts?, repeat?, clearRepeat?` (whole series; time fields overlay the event's current start/end) |
| `calendar.delete` | `eventId` (the whole series) |
| `calendar.occurrence_delete` | `eventId, day` (one occurrence of a repeating event: the app's "Delete This Event Only") |

`EventRepeat = { unit: "day"|"week"|"month"|"year", interval?: 1-999, weekdays?: [1-7], until?: day, count?: int }`.
Timed events use the phone's current time zone.

### Counters (`Documents/Counters`)

| type | args |
|---|---|
| `counters.create` | `counterId, name, symbol?, colorHex?, dailyGoal?` |
| `counters.update` | `counterId, name?, symbol?, colorHex?, dailyGoal?, clearDailyGoal?` |
| `counters.add` | `counterId, delta` (non-zero, −1000…1000) |
| `counters.set` | `counterId, todayTotal` (adds the difference to today's total) |
| `counters.undo` | `counterId` (the app's "Undo Last") |
| `counters.archive` | `counterId, archived` |
| `counters.delete` | `counterId` |

### Subscriptions (`Documents/Subscriptions/subscriptions.json`)

| type | args |
|---|---|
| `subscriptions.create` | `subscriptionId, name, amount?` (default "0")`, currency?` (default EUR)`, cycle: "weekly"\|"monthly"\|"quarterly"\|"yearly"\|"every-N-months", startDay?` (default today)`, nextRenewalDay?, remindDaysBefore?, category?, notes?, active?, paymentAccount?` |
| `subscriptions.update` | `subscriptionId` + any create field |
| `subscriptions.delete` | `subscriptionId` |

### Finance (`Documents/Finance`; only when Finance and amounts are shared with Claude)

| type | args |
|---|---|
| `finance.account_create` | `accountId, name, kind: bank\|card\|cash\|wallet\|savings\|investment\|property\|loan\|creditCard\|other, currency, openingBalance?, openingDay?, notes?` |
| `finance.account_update` | `accountId, name?, kind?, notes?, archived?` |
| `finance.account_delete` | `accountId` (as in the app) |
| `finance.transaction_create` | `transactionId, accountId, day, amount` (signed)`, payee?, category?, notes?` (source manual) |
| `finance.transaction_update` | `transactionId, accountId?, day?, amount?, payee?, category?, notes?` |
| `finance.transaction_delete` | `transactionId` |
| `finance.transfer` | `fromAccountId, toAccountId, amount, receivedAmount?, day, notes?` |
| `finance.budget_set` | `category, monthly?` (absent: remove the budget) |
| `finance.set_balance` | `accountId, balance, day` (the app's "Correct Balance": an adjustment transaction) |
| `finance.holding_create` | `holdingId, accountId, name, ticker?, isin?, units, price?, currency, costBasis?` |
| `finance.holding_update` | `holdingId` + any create field except accountId |
| `finance.holding_delete` | `holdingId` |

### Notes (`Documents/Notes`; never a locked note: the app fails the command)

Notes are found by `noteId` (front-matter id = the app's UUID) else by `path` (relative to Documents/Notes).
Creating and appending stay on the older `notes/inbox.json` (works with builds that predate this inbox).

| type | args |
|---|---|
| `notes.update` | `noteId?, path, title?, text?` (Markdown body without the title; replaces the body) |
| `notes.move` | `noteId?, path, folder?` (absent: top level) |
| `notes.pin` | `noteId?, path, pinned` |
| `notes.delete` | `noteId?, path` (to Recently Deleted) |
| `notes.restore` | `title` (the one note in Recently Deleted with that title, case-insensitive; none or several → failed) |
| `notes.erase` | `title` (same lookup; erases it for good) |
| `notes.folder_create` | `name` |
| `notes.folder_rename` | `name, newName` |
| `notes.folder_delete` | `name` (its notes go to Recently Deleted, as in the app) |

### Voice Memos (`Documents/Voice Memos`)

| type | args |
|---|---|
| `voiceMemos.rename` | `memoId, title` |
| `voiceMemos.move` | `memoId, folder?` (absent: top level) |
| `voiceMemos.favorite` | `memoId, favorite` |
| `voiceMemos.duplicate` | `memoId` |
| `voiceMemos.delete` | `memoId` (to Recently Deleted) |
| `voiceMemos.restore` / `voiceMemos.erase` | `title` (the one memo in Recently Deleted with that title; none or several → failed) |
| `voiceMemos.folder_create` / `folder_rename` / `folder_delete` | `name` / `name, newName` / `name` |

### Wardrobe (`Documents/Wardrobe`)

| type | args |
|---|---|
| `wardrobe.item_create` | `itemId, name, category, subcategory?, colors?: [string], seasons?: [spring\|summer\|autumn\|winter], brand?, size?, price?, currency?, purchaseDay?, store?, notes?, tags?: [string], wearsBeforeWash?` (no photo) |
| `wardrobe.item_update` | `itemId` + any create field |
| `wardrobe.item_delete` | `itemId` |
| `wardrobe.item_favorite` | `itemId, favorite` |
| `wardrobe.item_archive` | `itemId, archived` |
| `wardrobe.laundry` | `itemIds, state: clean\|dirty\|washing` |
| `wardrobe.wear` | `wearId, itemIds?, lookId?, day?` (default today)`, note?` |
| `wardrobe.wear_delete` | `wearId` |
| `wardrobe.look_create` | `lookId, name, itemIds, seasons?, notes?, tags?` (pieces laid out automatically) |
| `wardrobe.look_favorite` | `lookId, favorite` |
| `wardrobe.look_delete` | `lookId` |

### RSS (`Documents/RSS`; read state lives in the phone's cache)

Articles are found by their link in the phone's cache; feeds by their URL.

| type | args |
|---|---|
| `rss.set_read` | `links: [url], read` |
| `rss.mark_all_read` | `feedUrl?` (absent: every feed) |
| `rss.star` | `link, starred` |
| `rss.unsubscribe` | `feedUrl` (the Worker also stops fetching it) |
| `rss.feed_update` | `feedUrl, title?, folder?` (`""`: top level) |
| `rss.folder_create` / `folder_rename` / `folder_delete` | `name` / `name, newName` / `name` |
