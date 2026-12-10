# nowfrog — the personal super app (overall design)

Date: 2026-12-08 · Status: draft for review · Mockups: https://claude.ai/artifact/TPqB2Esni5vFUQY5wmrE8K

## 1. Intent

Andrea has built, over two years, a family of personal web apps (games, TV shows, movies, books, shop inventory, photos, AI media, social scheduling) plus a native iOS music app (Spotifrog). Each works, but they live in separate places. nowfrog is **one native iPhone app that brings all of them together and adds what is missing** (journal, voice memos, wardrobe, reminders, finance, subscriptions, counters, RSS, online presence), so that his whole life — digital and not — is managed from one place.

Guiding principle (Andrea's words, repeated): **the existing apps are an incredible base. Every section starts from the existing app — its features, logic and where possible its look — and adapts and improves it. Nothing gets reinvented.** Where a web app exists, nowfrog is a native client of its existing backend; bugs found along the way are fixed in the original backend.

## 2. Goals, non-goals, anti-goals

Goals
- One iOS app, interface in English, iOS 27 "Liquid Glass" look (native SwiftUI glass, floating tab bar, large titles).
- Every feature of every integrated app is present in nowfrog, optimised for the phone.
- Works offline: every section opens without network; changes queue and sync later.
- Data that does not belong to a server lives as **open-format files in tidy folders** visible in the Files app, so it is exportable and backed up.

Non-goals
- App Store distribution, other users, Android.
- Replacing the web apps: they keep working in parallel (useful from the PC).

Anti-goals (failure even if it "works")
- Spotifrog looking or behaving differently from today. It is ported **1:1**, design included.
- Any section that is poorer than the web app it replaces.
- Data locked in an opaque store that can't be read without the app.
- Plain-text credentials in the repository.

## 3. Constraints

- **No Mac.** Development on Windows; builds only on GitHub Actions (macOS runner, unsigned IPA), as Spotifrog already does (`.github/workflows/ios-build.yml`, ~5.5 min/build, ~200 macOS min/month on a private repo). Repo stays **private**.
- **SideStore with a free Apple ID**: 3 active apps including SideStore itself; every app extension uses one; 10 App IDs per week; 7-day refresh. Therefore: nowfrog = 1 slot, **one** widget extension = 1 slot (all widgets, Control Center controls and Live Activities inside it). No share extension (use Shortcuts instead). Spotifrog stops being a separate app.
- No push notifications, no iCloud/CloudKit: only **local notifications**; sync goes through Andrea's own servers.
- Backends already exist on two platforms:
  - Cloudflare (Worker + D1 + R2, token auth): HalfFrog, FrogShop, ExploreIT, BufferBuddy, SmileAI (`cloud-ai`), AM Portfolio.
  - Bluehost (PHP + JSON files, token auth): TVfrog (standard edition, **not** Stefy Edition), NowMovies, BookFrog.
- Several project folders contain plaintext credentials (`CREDENTIALS.md`, TVfrog `README.md`). Secrets never enter the nowfrog repo; the app stores tokens in the Keychain.

## 4. Approaches considered

| | Approach | Trade-off | Outcome |
|---|---|---|---|
| A | Expo / React Native like Spotifrog, Swift modules where needed | Reuses Spotifrog as is; one more JS layer | Recommended by Claude, **not chosen** |
| B | **Native Swift/SwiftUI; Spotifrog ported to Swift** | Best Apple fidelity, one uniform codebase; Spotifrog port is a big phase | **Chosen by Andrea** |
| C | PWA / web wrapper | Fast, but no real widgets, glass, recorder or Vision | Rejected |

Within B, Spotifrog's YouTube layer stays **`youtubei.js` running in JavaScriptCore** (YouTubeKit only resolves stream URLs; it has no YouTube Music search/browse/radio). Everything else — UI, player (`AVAudioEngine`), AutoMix, spectrum, stats — is Swift.

## 5. Structure (decided with mockups)

Five tabs in a floating glass tab bar, plus a separate glass **Search** button. The Spotifrog **mini player floats above the tab bar on every screen**.

| Tab | Contains | Source |
|---|---|---|
| **Today** | Continue (watching/playing/reading), today's reminders, renewals due, last memo; profile button → Settings | aggregates all sections |
| **Library** | Music, Movies, TV Shows, Books, Games, Shop, Wardrobe | Spotifrog, NowMovies, TVfrog, BookFrog, HalfFrog, FrogShop, new |
| **Diary** (Face ID lock) | Journal, ExploreIT, SmileAI (Gallery + Shorts) | new, ExploreIT, SmileAI |
| **Social** | Queue/compose, Presence, RSS | BufferBuddy, new, new |
| **Life** | Reminders, Calendar, Finance, Subscriptions, Voice Memos, Counters | all new |

**Search** is global: one field searches every section at once (including voice-memo transcripts and journal text), grouped by section with filters; works offline on a local index; for music it also queries YouTube Music when online.

**Diary privacy (decided 2026-12-08):** while the Diary is locked, search shows no Journal, ExploreIT or SmileAI content: one row "Diary · results hidden — unlock with Face ID" that unlocks and reveals them. The unlock lasts while the app is in the foreground; leaving the app or locking the phone locks the Diary again. Diary screens are blurred in the app switcher. Diary content never goes to Spotlight, widgets or Siri, and reaches the Claude connector only on an explicit request. An optional Settings switch "Require Face ID to open nowfrog" (off by default) locks the whole app.

**Settings**: one row per connection with live status (Synced / N pending / Error + cause, last sync time), detail with test, re-login and force sync; local folder; storage per section; imports (Spotifrog backup, Apple Journal); export everything.

## 6. Sections

Each section gets its own detailed design and plan later, starting from the original app's code and specs.

- **Music (Spotifrog)** — 1:1 port of `C:\Users\nowfrog\dev\spotifrog` (specs in its `docs/superpowers/specs/`), including aurora, cover flight, AutoMix, lyrics, offline downloads, stats, milestones, yearly recap. **Must import Spotifrog's existing JSON backup** (`src/core/backup/`) to bring over the full listening history, likes and playlists.
- **Games (HalfFrog)** — client of the HalfFrog Worker (D1 + R2, IGDB proxy): games, covers, screenshots, saves, ratings, HLTB times, tags.
- **TV Shows (TVfrog)** — standard edition; followed shows, watched episodes, upcoming, TMDB proxy.
- **Movies (NowMovies)** — lists (favourites, italian, cronenberg…), screenshots. Source only exists in backups (`5 - Backups/nowmovies`); the live server is the reference.
- **Books (BookFrog)** — full book record (ISBN, series, loans, price, reading page…), lists, barcode scan.
- **Shop (FrogShop)** — containers, items, listings, photos, BrickOwl; two-way sync rules already defined (latest edit wins).
- **Wardrobe** — new. Photo → automatic background removal (Vision subject lifting) → items by category → compose Looks → calendar of worn looks. Stored as files.
- **Journal** — new, feature parity with Apple Journal (entries with photos, audio, location, weather, mood, suggestions from the day such as music listened and steps). Import of existing Apple Journal content (export path to be verified on Andrea's iOS version). Files.
- **ExploreIT** — photo collection with hashtags and 1–5 rating, Instagram-like grid. Bulk upload from the in-app multi-photo picker and from a Shortcuts action "Upload photos to ExploreIT" (photos, hashtags, rating), also reachable from the Photos share sheet.
- **SmileAI** — only the cloud part (`cloud-ai`: AI gallery and the TikTok-like Shorts feed `tiky`), adapted. Local-only folders are out of scope. Bulk upload of videos to Shorts and images to the AI gallery from the in-app picker and a Shortcuts action.
- **Social (BufferBuddy)** — native UI for the existing Worker API (drafts, channels, media upload, scheduling, auto-filler, retry, archive, activity, stats). Includes a bug hunt of the existing code.
- **Presence** — daily snapshot of YouTube, LinkedIn, TikTok, Instagram, Google Scholar, Scopus metrics with trends. Official APIs where they exist (YouTube, Scopus); public-profile reading elsewhere, accepted as fragile.
- **RSS** — NetNewsWire-like reader; OPML import/export; "send to Social queue".
- **Reminders** — **own system, not linked to Apple Reminders**. Lists, smart lists (Today, Scheduled, Flagged, All), due dates, repeats, subtasks, priority, links to any item (a show, a subscription…); local notifications. Files.
- **Calendar** (added 2026-12-08) — **own system, no EventKit, no Google/iCloud** (Apple Calendar is to be uninstalled). Month, week, day and list views; jump to today; search. Events: all-day or timed (device time zone), location, notes, one or more alerts (local notifications, ids `calendar.*`), repeats (every N days, weeks on chosen weekdays, months — same day, clamped to short months — or years; until a date or N times; edit/delete "this event" or "all future events"). Multiple calendars with name and colour, each can be hidden. Reminders with a due date show on their day in every view (distinct style, checkbox to complete, tap opens the reminder). Files: `Calendar/<calendarId>.json` (a calendar and its events) + `calendars.json` (order); in the R2 backup like every Documents file.
- **Finance** — multiple accounts (bank, Revolut, cash, Satispay, Moneybox, savings), **each with its own currency**, net worth in EUR via daily ECB rates; ETF holdings by ticker/ISIN with market prices; Apple Pay transactions arrive automatically through a Shortcuts "When I pay with Apple Pay" automation calling an App Intent, mapped card → account; manual entries always possible; CSV/OFX import; budget and categories.
- **Subscriptions** — cost, cycle, renewal date, monthly/yearly totals, reminder before renewal; feed into Finance.
- **Voice Memos** — like Apple Voice Memos (record, waveform, trim, rename, on-device transcription, searchable). `.m4a` + `.txt` files.
- **Counters** — user-defined tallies (name, icon, colour), +1 by tap, history/streaks/charts; +1 also from interactive widget, Control Center control, Action Button, Siri and Shortcuts (one App Intent).

## 6b. Activity tracking and statistics (added 2026-12-08)

From now on everything Andrea does is recorded **when it happens**, so every section can have statistics like Spotifrog's (time spent, streaks, records, trends, yearly recap) — including statistics the original apps do not have today (books read per month, pages per day, episodes watched per week, hours played, outfits worn, money spent…).

- **Double adjustment**: the change is made in **both** places. Each original backend is extended (additively) to store timestamped events (e.g. TVfrog `watchedAt` per episode, BookFrog page-progress events and start/finish dates, HalfFrog play sessions, NowMovies watch dates, FrogShop sold dates), and its own web UI may show them; nowfrog writes the same events when the action happens in the app.
- Common shape: `ActivityEvent { id, section, kind (watched, read, played, listened, wore, spent, counted…), itemId, title, at, value (minutes, pages, amount…) }`. Server-backed events live in their origin backend; local-section events live in the section's files.
- History before today is imported where it exists (Spotifrog backup, TVfrog watched list with dates if present, BookBuddy import dates); otherwise statistics start today.
- Each section gets a Stats page; **Today** shows highlights; a global **Year in review** across all of life extends Spotifrog's Wrapped idea.

## 7. Data and sync

- **Server-backed sections**: server is the source of truth; full metadata mirror in a local database; offline edits queued and replayed (HalfFrog's three-level model). Images: thumbnails/covers cached as viewed (`Library/Caches`), optional "download all covers"; heavy media (full screenshots, saves, videos) on demand; per-item **Keep offline** in `Application Support`. Missing media offline shows a placeholder, never a blocking error.
- **Local sections**: the files are the truth, in `Documents/` (visible in Files → On My iPhone → nowfrog):
  `Voice Memos/`, `Journal/YYYY/MM/`, `Wardrobe/Items|Looks/`, `Reminders/`, `Calendar/`, `Finance/`, `Subscriptions/`, `Counters/`, `RSS/feeds.opml`, `Exports/`. Formats: `.m4a .md .json .png .jpg .opml .csv`. An internal index exists only for speed and can be rebuilt from the files. SAVEME (Nowfrog Backup Manager) can later back these up.
- Bluehost apps get a small "bridge" (PHP endpoints next to the existing ones) where their current API is page-only; moving them to Cloudflare is a later option, not part of this design.

## 8. Build and install

Same pipeline as Spotifrog: private GitHub repo, Xcode project generated from a text spec (XcodeGen), `workflow_dispatch` build on the macOS runner, unsigned IPA artifact, installed and refreshed with SideStore (Spotifrog's `docs/setup/sidestore.md` applies as is).

## 9. Decisions from the review (Andrea, 2026-12-08)

1. **Coexistence with Spotifrog.** Early nowfrog releases ship **without the widget extension**, so SideStore + Spotifrog + nowfrog fit the 3 slots. Once Music is ported and the Spotifrog backup imported, Spotifrog is removed and the single widget extension (widgets, controls, Live Activities) is enabled.
2. **Spotifrog inside nowfrog.** Tapping Music enters the **Spotifrog world full-screen**: its own four tabs (Home, Library, Search, Radio), brand, search, player and languages, identical to today, with a control to return to nowfrog. Outside it, only the mini player shows above nowfrog's tab bar. The `Music` mockup is a placeholder for position only.
3. **Backends.** Claude may deploy to the live servers: Bluehost via FTP, Cloudflare via `wrangler`, always taking a backup first and only with additive, backward-compatible changes so the web apps keep working. Credentials are read from the existing project folders and never copied into the repo. For TVfrog (standard), BookFrog and NowMovies the **live server code is the reference** and is downloaded before any change.
4. **nowfrog Worker.** A new Cloudflare Worker (D1/R2 as needed) owned by nowfrog: scheduled daily jobs (Presence snapshots, RSS refresh, ECB rates, ETF prices) and an **off-phone backup of the local `Documents/` folders to R2**. Files on the phone stay the source of truth; R2 is the safety copy and the restore source after a reinstall.

## 10. Left to the builder

Local database technology, module layout, sync engine details, caching library, exact App Intent shapes, order of the internal refactor of each backend.

## 11. Order of work (proposal)

1. Foundations: shell (tabs, glass, search, settings/connections), build pipeline, local files layer, sync engine, nowfrog Worker with R2 backup.
2. Sections one at a time, each with its own design → plan → build, in an order to be agreed. Music (Spotifrog port + backup import) unlocks the widget extension.

## 12. Voice and assistant control (added 2026-12-08)

Andrea wants to drive nowfrog by voice ("mark this episode watched", "create a reminder", "+1 coffee").

- **Claude (Max subscription, no API cost):** the nowfrog Worker exposes a remote MCP server (`/mcp`, OAuth/token with the nowfrog login). Andrea adds it once as a custom connector in the Claude app and uses voice mode. Each section phase adds its tools (e.g. `tvfrog_mark_watched`, `reminders_create`, `counters_increment`, `movies_add_to_list`, `finance_summary`). Writes go through the same bridges as the app, recorded as activity events.
- **Siri / Shortcuts:** App Intents + App Shortcuts in the app for fixed quick actions (counters, mark watched, new reminder, bulk uploads), also from Control Center and the Action button. No extension slot needed.

## 13. Finance assets include the shop inventory (added 2026-12-08)

Andrea: the FrogShop inventory is an asset. Finance › Assets shows the current value of the FrogShop inventory as its own asset line (total and per category, in EUR, Decimal), read from the Shop section's core (a small `InventoryValuation` provider), updated when items change, and included in net worth and its history.


## 14. FrogShop sales become Finance income (added 2026-12-10)

Andrea: every FrogShop sale recorded in the Shop (item sold, amount from `oggetto.prezzo_finale` or the listing's `prezzo_finale`, date `cestinato_il`) creates an income transaction on the account chosen in Finance Settings ("FrogShop sales go to", no account = off; he uses his existing account "Buddy"). Only sales from the day it is switched on (cutoff stored then, no back-fill). One transaction per sale (`externalId` `frogshop-sale:<item id>`, source FrogShop, payee = item name, category "FrogShop", date = sale date): a price change updates it, a sale undone or an item deleted removes it, syncs and relaunches never double it. A bank statement line for the same money (same account, within 5 % or 50 cents, ±3 days) is folded into the sale, in either order. Net worth stays consistent: the inventory line drops when the item is sold, the account rises by the real price. Transaction lists filter by source (All · FrogShop · Imported · Manual · Salary …), category and payee/notes; a FrogShop summary (this month, since switched on) is shown inside Finance only.
