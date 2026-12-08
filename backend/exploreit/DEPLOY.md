# ExploreIT server patches (for the nowfrog ExploreIT section)

Everything here is additive and backward compatible: the PWA, the desktop app and the PC sync keep working
unchanged. Nothing has been deployed. Deploy in the order below.

| Part | Files here | Goes to (ExploreIT project) |
|---|---|---|
| 1. D1 migration | `worker/migrations/0001_created_at.sql` | D1 `exploreit-db` |
| 2. Worker | `worker/src/index.ts` (diff: `index.ts.diff`) | `cloudflare-backend/src/index.ts` |
| 3. Schema file | `worker/schema.sql` | `cloudflare-backend/schema.sql` (documentation, not run) |
| 4. Pages gate | `pages/functions/_middleware.js` | `frontend/functions/_middleware.js` |
| 5. Local backend | `local-backend/src/**` (diff: `local-backend.diff`) | `backend/src/index.ts`, `routes/sync.ts`, `routes/photos.ts` |
| 6. Sync script | instructions below | `SAVEME/sync_exploreit.py`, `nowfrog_backup_manager.pyw` |

## What changes

Worker (`index.ts.diff`):
- **Image routes accept `Authorization: Bearer <jwt>`** (B18). The nowfrog app sends the token only in that
  header, never in URLs. `?token=` still works for the PWA's `<img>` tags and the PC sync.
  **Until this is deployed, the nowfrog app shows no images** (lists, tags, likes, uploads all work).
- `POST /api/photos` takes an optional `id` (a UUID): when a photo with that id exists it is returned (200)
  instead of stored again, so an upload retried after a lost answer cannot make a duplicate. Without `id` it
  behaves as before. Also stores `created_at` and sanitises the extension.
- `created_at` column (B3): the upload date, which likes and tag edits no longer move. `timestamp` keeps
  its meaning (sort key and last-write-wins clock), so the PC sync is unaffected. `/api/photos/sync` became an
  upsert that keeps `created_at` (INSERT OR REPLACE dropped it).
- `PUT /api/photos/:id` keeps a field that is not sent instead of wiping it (B12); rating clamped to 0–5.
- `POST /api/photos/upload-thumb` only accepts `thumb_<filename of an existing photo>` (B4: it could
  overwrite an original).
- `DELETE /api/photos/:id` answers 404 for an unknown id and writes no tombstone (B17); it also purges the
  edge-cached thumb/view/original (B30).
- Login answers 400 to a body that is not JSON (B29).
- File names are checked on image routes (`^[A-Za-z0-9_-][A-Za-z0-9._ ()-]{0,200}$`, no `..`).

Pages gate (`_middleware.js`, B15): HMAC-signed cookie (key `SESSION_SECRET`, or `APP_PASSWORD` if unset),
constant-time password check and a 2 s delay on a wrong password. Existing cookies stop working once: the
password is asked one more time.

Local backend (`local-backend.diff`):
- `index.ts`: `.env` loaded before every import (B10); file names checked on `/photos/thumb|view` (B5, path
  traversal); auto-import timestamps no longer truncated to 32 bits (B9); image routes also accept the
  Bearer header.
- `routes/sync.ts`: verifies the JWT (B16); the Worker address comes from `CLOUDFLARE_API_URL` in
  `backend/.env` (no address in the code any more: **add `CLOUDFLARE_API_URL=https://<your worker>` to
  `backend/.env`**); every cloud answer is checked and a partial sync ends with `step: "error"` (B7); no
  thumbnail re-upload for photos the cloud already has (B8); cloud deletions remove local thumbs and views
  too (B24); cloud file names are checked before they are written to disk; downloads send the Bearer header
  (needs the patched Worker: deploy the Worker first).
- `routes/photos.ts`: local `upload-thumb` only accepts `thumb_<filename of a photo>` (B4/B5).

## 1. Back up first

```
cd cloudflare-backend
npx wrangler d1 export exploreit-db --remote --output=backup-exploreit-YYYYMMDD.sql
copy src\index.ts src\index.ts.bak
copy ..\frontend\functions\_middleware.js ..\frontend\functions\_middleware.js.bak
copy ..\backend\src\index.ts ..\backend\src\index.ts.bak   (and routes\sync.ts, routes\photos.ts)
copy ..\exploreit.db ..\exploreit.db.bak
```

## 2. Migration, then Worker

```
cd cloudflare-backend
npx wrangler d1 execute exploreit-db --remote --file=<nowfrog>/backend/exploreit/worker/migrations/0001_created_at.sql
copy <nowfrog>\backend\exploreit\worker\src\index.ts src\index.ts
copy <nowfrog>\backend\exploreit\worker\schema.sql schema.sql
npx tsc --noEmit        (passes; checked against the project's node_modules)
npx wrangler deploy
```

Verify (replace `$W` with the Worker address and `$T` with a token from the PWA's localStorage):
- `curl -s -o /dev/null -w "%{http_code}\n" -H "Authorization: Bearer $T" $W/photos/thumb/<a filename>` → 200
- the same without the header and without `?token=` → 401; with `?token=$T` → 200 (PWA path)
- `curl -s -X POST $W/api/auth/login -d 'x'` → 400
- `curl -s -H "Authorization: Bearer $T" "$W/api/photos" | head -c 300` → rows now carry `created_at`
- Open the PWA: grid, viewer, like, tag edit, upload, delete all work as before.

## 3. Pages gate

Optionally add a `SESSION_SECRET` (random 32+ chars) in the Pages project's environment variables. Copy
`pages/functions/_middleware.js` to `frontend/functions/_middleware.js`, build and deploy the PWA as usual.
Verify: a wrong password answers after ~2 s; the right one logs in; a reload stays logged in.

## 4. Local backend

Copy the three files from `local-backend/src/` over `backend/src/`, add `CLOUDFLARE_API_URL` to `backend/.env`,
start the desktop app and press Sync. Verify: progress ends with "Sync complete!"; stop the network halfway
through a sync of a new photo and check it ends with "Sync failed: …" instead.

## 5. Sync script and password (B1, B7, B32: changes to make by hand)

The script holds the real password as a literal; these notes do not reproduce it.
1. Rotate the ExploreIT password: `npx wrangler secret put APP_PASSWORD` (Worker), the Pages env var
   `APP_PASSWORD`, and `APP_PASSWORD` in `backend/.env`. Then log in again in the PWA and in nowfrog.
2. `SAVEME/sync_exploreit.py` line ~16: make the default `None` and exit with an error when
   `NOWFROG_EXPLOREIT_PASS` is missing. Remove the literal in `nowfrog_backup_manager.pyw` (~line 311) too.
3. B7: when an SSE line has `"step":"error"`, print it and `sys.exit(1)` instead of "Sync complete!".
4. B32: start the backend without `shell=True` (pass the argument list) or kill the tree on exit
   (`taskkill /PID <pid> /T /F`), so node does not stay on port 3001.

## Roll back

- Worker: `copy src\index.ts.bak src\index.ts` then `npx wrangler deploy` (or `npx wrangler rollback`).
  The `created_at` column can stay: the old code ignores it.
- Pages: restore `_middleware.js.bak` and redeploy.
- Local: restore the `.bak` files; `exploreit.db.bak` if anything went wrong during a sync.
- D1 (only if needed): `npx wrangler d1 execute exploreit-db --remote --file=backup-exploreit-YYYYMMDD.sql`
  on an empty database.
