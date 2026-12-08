# HalfFrog Worker — nowfrog patch (deploy notes)

What this is: a patched copy of the HalfFrog Worker (`halffrog-backend`, D1 `halffrog-db`, R2 `halffrog-assets`)
that fixes the bugs found while building nowfrog's Games section and adds what the native client needs.
Every change is additive and backward-compatible: the PWA (`halffrog.pages.dev`), `sync_files.py`,
`local_server.py` and the backup script keep working unchanged. Nothing here has been deployed.

Files
- `src/index.ts` — the full patched Worker (drop-in replacement for `cloudflare-backend/src/index.ts`).
- `index.ts.diff` — the same change as a diff against the live source (SHA-256 of the live file it was made from:
  `0fff14628d643d9079dfa8c6f1ab6fc329cd98e7f572f5172c38150ffecdb0dd`). If the live file has changed since, merge
  by hand from the diff instead of copying.
- `migrations/004_nowfrog_activity.sql` — new tables only (`activity_events`, `deleted_activity`, `login_failures`).
- `test/worker.test.ts` — 17 tests (vitest + miniflare): `npm install && npx vitest run && npx tsc --noEmit`.
  `wrangler.test.jsonc` is for the tests only (dummy ids); deploy with the original project's `wrangler.toml`.

## Changes (dossier bug numbers)
| # | Change | Who notices |
|---|---|---|
| 1 | `POST /api/games` with `accepted:false` also returns `game` (the winning record) | new key; PWA ignores it |
| 2 | API routes refuse a token with `scope:"assets"`; `/api/auth/check` says `valid:false` for it | nobody: the PWA sends the asset token only in `?token=` |
| 4 | `POST /api/screenshots` clears the screenshot's tombstone (re-upload after delete comes back) | everyone, as intended |
| 5 | `POST /api/games/batch` honours tombstones, skips elements without id, returns `results` and `skipped` | PC sync: a stale batch no longer resurrects deleted games |
| 6 | IGDB errors → `502 {error, igdbStatus}` instead of 200; Twitch token failure not cached; `\` escaped | PWA shows "Search failed" instead of "No games found" |
| 8 | Saves: `link=0` (form field / query) only stores or deletes the file; legacy path updates the row conditionally (no blind replace, no resurrection); a save or cover used by another game is never deleted | native client uses `link=0`; PWA unchanged |
| 9 | `/api/r2/cleanup` keeps objects uploaded in the last 24 h | cleanup reports `recent` |
| 11 | Login: bad JSON → 400; ≥10 failures per IP (or 50 overall) in 15 min → 429 `Retry-After: 900` | brute force slowed; needs migration 004 (without it the throttle is skipped) |
| 12 | Thumbnail fallback (original served for a missing webp) is cached 5 min, not a year | browsers pick up real thumbs |
| 13 | Bare `/api/games`, `/api/tags`, `/api/screenshots`, `/api/sync`, `/api/settings`, `/api/activity` explicitly behind auth | — |
| 14 | Settings: keys `^[A-Za-z0-9._-]{1,64}$`, values ≤ 64 KB, last-writer-wins | unused by clients today |
| 15 | Uploaded names must be one plain file name with an image extension (`.webp` for thumbs), ≤ 25 MB (saves ≤ 100 MB) | PWA/PC names already comply |
| 16 | `DELETE /api/games/:id?ts=<ms>`: tombstone dated with the client's delete time; refused with `{success:false, rejected:"newer", game}` if the game was edited after it; D1 writes in one batch | only clients sending `ts` (nowfrog) |
| — | `POST /api/auth/refresh` (valid API token → new token + asset token) | nowfrog no longer needs the password weekly |
| — | Assets accept `Authorization: Bearer <asset token>` as well as `?token=` | — |
| — | Thumbs keep the `.webp` key but store the uploaded type (iOS may send JPEG) | — |
| — | Activity events (§9.1): `POST /api/activity/batch`, `DELETE /api/activity/:id`, `GET /api/activity?since=&game_id=&from=&to=`, plus `activity`/`deletedActivity` in `/api/sync/state` | new keys; old clients ignore them |
| — | `app.onError` → JSON errors; version string `1.2.0` | — |

## Deploy (from the HalfFrog project folder, `cloudflare-backend/`)
1. Back up first:
   - `copy src\index.ts src\index.ts.bak-2026-12` (the current Worker source).
   - D1 export: `npx wrangler d1 export halffrog-db --remote --output=..\backups\halffrog-db-before-nowfrog.sql`.
   - Note the current deployment id: `npx wrangler deployments list` (first line).
2. Apply the migration (additive, idempotent):
   `npx wrangler d1 execute halffrog-db --remote --file=<repo>\backend\halffrog\migrations\004_nowfrog_activity.sql`
   and copy the file into `cloudflare-backend/migrations/` so the folder stays the reference.
3. Copy `<repo>\backend\halffrog\src\index.ts` over `cloudflare-backend\src\index.ts` (check the SHA-256 above
   first; if it differs, apply `index.ts.diff` by hand).
4. `npx wrangler deploy`.

## Verify (read-only, takes a minute)
- `GET /` → `{"version":"1.2.0"}`.
- `GET /api/games` without a token → 401 (bug 13).
- PWA: log in, open the collection, open a game, change a status, open Screenshots: everything as before.
- `python scripts/check_api.py` from the project root (covers auth still enforced).
- With a login token: `POST /api/auth/refresh` → 200 with `token`; `GET /api/sync/state?since=<recent ms>` contains
  `"activity":[]`.
- With the asset token as bearer: `GET /api/tags` → 401; `GET /assets/covers/<a cover>?token=<asset token>` → 200.
- nowfrog: Settings › Connections › HalfFrog › Sync now → "Synced"; Games › a game › Log session → after the next
  sync the event is in `GET /api/activity?game_id=<id>`.

## Roll back
- Code: `npx wrangler rollback <deployment id noted in step 1>` (or copy `src\index.ts.bak-2026-12` back and deploy).
- Data: nothing to undo. Migration 004 only adds tables that the old Worker never reads; leave them (or
  `DROP TABLE activity_events; DROP TABLE deleted_activity; DROP TABLE login_failures;`).
- nowfrog keeps working against the old Worker: it detects the missing routes (404) and falls back
  (activity stays on the phone, tokens need a weekly login, save uploads are linked by the server).
