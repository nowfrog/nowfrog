# Deploy: Presence snapshots and RSS fetch (nowfrog Worker)

Additive change: new routes `/presence/*` and `/rss/*` (behind the same Bearer token as `/backup`), two cron
triggers, and new keys in the existing R2 bucket `nowfrog-backup` under `presence/` and `rss/` (the backup lives
under `documents/` and `trash/`, untouched). No new bindings, no D1, no KV.

## 1. Before

- Note the currently deployed version: `npx wrangler deployments list` (the top id is the rollback target).
- Run the tests: `cd worker && npm ci && npx vitest run && npx tsc --noEmit` (31 tests).

## 2. Secrets (optional, Presence only)

Without them YouTube and Scopus are recorded as "unavailable" with the reason; everything else works.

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
LinkedIn shows a login wall (999), Instagram and TikTok change their pages. Those cards show "Unavailable" and
keep their history; a later run the same day keeps any reading that already worked.

## 5. Limits

- Free plan: 50 subrequests per invocation. The RSS job fetches at most 40 feeds per run (the ones waiting
  longest), 6 runs a day = up to 240 feeds/day. Presence uses at most 7 fetches per run.
- R2: one small JSON per day for Presence; RSS bodies are kept 14 days (only when the feed changed), then deleted
  by the job itself.

## 6. Roll back

`npx wrangler rollback <previous version id>`. The new R2 keys are harmless to the old version; to clean them,
delete the `presence/` and `rss/` prefixes in the dashboard (R2 → nowfrog-backup). The app treats a 404 from these
routes as "not deployed yet" and keeps working offline.
