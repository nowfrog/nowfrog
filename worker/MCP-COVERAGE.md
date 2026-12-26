# Claude connector: coverage and the phone command inbox

## Coverage: every app action → connector tool

How to read it: **read** = no confirmation; **write** = applied at once (server data) or queued for the phone (phone
data, applied next time nowfrog is active; `command_status` reports applied / failed + reason); **confirm** = two-step
`confirm_action`, with the exact item pinned (id + fingerprint) when the pending action is created.

### Phone-only sections (command inbox)

| Section | App action | Tool | Kind |
|---|---|---|---|
| Reminders | list (by list, due, completed) | `reminders_list` | read |
| Reminders | new reminder (date, time, repeat, list, priority, notes, flag) | `reminders_create` | write |
| Reminders | edit any field, move to another list, flag | `reminders_update` | write |
| Reminders | complete / uncomplete | `reminders_complete` | write |
| Reminders | delete reminder | `reminders_delete` | confirm |
| Reminders | new list / edit list (name, colour) | `reminders_create_list`, `reminders_update_list` | write |
| Reminders | delete list (and its reminders) | `reminders_delete_list` | confirm |
| Reminders | subtasks, alerts as extra rows, attachments, Arrange/reorder | not exposed — UI layout or media; Claude can put steps in the notes |  |
| Calendar | list events in a window | `calendar_events` | read |
| Calendar | new event (all-day, time, repeat, alert, location, notes) | `calendar_create_event` | write |
| Calendar | edit event (whole series) | `calendar_update_event` | write |
| Calendar | delete event / series | `calendar_delete_event` | confirm |
| Calendar | delete this occurrence only | `calendar_delete_occurrence` | confirm |
| Calendar | new / edit / delete calendar | `calendar_create_calendar`, `calendar_update_calendar`, `calendar_delete_calendar` | write / write / confirm |
| Calendar | "Save for this event only" edits | not exposed — edits apply to the series; delete one occurrence + create a single event instead |  |
| Counters | list with today / total | `counters_list` | read |
| Counters | +1 / +n / −n, set today's total, undo last | `counters_add`, `counters_set`, `counters_undo` | write |
| Counters | new counter, edit, archive | `counters_create`, `counters_update` | write |
| Counters | delete counter | `counters_delete` | confirm |
| Subscriptions | list (amounts only with the amounts switch) | `subscriptions_list` | read |
| Subscriptions | new / edit (amount needs the amounts switch) | `subscriptions_create`, `subscriptions_update` | write |
| Subscriptions | delete | `subscriptions_delete` | confirm |
| Finance | overview, transactions, holdings (Finance switch + amounts) | `finance_overview`, `finance_transactions`, `finance_holdings` | read |
| Finance | add / edit transaction | `finance_add_transaction`, `finance_update_transaction` | write |
| Finance | delete transaction | `finance_delete_transaction` | confirm |
| Finance | new / edit / archive account | `finance_add_account`, `finance_update_account` | write |
| Finance | delete account (and its transactions) | `finance_delete_account` | confirm |
| Finance | transfer, correct balance, monthly budget | `finance_transfer`, `finance_correct_balance`, `finance_set_budget` | write |
| Finance | add / edit / delete holding | `finance_add_holding`, `finance_update_holding`, `finance_delete_holding` | write / write / confirm |
| Finance | investment plans: add / edit / pause / resume / delete (plan shown in `finance_holdings`) | `finance_add_plan`, `finance_update_plan`, `finance_pause_plan`, `finance_resume_plan`, `finance_delete_plan` | write / write / write / write / confirm |
| Finance | investment plan executions: list / correct / delete | `finance_plan_executions`, `finance_update_plan_execution`, `finance_delete_plan_execution` | read / write / confirm |
| Finance | import CSV/OFX, expected income, alerts, net-worth chart | not exposed — file import needs the phone; expected income/alerts are app-side planning UI (ask in a later round if wanted) |  |
| Notes | list / read (unlocked only) | `list_notes`, `read_note` | read |
| Notes | new note / add to a note | `create_note`, `append_note` (legacy `notes/inbox.json`) | write |
| Notes | rewrite, move to folder, pin | `update_note`, `move_note`, `pin_note` | write |
| Notes | add a picture at the end of a note (as the editor's Choose Photo stores it) | `notes_add_image` (`photo_base64` \| `photo_url`) | write |
| Notes | delete (to Recently Deleted) | `delete_note` | confirm |
| Notes | restore / erase from Recently Deleted | `notes_restore` / `notes_erase` | write / confirm |
| Notes | new / rename / delete folder | `notes_create_folder`, `notes_rename_folder`, `notes_delete_folder` | write / write / confirm |
| Notes | locked notes, file attachments, formatting toolbar, share/PDF | not exposed — locked notes stay behind Face ID; files and sharing need the phone |  |
| Voice Memos | list, transcript | `voice_memos_list`, `voice_memo_transcript` | read |
| Voice Memos | rename, move to folder, favourite | `voice_memo_update` | write |
| Voice Memos | duplicate, restore | `voice_memo_duplicate`, `voice_memo_restore` | write |
| Voice Memos | delete (to Recently Deleted), erase for good | `voice_memo_delete`, `voice_memo_erase` | confirm |
| Voice Memos | new / rename / delete folder | `voice_memos_create_folder`, `voice_memos_rename_folder`, `voice_memos_delete_folder` | write / write / confirm |
| Voice Memos | record, trim, share audio | not exposed — needs the microphone / audio editing on the phone |  |
| Wardrobe | items, looks | `wardrobe_items`, `wardrobe_looks` | read |
| Wardrobe | add item (category + type from the app's catalogue or custom, name optional; details; optional photo), edit (also a new photo), favourite, archive | `wardrobe_add_item`, `wardrobe_update_item` (`photo_base64` \| `photo_url`, `remove_background`) | write |
| Wardrobe | delete item | `wardrobe_delete_item` | confirm |
| Wardrobe | new look, favourite look | `wardrobe_create_look`, `wardrobe_update_look` | write |
| Wardrobe | delete look | `wardrobe_delete_look` | confirm |
| Wardrobe | photos, background removal, look canvas arrangement | not exposed — camera / image editing on the phone |  |
| Wardrobe | worn days, laundry | removed from the app (old `worn.json` and laundry fields are kept in the files, not shown) |  |
| Inventory | objects (name, brand, model, category, place path, quantity, barcode, photos; prices per piece and value = piece × quantity only with the amounts switch); filter by text, place (sub-places included), category | `inventory_items` | read |
| Inventory | add object (details, quantity, barcode, optional photo), edit (any field, add a photo, `remove_photo` + `photo_index` deletes one), the price needs the amounts switch | `inventory_add_item`, `inventory_update_item` (`photo_base64` \| `photo_url`, `remove_photo`, `photo_index`) | write |
| Inventory | delete object (with its photos) | `inventory_delete_item` | confirm |
| Inventory | eBay search and weekly re-pricing, places and categories management, physical books, the Wardrobe row | not exposed — the phone's eBay picker and Inventory screens |  |
| RSS (phone state) | mark read / unread / all read, star | `rss_mark_read`, `rss_star` | write |
| RSS (phone state) | rename / move feed, new / rename folder | `rss_update_feed`, `rss_create_folder`, `rss_rename_folder` | write |
| RSS | unsubscribe (server list + phone) | `rss_unsubscribe` | confirm |
| RSS | delete folder | `rss_delete_folder` | confirm |
| RSS | OPML import / export | not exposed — file exchange on the phone |  |

| Saved | add a link (a file's address is kept as the file) | `save_link` (Saved inbox) | write |
| Saved | add a file (base64 up to 10 MB, or its address) | `saved_add_file` (Saved files transit, deleted after the phone's ack) | write |
| Saved | list, filter by tag / unread / favourites | `saved_list` | read |
| Saved | tags, mark read / unread ("archive" = read), favourite, rename | `saved_update` | write |
| Saved | delete (with downloaded files) | `saved_delete` | confirm |
| Saved | retry, approve/ignore shared links, open/share files | not exposed — downloading and review happen on the phone |  |
| Photos | search (dates, things in the picture, PC labels: tags, colours, flags; titles, captions, OCR text, places, people, albums; every word must match; filters: category, type, year, no date, place, person, album, favorites, camera) | `photos_search` | read |
| Photos | categories (tags, colours, flags with counts, cover and group) | `photos_categories` | read |
| Photos | open a photo (thumbnail image + info) | `photos_get` | read |
| Photos | people, albums (queued albums included) | `photos_people`, `photos_albums` | read |
| Photos | title / caption | `photos_set_title` | write |
| Photos | favourite / unfavourite | `photos_favorite` | write |
| Photos | new album, rename, cover, add / remove photos | `photos_create_album`, `photos_rename_album`, `photos_set_album_cover`, `photos_add_to_album`, `photos_remove_from_album` | write |
| Photos | delete album (the photos stay) | `photos_delete_album` | confirm |
| Photos | name a person | `photos_name_person` | write |
| Photos | send to ExploreIT / SmileAI / Social draft / Saved | `photos_send_to` | write |
| Photos | change date and time, location (lat/lon; the phone names the place), rotate a photo by quarter turns — non-destructive edits, shown in `photos_get` as `edited` (queued ones with `pending: true`) | `photos_set_date`, `photos_set_location`, `photos_rotate` | write |
| Photos | revert a photo to its original (all edits, original date and location) | `photos_revert` | confirm |
| Photos | pixel edits (crop, adjustments, filters, markup), video trim, merge people, full-size originals, video, share sheet, Note / Journal / Reminder / FrogShop actions | not exposed — originals live on Google Drive and only the phone reads them; merging faces is a visual check |  |
| Photos | delete photos (1–50): the phone moves the originals to the Google Drive trash (restorable 30 days), hidden at once | `photos_delete` | confirm |
| Music | liked songs, playlists with their songs, followed artists, saved albums (queued changes included) | `music_library` | read |
| Music | search the catalog (songs, albums, artists) — YouTube Music innertube from the Worker | `music_search` | read |
| Music | like / unlike songs | `music_like`, `music_unlike` | write |
| Music | new playlist (optionally with songs), rename, add / remove songs | `music_create_playlist`, `music_rename_playlist`, `music_add_to_playlist`, `music_remove_from_playlist` | write |
| Music | playlist photo (Choose Photo: square crop, replaces the previous one) | `music_set_playlist_cover` (`photo_base64` \| `photo_url`) | write |
| Music | delete playlist | `music_delete_playlist` | confirm |
| Music | follow / unfollow artist, save / remove album | `music_follow_artist`, `music_unfollow_artist`, `music_save_album`, `music_remove_album` | write |
| Music | download songs, a playlist, an album or Liked songs for offline | `music_download` | write |
| Music | playback (play, queue, radio), Suggest less, removing a playlist photo, playlist order, Wrapped, settings | not exposed — playback was left out on purpose; the rest is UI |  |

### Hard exclusions

| Section | Status |
|---|---|
| Diary / Journal | not exposed — hard rule: no tool, no command type; the Worker refuses to queue `journal.*` / `diary.*` and `docKey` refuses Journal paths |
| Settings, Face ID lock, Claude switches | not exposed — only Andrea changes what Claude can see |

### Server-backed sections (changed directly)

| Section | App action | Tool | Kind |
|---|---|---|---|
| TV | library / lists, next episodes, history | `tv_library`, `tv_next_episodes`, `tv_history` | read |
| TV | mark episode(s) watched (or ticked without a date), season watched | `tv_mark_watched`, `tv_mark_season_watched` | write |
| TV | unmark season / untick episodes | `tv_unmark_watched` | confirm |
| TV | add show / follow / unfollow | `tv_follow` | write |
| TV | add to Watchlist / Seen / Favourites / custom list; remove from a list | `tv_add_to_list`, `tv_add_to_watchlist`, `tv_remove_from_list` | write |
| TV | new list / delete list (protected lists stay) | `tv_create_list` / `tv_delete_list` | write / confirm |
| TV | remove show entirely; clean up unused shows | `tv_remove_show` / `tv_prune_unused` | confirm / write |
| TV | add a screenshot to a show in Seen (JPEG only, base64 up to 10 MB or its address; sent as the app's `shot.jpg` to `admin/api/screenshots.php`, not downscaled: the app re-encodes to JPEG ≤ 1920 px, the Worker can't) | `tv_add_screenshot` (`photo_base64` \| `photo_url`) | write |
| TV | refresh metadata, delete a screenshot, share, stats, login, sync | not exposed — automatic on open, phone-only or login |  |
| Movies | lists, list contents, search | `movies_lists`, `movies_list`, `movies_search` | read |
| Movies | add (with rating/date), watched / log a watch, move, rate, change/remove date | `movies_add_to_watchlist`, `movies_mark_watched`, `movies_move`, `movies_rate`, `movies_set_date` | write |
| Movies | remove from a list / from all lists | `movies_remove_from_list`, `movies_remove_everywhere` | confirm |
| Movies | new / edit / reorder lists; refresh TMDB data | `movies_create_list`, `movies_update_list`, `movies_reorder_lists`, `movies_refresh_metadata` | write |
| Movies | delete list | `movies_delete_list` | confirm |
| Movies | add a screenshot to a film in a list (JPEG / PNG, base64 up to 10 MB or its address; bridge `upload_screenshots` with `tmdb_id` + `screenshots[]` named `IMG_<time>_1.<ext>` like the app; the server keeps one copy of the same image; public on the NowMovies site like the app's) | `movies_add_screenshot` (`photo_base64` \| `photo_url`) | write |
| Movies | delete a screenshot, offline posters, share, stats | not exposed — phone-only |  |
| Books | library, look up (ISBN or title) | `books_list`, `books_lookup` | read |
| Books | add, edit every field, progress / status, rating | `books_add`, `books_update`, `books_update_progress`, `books_rate` | write |
| Books | delete book, remove cover | `books_remove`, `books_remove_cover` | confirm |
| Books | new / rename / reorder lists, add to / remove from list, reorder a list | `books_create_list`, `books_rename_list`, `books_reorder_lists`, `books_add_to_list`, `books_remove_from_list`, `books_reorder_list` | write |
| Books | delete list | `books_delete_list` | confirm |
| Books | cover photo (JPEG / PNG / WebP, base64 or its address, at most 8 MB, BookFrog's limit; sent as a data URL to `bridge.php?action=uploadCover` like `BookFrogAPI.push(.uploadCover)`, which names the file and trashes the old one; the cover link is cleared as the editor does) | `books_add`, `books_update` (`photo_base64` \| `photo_url`) | write |
| Books | clear library, export/import | not exposed — wiping everything is too destructive for chat; phone files |  |
| Games | library, IGDB search | `games_list`, `games_search_igdb` | read |
| Games | add (IGDB or manual), edit status / rating / favourite / hidden / notes / dates / expected hours / lists | `games_add`, `games_update` | write |
| Games | delete game, remove save, delete screenshot | `games_delete`, `games_remove_save`, `games_delete_screenshot` | confirm |
| Games | attach / replace a save file (base64 up to 10 MB, or its address; a non-ZIP is packed into a stored ZIP keeping its name; staged in R2 `games/save-transit/` until confirmed, swept after 1 h) | `games_set_save` | confirm |
| Games | custom cover photo (JPEG / PNG / WebP as they are, the app re-encodes to JPEG which the Worker cannot; base64 up to 10 MB or its address; `cover_<id>_<ms base 36>.<ext>` to `api/covers` like `GamesStore.setCustomCover`, no thumbnail, then `cover` set and `coverUrl` cleared on the record) | `games_add`, `games_update` (`photo_base64` \| `photo_url`) | write |
| Games | add a screenshot (JPEG / PNG / WebP, base64 up to 10 MB or its address; content-hash name like the app; no thumbnail, HalfFrog serves the original instead) | `games_add_screenshot` | write |
| Games | new / rename / hide list; delete list | `games_create_list`, `games_rename_list`, `games_set_list_hidden` / `games_delete_list` | write / confirm |
| Games | log a play session (time played), today or on a past day | `games_log_session` | write (phone command) |
| Games | time played: totals, streaks, per game, every session with its id (phone backup) | `games_play_time` | read |
| Games | delete a logged session | `games_delete_session` | confirm (phone command) |
| Games | change a logged session | not exposed — delete it and log it again |  |
| Games | download saves, covers, screenshots, CSV, login | not exposed — binary transfer / phone-only / login |  |
| FrogShop | inventory (incl. trash), item, sales | `shop_inventory`, `shop_item`, `shop_sales` | read |
| FrogShop | add item (optional cover photo), add a photo (after the others; the first is the cover), rename / note / move, mark sold, restore, change price, attach listing link | `shop_create_item` (`photo_base64` \| `photo_url`), `shop_add_photo`, `shop_update_item`, `shop_mark_sold`, `shop_restore`, `shop_set_price`, `shop_attach_link` | write |
| FrogShop | throw away; delete forever (from trash) | `shop_trash`, `shop_delete` | confirm |
| FrogShop | photo reorder / delete, login, sync | not exposed — no backend route / login. Photos are uploaded by the Worker straight to `POST api/oggetto/<id>/foto` as the raw JPEG (≤ 2,000,000 bytes, as the app); the app shrinks to 400 px, the Worker cannot, so it takes JPEG only and refuses larger files |  |
| Social | queue, channels, activity | `social_queue`, `social_channels`, `social_activity` | read |
| Social | new post, edit draft, duplicate, move drafts, take back from Buffer. Edits and moves only on unscheduled pending / failed drafts (a scheduled one or a post in Buffer: `social_unqueue` first), so a confirmed schedule never changes behind it; a move is all or nothing | `social_create_draft`, `social_update_draft`, `social_duplicate_draft`, `social_move_drafts`, `social_unqueue` | write |
| Social | schedule, send now, delete draft, retry | `social_schedule_post`, `social_publish_now`, `social_delete_draft`, `social_retry` | confirm |
| Social | channel settings, restore channel, settings, refresh channels, check published | `social_update_channel`, `social_restore_channel`, `social_settings`, `social_refresh_channels`, `social_sync_status` | write |
| Social | retire channel, clear archive, check & fill | `social_retire_channel`, `social_clear_archive`, `social_fill_queue` | confirm |
| Social | photos on a draft: create with photos, add (at the end) / remove (by position) on edit. JPEG / PNG / WebP up to 10 MB each (`photo_base64` \| `photo_url`, more by `photo_urls`), each PUT raw to `api/v2/media` like the app, then the draft's `media` list; the channel's media rules as the app checks them (max items: X/Bluesky/Mastodon 4, LinkedIn 9, Pinterest 1, others 10 = BufferBuddy's cap; YouTube video only; Instagram Story exactly 1, Reel needs a video) refuse before any upload; "needs media" is a warning. Uploads are deleted again (`DELETE api/v2/media`) when a later photo or the draft write fails. Schedule/publish summaries name the media and pin them | `social_create_draft`, `social_update_draft` (`remove_media`) | write |
| Social | videos, GIFs, alt text, per-platform metadata, login | not exposed — videos and GIFs from the app (the shared photo check has no GIF), the app has no alt text field, metadata built by the app / login |  |
| Social | reorder queue | not exposed — the app has no such action (ordered by schedule); reschedule instead |  |
| Presence | metrics, papers, profiles | `presence_metrics`, `presence_papers`, `presence_profiles` | read |
| Presence | add / remove profile handle, take snapshot now | `presence_add_profile`, `presence_remove_profile`, `presence_snapshot_now` | write |
| Presence | Scopus/Scholar measured on the phone, Scopus key | not exposed — runs on the phone; key stays in the Keychain |  |
| RSS (server) | feeds, latest, add feed | `rss_feeds`, `rss_latest`, `rss_add_feed` | read / write |
| ExploreIT | photos and tags | `exploreit_photos` | read |
| ExploreIT | upload a photo (new post), edit tags / rating / like, profile captions and order | `exploreit_upload_photo` (`photo_base64` \| `photo_url`, `hashtags`, `rating` \| `liked`), `exploreit_update_photo`, `exploreit_set_caption`, `exploreit_order_profile` | write |
| ExploreIT | delete photo | `exploreit_delete_photo` | confirm |
| ExploreIT | downloads, login | not exposed — binary / login. Uploads go from the Worker to `POST api/photos` (multipart `photo`, `hashtags`, `rating`, `id`) as the app's; JPEG, PNG or WebP as is (the app converts HEIC on the phone), id = a UUID from the image's SHA-256 so the same image is not stored twice; ExploreIT makes thumb and view copies |  |
| SmileAI | library | `smileai_library` | read |
| SmileAI | tag / model / prompt, favourite | `smileai_update`, `smileai_favorite` (needs the server update) | write |
| SmileAI | delete | `smileai_delete` | confirm |
| SmileAI | upload, save, share, login | not exposed — binary / phone-only / login |  |
| Everywhere | did my phone change go through? | `command_status` | read |
| Everywhere | what happened across sections lately | `activity_summary` | read |
| Everywhere | approve / cancel a destructive action | `confirm_action`, `cancel_action` | — |

## Phone command inbox (contract)

Phone-only data cannot be changed by the Worker: it lives in the app's Documents folder and only reaches R2 as a
backup. The connector's write tools for those sections queue **commands** in `commands/inbox.json`; the app applies
them through the section's own store and reports a result per command.

- `GET /commands/inbox` (app token) → `{ "commands": [Command] }`, oldest first.
- `POST /commands/ack` (app token) with `{ "results": [{ "id", "status": "applied" | "failed" | "rejected", "message"? }], "timeZone": "Europe/Rome" }`
  → `{ "recorded", "left" }`. Acknowledged commands leave the inbox; results go to `commands/results.json` (last 300),
  which the `command_status` tool shows to Claude. Acks of ids no longer in the inbox change nothing.
- `GET /commands/results` (app token) → `{ "results": [...] }`, newest first.
- `GET /commands/files/<fileId>` (app token) → the bytes of a file staged for a command; `DELETE /commands/files/<fileId>`
  (app token) once the phone took it. See "Staged files" below.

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
   Before a handler runs, an "in progress" entry is written to the ledger and replaced by the result after: a command
   during which the app stopped (a crash, a kill) is acknowledged `failed` at the next launch, never run again.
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

### Staged files (photos Claude sends)

A tool parameter that takes a photo (`photo_base64` or `photo_url`, exactly one, at most 10 MB) is read by the shared
helper `worker/src/mcp/tools/file-input.ts` (`stagePhoto`): the type is checked on the magic bytes (JPEG, PNG or HEIC
for the phone sections), its location and camera metadata are removed (`stripPhotoMetadata`: JPEG APP1 EXIF/XMP,
APP13 IPTC and comments, keeping only the orientation; PNG eXIf/tEXt/iTXt/zTXt; WebP EXIF/XMP; every photo tool does
this, also those that upload to Andrea's public sites). It fails closed: a JPEG whose segments can't be followed up to
the first scan, a PNG chunk cut short or a WebP chunk that can't be read is refused, never passed on; stray bytes
between JPEG segments, everything after EOI / IEND and a truncated WebP EXIF/XMP at the end are dropped, the bytes go to R2 under `commands/files/<fileId>` (private: only the app token can read
them, never the connector), and the command carries `photo: { fileId, mime, bytes }`. The app downloads the file,
applies it through the section's own photo pipeline (on the phone, never a third-party service) and deletes it
(`ClaudeCommandHandlers.withStagedImage`). The bytes are untrusted: before any pipeline sees them, `StagedImage.check`
reads the format and pixel size from the header (JPEG SOF, PNG IHDR, HEIC `ispe`; ImageIO's properties too on iOS)
and refuses anything that is not JPEG, PNG or HEIC or is above about 100 MP; the pipelines decode only through ImageIO
thumbnails (`CGImageSourceCreateThumbnailAtIndex` with the section's maximum size, never `UIImage(data:)`). The ack deletes whatever is left of an acknowledged command's staged files
(failed, rejected); files whose command never reached the phone are swept after 30 days. At most 50 files / 200 MB
wait at a time.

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
| `finance.plan_create` | `planId, holdingId, fromAccountId, amount, day` (1-28)`, fee?, startDay?` (default today)`, active?` (one plan per holding; records what is due at once) |
| `finance.plan_update` | `planId` + any create field except holdingId (`active: false` pauses; resuming starts again from today) |
| `finance.plan_delete` | `planId` (what it bought and the money it moved stay) |
| `finance.plan_execution_update` | `executionId, planId?, units?, price?, amount?` (the broker's figures: units, cost basis and the debit move by the difference; confirmed) |
| `finance.plan_execution_delete` | `executionId, planId?` (reverts units, cost and its transactions; the month is not recorded again) |

### Notes (`Documents/Notes`; never a locked note: the app fails the command)

Notes are found by `noteId` (front-matter id = the app's UUID) else by `path` (relative to Documents/Notes).
Creating and appending stay on the older `notes/inbox.json` (works with builds that predate this inbox).

| type | args |
|---|---|
| `notes.update` | `noteId?, path, title?, text?` (Markdown body without the title; replaces the body) |
| `notes.add_image` | `noteId?, path, photo: StagedFile`: the editor's picture pipeline (at most 2048 px, JPEG 0.85, `Image.jpg` made unique in the note's `_Attachments/<id>/`), on an image line at the end; a locked note fails before the photo is downloaded and again if it was locked meanwhile |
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
| `wardrobe.item_create` | `itemId, name, category, subcategory?, colors?: [string], seasons?: [spring\|summer\|autumn\|winter], brand?, size?, price?, currency?, purchaseDay?, store?, notes?, tags?: [string], photo?: StagedFile, removeBackground?` (default true). The photo goes through New Item's pipeline (downscale, Vision subject lift, colours guessed when none are given); no subject found: shown as sent. A photo that cannot be had leaves the item added without it, with a note |
| `wardrobe.item_photo` | `itemId, photo: StagedFile, removeBackground?` (default true): replaces the item's photo as the editor's "Choose" does; `false` keeps the cut-out but shows the photo as sent |
| `wardrobe.item_update` | `itemId` + any create field |
| `wardrobe.item_delete` | `itemId` |
| `wardrobe.item_favorite` | `itemId, favorite` |
| `wardrobe.item_archive` | `itemId, archived` |
| `wardrobe.laundry`, `wardrobe.wear`, `wardrobe.wear_delete` | retired: no longer queued; the app acknowledges an old one and ignores it |
| `wardrobe.look_create` | `lookId, name, itemIds, seasons?, notes?, tags?` (pieces laid out automatically) |
| `wardrobe.look_favorite` | `lookId, favorite` |
| `wardrobe.look_delete` | `lookId` |

### Inventory (`Documents/Inventory`, section switch `inventory`, off by default)

Prices and values are per piece; an object counts `quantity` (1…99, absent: 1) times in every total.

| type | args |
|---|---|
| `inventory.item_create` | `itemId, name, brand?, model?, category?` (id or name; unknown: failed with the list), `place?` (id, path "Home › Bedroom" or name; a new one is added; `""`: none), `purchasePrice?, currency?, quantity?, purchaseDay?, barcode?, notes?, photo?: StagedFile`. The photo goes through New Object's pipeline (ImageIO downscale, Vision cut-out); a photo that cannot be had leaves the object added without it, with a note |
| `inventory.item_update` | `itemId` + any create field but `photo` (`""` clears brand, model, barcode, place); the current value and eBay tracking stay |
| `inventory.item_photo` | `itemId, photo: StagedFile`: added after the object's photos (the first stays the cover) |
| `inventory.item_photo_remove` | `itemId, photoName` (the photo's `original` file name in the backup): removed with its files; a name the object no longer has fails |
| `inventory.item_delete` | `itemId` (its photos are deleted too) |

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
| `saved.update` | `itemId, tags?, read?, favorite?, title?` (tags replace the list) |
| `saved.delete` | `itemId` (the item and its files) |

### Photos (`Documents/Photos/library.json`; only when Photos is shared with Claude)

Photos are referenced by manifest id (`photos/v1/manifest.json`). The tools validate ids against the manifest; the
app skips ids it no longer knows and reports them in the result message. An unknown album id fails. Reads apply the
`photos.*` commands still waiting on top of the backed-up `library.json`, so a queued album can be used at once.

| type | args |
|---|---|
| `photos.set_title` | `photoId, title?, caption?` (`""` clears; absent: unchanged) |
| `photos.favorite` | `photoIds: [id], favorite` |
| `photos.album_create` | `albumId` (lower-case UUID from the Worker)`, name, photoIds?` |
| `photos.album_rename` | `albumId, name` |
| `photos.album_delete` | `albumId` (the album only; the photos stay) |
| `photos.album_add` / `photos.album_remove` | `albumId, photoIds: [id]` |
| `photos.album_cover` | `albumId, photoId` |
| `photos.person_name` | `cluster` (integer, already the merge target)`, name` (`""` clears) |
| `photos.send` | `target: "exploreit"\|"smileai"\|"social"\|"saved", photoIds: [id]` (1–20)`, text?` (social only) — the phone sends the originals from Google Drive as its own Send action does; fails with a reason when Drive is not connected. Nothing is published: Social gets a draft; Saved gets one item per original (photo or video, its file name). |
| `photos.set_date` | `photoId, date` (local wall-clock time `YYYY-MM-DDTHH:MM:SS`, a real date, year 1826–2100) — non-destructive edit; the PC pipeline writes it into the original on its next run |
| `photos.set_location` | `photoId, lat, lon` (decimal degrees, 6 decimals; the phone looks up the place name) — non-destructive edit |
| `photos.rotate` | `photoId, degrees` (90 / 180 / 270, clockwise, relative to the current orientation; photos only, never videos) — non-destructive edit |
| `photos.revert` | `photoId` — removes every edit (crop, adjustments, filters, markup, trim, rotation) and restores the original date and location (confirmed) |

`photos_get` reads the phone's edit recipe `Documents/Photos/edits/<photoId>.json` (`{v: 1, id, path, updated, metaVersion,
date, location: {lat, lon}, rotate, render, recipe, videoTrim: {start, end}, originalDate?, originalLocation?}`; missing or
invalid: not edited) and applies the still-queued `photos.set_date` / `set_location` / `rotate` (adds, mod 360) / `revert`
(clears) on top, oldest first. It adds `edited: {date?, location?, rotate?, pixels?, videoTrim?, pending?}` only when
something is edited (`pixels: true` when a render exists; `pending: true` when queued commands contributed).

### Music (`Documents/Music/library.json`; shared with Claude unless Andrea switched Music off)

The library is read from the Spotifrog backup file the app keeps in step with the library (LibraryAutoBackup), with
the `music.*` commands still waiting applied on top. After a batch with music commands the app writes library.json at
once (not on Spotifrog's 30 s / hourly timing), before the backup. Song ids are YouTube video ids, album ids `MPRE…`
browse ids, artist ids `UC…` channel ids. `music_search` asks YouTube Music itself (innertube `search`, WEB_REMIX
client); the ids it showed are remembered (`mcp/music-seen.json`, last 500 each) so the write tools can take an id
alone. When the search is not reachable, the tools take "Title — Artist": the song then has no `id` and the phone
looks it up with its own search (`MusicCommandMatch`: same title, version tails like "(Live)" or "- Remastered" next,
by the wanted artist) and records what it picked in the result message, which `command_status` shows.

`Track = {id?, title, artists: [name], album?, albumId?, artistId?, durationSec?, artworkUrl?}` (no `id`: looked up).
A playlist is `playlistId` (the library's integer id) or `playlistRef` (UUID from the Worker for a playlist Claude
created; the phone keeps which playlist it became in its library state, so later commands find it).

| type | args |
|---|---|
| `music.like` | `tracks: [Track]` — songs not found are listed in the message ("not found: …"); none found: `failed` |
| `music.unlike` | `trackIds: [id]` |
| `music.playlist_create` | `playlistRef, name, tracks?: [Track]` — a ref already created is not created again ("already created") |
| `music.playlist_rename` | `playlistId \| playlistRef, name` |
| `music.playlist_cover` | `playlistId \| playlistRef, photo: StagedFile`: the playlist page's Choose Photo (`PlaylistCovers.save`: square, at most 1024 px, JPEG 0.8, `Documents/covers/playlist-<id>-<ms>.jpg`, the previous photo removed) |
| `music.playlist_delete` | `playlistId \| playlistRef, name` — `failed` when the playlist is now called something else (confirmed) |
| `music.playlist_add` | `playlistId \| playlistRef, tracks: [Track]` (appended; duplicates allowed, as in the app) |
| `music.playlist_remove` | `playlistId \| playlistRef, trackIds: [id]` (every copy) |
| `music.artist_follow` | `artist: {id?, name, artworkUrl?}` (no id: the phone's artist search) |
| `music.artist_unfollow` | `artistId, name?` |
| `music.album_save` | `album: {id?, title, artists, artistId?, year?, artworkUrl?}` (no id: the phone's album search) |
| `music.album_remove` | `albumId, title?` |
| `music.download` | one of `liked: true`, `playlistId \| playlistRef`, `album: {…}` (saved first, as the album page does), `tracks: [Track]` |

### Games (`Documents/Games/activity.jsonl`; the library itself is HalfFrog's and changed there directly)

| type | args |
|---|---|
| `games.logSession` | `sessionId, gameId` (HalfFrog id)`, title` (only for messages)`, minutes` (1–1440)`, at` (ISO-8601 instant with zone, not in the future; any past day) — logs a `played` event with that id; an id already in the log is not logged again ("already logged"). A game the phone does not have: one HalfFrog sync, then `failed`. |
| `games.deleteSession` | `sessionId` — appends a `removed` event; `failed` "session not found", or applied with "already deleted" |

The log is append-only. `{kind: "removed", removes: <event id>}` takes an event back: whoever reads the file leaves out
both lines (`ActivityLog.read()`, `activityFile()` in phone.ts). `games_play_time` gives the figures of the app's
`GameStats.play`; both sides are tested on `worker/test/fixtures/games-activity.json`.

**Builds without a command type** (here: before games-time-1) answer `rejected` "unknown command type" and the Worker
drops the command: it is not kept for the newer build. `command_status` shows it; send it again after updating the app.
