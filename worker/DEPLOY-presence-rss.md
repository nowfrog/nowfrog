# Deploy: Presence snapshots and RSS fetch (nowfrog Worker)

Additive change: new routes `/presence/*` and `/rss/*` (behind the same Bearer token as `/backup`), two cron
triggers, and new keys in the existing R2 bucket `nowfrog-backup` under `presence/` and `rss/` (the backup lives
under `documents/` and `trash/`, untouched). No new bindings, no D1, no KV.

## 1. Before

- Note the currently deployed version: `npx wrangler deployments list` (the top id is the rollback target).
- Run the tests: `cd worker && npm ci && npx vitest run && npx tsc --noEmit` (41 tests after presence-fix-1).

## 2. Secrets (optional, Presence only)

Without `SCOPUS_API_KEY` Scopus is recorded as "unavailable" with the reason. Without `YOUTUBE_API_KEY` YouTube
is read from the public channel page header (subscribers and videos, no views) since presence-fix-1; with the key
the official API also gives views.

- `YOUTUBE_API_KEY` — Google Cloud Console → a project → enable "YouTube Data API v3" → Credentials → API key
  (restrict it to that API). Free quota: 10,000 units/day; one snapshot costs 1 unit.
  `npx wrangler secret put YOUTUBE_API_KEY`
- `SCOPUS_API_KEY` — https://dev.elsevier.com → "I want an API key". The Author Retrieval API `view=METRICS`
  may need institutional entitlement (call it from the university network once, or ask Elsevier for an
  institutional token); if it is refused the Scopus card says "HTTP 401/403".
  `npx wrangler secret put SCOPUS_API_KEY`

## 3. Deploy

`cd worker && npx wrangler deploy` — the output must list the two schedules `0 5 * * *` and `30 */4 * * *`.

## 4. Verify (read-only, with a token from the app or `POST /auth/login`)

- `GET /presence/config` → `{}` (or the handles the app sent).
- In the app: Social → Presence → Settings, enter the handles, Save (sends `PUT /presence/config`), then
  "Take Snapshot Now" (`POST /presence/snapshot`): each card shows numbers or "Unavailable · <reason>".
- `GET /presence/snapshots` → today's snapshot.
- In the app: Social → RSS → add a feed; the app sends `PUT /rss/feeds`. After the next `:30` of a 4-hour mark,
  `GET /rss/cache?since=<yesterday ISO>` lists the cached bodies.
- `npx wrangler tail` around 05:00 UTC shows `0 5 * * * {"date":…}`.

Expected fragility (accepted in the design): Google Scholar often answers Cloudflare IPs with a captcha/429,
LinkedIn shows a login wall (999), TikTok changes its page. Instagram (checked 2026-12-09 from a Cloudflare
preview): the profile page and the JSON API answer 429/404 to Cloudflare's addresses, so the Worker reads the
profile embed (`/<user>/embed/`: followers, posts) and falls back to the link-preview page (adds following). Those cards show "Unavailable" and
keep their history; a later run the same day keeps any reading that already worked.

## 5. Limits

- Free plan: 50 subrequests per invocation. The RSS job fetches at most 40 feeds per run (the ones waiting
  longest), 6 runs a day = up to 240 feeds/day. Presence uses at most 7 fetches per run (Instagram may take 2).
- R2: one small JSON per day for Presence; RSS bodies are kept 14 days (only when the feed changed), then deleted
  by the job itself.

## 6. Roll back

`npx wrangler rollback <previous version id>`. The new R2 keys are harmless to the old version; to clean them,
delete the `presence/` and `rss/` prefixes in the dashboard (R2 → nowfrog-backup). The app treats a 404 from these
routes as "not deployed yet" and keeps working offline.

## 7. presence-fix-1 (2026-12-09)

- Deployed over version `19005a84-e7b8-4909-9640-624fe0e48f40` (the rollback target for this change).
- Changes: YouTube without a key reads the channel page; Instagram reads the embed, then the link-preview page;
  every failed attempt's reason is kept in `error`. Routes, storage and crons unchanged.
- Verify: `npx wrangler r2 object get nowfrog-backup/presence/snapshots/<today>.json --remote --pipe` after the
  next 05:00 UTC run (or after "Take Snapshot Now" in the app) shows `"status":"ok"` for YouTube and Instagram.

## 8. presence-papers-1 (2026-12-09)

- Deployed as version `43b8dd02-dbb0-4b4e-80d6-6d053f72c66a` over `c4279035-b82d-46de-9e15-10f5ec2c7368` (rollback:
  `npx wrangler rollback c4279035-b82d-46de-9e15-10f5ec2c7368`). Additive: no new bindings, secrets or crons.
- Google Scholar is read with `&cstart=0&pagesize=100`: the first 100 rows of the publications table (title,
  authors, venue, year, cited-by, link) and a `publications` count in the snapshot.
- New R2 key `presence/papers.json`: the latest papers list per academic profile (history keeps only the counts in
  the daily snapshots). A list stays while its source fails and is dropped when the profile changes or is removed.
- New routes: `GET /presence/papers`; `POST /presence/readings/scopus` — the app reads Scopus from the phone with
  the owner's Elsevier key (it is IP-gated to the UniMe network, so the Worker gets 401) and posts the numbers and
  papers, never the key. Validated (known metrics only, at most 2000 papers, field lengths, http(s) links) and
  capped at 2 MB. Stored as today's Scopus reading with `"source":"phone"`; a later Worker 401 the same day keeps it.
- Verify: in the app on the UniMe network (or VPN), add the key in Presence › Profiles and pull to refresh; then
  `npx wrangler r2 object get nowfrog-backup/presence/papers.json --remote --pipe` lists `scopus` and `scholar`.

## 9. scholar-phone-1 (2026-12-10)

- Deployed in two steps over `6127c400-8bec-42b2-84a6-1b55edec18fd` (mcp-1): `30d4c8a2-c64b-43a8-8cf1-ddd683e0e1dc`
  (Scholar route, handle normalisation), then `8d6aefc9-fb37-44b6-b85b-67b738fb0f87` (Scopus key route). Rollback:
  `npx wrangler rollback 6127c400-8bec-42b2-84a6-1b55edec18fd`. Additive: no new bindings, secrets or crons.
- Google Scholar answers Cloudflare's addresses 403 even for a valid id (snapshot 2026-12-10); a phone on a home or
  mobile line gets the page. `POST /presence/readings/scholar[?user=<id>]`: the app posts the raw profile HTML
  (streamed cap 1.5 MB); the Worker parses it with `parseScholarHTML` + `parseScholarPapers` and stores today's
  reading (`"source":"phone"`) and the papers list. 422 with `code` `captcha` / `profile` (page of another id) /
  `layout`; nothing is stored then. A later Worker 403 the same day keeps the phone's reading.
- Handles: `PUT /presence/config` stores the bare id of a pasted Scholar (`user=`) or Scopus (`authorId=`) link;
  an old `presence/config.json` / `papers.json` holding the pasted link is read as the bare id (the file itself is
  rewritten at the app's next config push).
- `GET /presence/scopus-key`: the `SCOPUS_API_KEY` secret for the app (app login only, `Cache-Control: no-store`,
  404 when the secret is missing). The app keeps it in the Keychain and reads Scopus from the UniMe network.
- Verify: open Presence in the app (not on UniMe for Scholar is fine); then
  `npx wrangler r2 object get nowfrog-backup/presence/snapshots/<today>.json --remote --pipe` shows Scholar with
  `"status":"ok","source":"phone"`, and on the UniMe network Scopus the same.
