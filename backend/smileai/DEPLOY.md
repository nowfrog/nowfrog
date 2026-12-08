# SmileAI cloud (`cloud-ai`, Pages project `smile-ai`) — nowfrog patch (deploy notes)

What this is: patched copies of the Pages Functions of the SmileAI cloud that fix the cloud bugs found while
building nowfrog's SmileAI section and add what the native client needs (favourites, prompts, activity).
Every change is additive and backward-compatible: the PWA (`public/index.html`), `upload-quick.html`, the
Scriptable script and the PC sync in the local Smile TV keep working unchanged. Nothing here has been deployed.
The app works against the live, unpatched server too: favourites then stay on the phone, prompts stay on the
phone, activity events wait, and large uploads keep failing as today.

Only the cloud part is covered (owner decision): the local Smile TV server (`server.js`) is out of scope.

## Files
- `functions/…` and `lib/…` — drop-in replacements for the same paths in the `cloud-ai/` project folder.
  New files: `functions/api/favorites.js`, `functions/api/activity.js`, `lib/token.js`, `lib/favorites.js`.
  Changed: `_middleware.js`, `api/login.js`, `api/ai.js`, `api/categorize.js`, `api/delete.js`, `api/sync.js`,
  `api/upload.js`, `media/[[path]].js`. Unchanged and not copied: `api/storage-info.js`, `api/tiky.js`, `public/`.
  `lib/faststart.js` is the live file, copied only so the tests run.
- `functions.diff` — the same change as a diff against the live sources. SHA-256 of the live files it was made from:
  `_middleware.js` 3b61c980…6a12, `ai.js` 0e79d871…46a2, `categorize.js` 051b260a…dcd40, `delete.js` 2b623d29…10806,
  `login.js` 40e9bcda…c4b0570b, `sync.js` 54ac5617…cfe, `upload.js` 047d01de…dfa, `media/[[path]].js` 010aaae6…4941.
  If a live file has changed since, merge by hand from the diff instead of copying.
- `test/functions.test.mjs` — 13 tests with in-memory KV/R2: `cd backend/smileai && node --test test/functions.test.mjs`
  (Node 20+, no dependencies).

## Changes (dossier bug numbers)
| # | Change | Who notices |
|---|---|---|
| 11 | `/media/<key>`: a malformed `%` escape is a 400 instead of an exception. (The encoding bug itself is client-side: nowfrog percent-encodes every key segment.) | nobody |
| 12 | `POST /api/upload` raw body larger than `FASTSTART_MAX_BYTES` (default 64 MiB): quota and 409 checked first, then streamed to R2 without reading it into memory. Smaller files and multipart: as before (faststart on the server). nowfrog makes videos faststart on the phone before uploading. | large uploads stop failing (Cloudflare's own 100 MB request limit still applies) |
| 13 | New data (favourites: one KV value written once per change; activity: one KV key per POST) avoids read-modify-write races between devices. Existing keys (`ai_metadata`, logs, counter) unchanged: changing them would break the PC sync. | — |
| 14 | Media answers `Cache-Control: private` (was `public`): shared caches never keep authenticated files | nobody |
| 14 | Login: password compared as SHA-256 digests in constant time. Per IP, hard limit (`429`, `Retry-After: 900`): 10 **failed** attempts per fixed 15-minute window (KV `login_fail:ip:<ip>:<window>`, absolute expiry at the window's end, never extended), checked read-only before the password, so refused requests change nothing; plus, if bound, the atomic Rate Limiting binding `LOGIN_LIMITER` (2 attempts per IP per 60 s) against parallel bursts. Across all IPs: never a hard block; past 30 failures in the window every further failure waits 3 s more and is logged (`console.warn`, visible in `wrangler pages deployment tail`). A request that already carries a valid token (cookie or bearer: a known device) skips every limit, so an attacker cannot lock the owner out | brute force slowed |
| 14 | Optional secret `TOKEN_SALT`: the token becomes SHA-256(password + ":" + salt). Unset = the old salt, so existing tokens keep working. Setting or changing it logs every device out (revocation) without changing the password | only if you set it |
| 14 | nowfrog never puts the token in URLs: it sends `Authorization: Bearer` for media too (the `?token=` path stays for the PWA) | — |
| 28 | CORS: exact origins only (`https://smile-ai.pages.dev`, `https://<preview>.smile-ai.pages.dev`, `http://localhost[:port]`) + `Vary: Origin` | other Pages projects whose name contains "smile-ai" |
| — | Favourites: `GET /api/favorites` → `{keys}`, `POST /api/favorites {key, favorite}`; deletes (`/api/delete`, sync `delete-files`, `tiky-delete-files`) also remove the favourite | new; PWA ignores it |
| — | Prompts: `POST /api/categorize` accepts an optional `prompt` (≤ 4000 chars; null/empty clears). Without the key (PWA, PC sync) the stored prompt is kept. `GET /api/ai` items carry `prompt` | new key; PWA ignores it |
| — | Activity (design §6b): `POST /api/activity {events}` (≤ 500 per call), `GET /api/activity?since=<ISO>` | new |

Not fixed here: bugs 6–9 and the local-server ones (PC sync and `server.js`, out of scope); bug 22 (thumbnails are
never created: nowfrog makes its own on the phone); bug 23 (PWA inline handlers: nowfrog replaces the PWA on the
phone). Bug 15 needs a change in `public/upload-quick.html`, see below (not shipped as a file: the page contains the
ExploreIT backend address, which must stay out of the public repo).

## Deploy (from the project folder `D:\0 - Fix\SMILE, YOU'RE LIVE\cloud-ai\`)
1. Back up first:
   - `xcopy functions functions.bak-2026-12\ /E /I` and `xcopy lib lib.bak-2026-12\ /E /I`.
   - KV snapshot of the keys the patch touches or reads (namespace id from `wrangler.toml`):
     `npx wrangler kv key get ai_metadata --namespace-id=<id> --remote > ..\backups\ai_metadata-2026-12.json`
     (also `ai_deleted`, `tiky_deleted`, `storage_bytes`).
   - Note the current deployment: `npx wrangler pages deployment list --project-name smile-ai` (first line).
2. Check the SHA-256 of the live files against the list above (`certutil -hashfile functions\api\upload.js SHA256`).
   Equal → copy `backend\smileai\functions\*` over `functions\` and `backend\smileai\lib\token.js`,
   `lib\favorites.js` into `lib\`. Different → apply `functions.diff` by hand.
3. Optional: `npx wrangler pages secret put TOKEN_SALT --project-name smile-ai` (any long random string) to
   revoke every existing token. Every device then logs in again once (PWA, local Smile TV sync, nowfrog).
3b. Recommended: the atomic per-IP limit. Add to `wrangler.toml` (namespace id: any integer unique in the account;
   the binding allows periods of 10 or 60 seconds only):
   ```toml
   [[unsafe.bindings]]
   name = "LOGIN_LIMITER"
   type = "ratelimit"
   namespace_id = "7301"
   simple = { limit = 2, period = 60 }
   ```
   If `wrangler pages deploy` refuses the `unsafe` section for a Pages project, remove it again: the 15-minute KV
   window still applies (a parallel burst can then overshoot it slightly, KV being eventually consistent).
   Check after deploying: 11 wrong logins from one machine within 15 minutes → the 11th answers 429; the PWA on a
   device that is already logged in still logs in.
4. `npx wrangler pages deploy public --project-name smile-ai`.

### upload-quick.html (bug 15, by hand)
In `public/upload-quick.html`:
- delete the line `const savedPw = localStorage.getItem('qu_pw') || '';`, the line after it
  (`if (savedPw) …`) and the line `localStorage.setItem('qu_pw', pw);` in `login()`; add once at the top of the
  script `localStorage.removeItem('qu_pw');` so the stored password is erased from devices that have it;
- in the ExploreIT branch of `upload()`, do not send the SmileAI token to the ExploreIT backend: remove the first
  `fetch(<ExploreIT>/api/photos …)` attempt with `'Authorization': 'Bearer ' + token` and go straight to the
  ExploreIT login (`/api/auth/login`) followed by the upload with ExploreIT's own token.
Redeploy with step 4.

## Verify (read-only, a minute)
- PWA: log in, gallery loads, a video plays, Shorts open and play, the storage bar shows. Upload one small image
  and delete it again (the only write).
- `curl -s -o /dev/null -w "%{http_code}" https://smile-ai.pages.dev/api/ai` → `401`.
- With the token: `GET /api/favorites` → `{"keys":[]}` (before the patch: the HTML page);
  `GET /api/ai` items now contain `"prompt":null`.
- `curl -sI -H "Authorization: Bearer <token>" https://smile-ai.pages.dev/media/<an ai key>` → `Cache-Control: private, …`.
- Local Smile TV: AI page → Sync with Cloud, Tiky → ↻ Sync: both finish as before.
- nowfrog: Settings › Connections › SmileAI › Sync now → "Synced"; favourite an item, pull to refresh, it stays.

## Roll back
Cloudflare dashboard › Workers & Pages › smile-ai › Deployments › the previous deployment › Rollback (or restore
the `.bak-2026-12` folders and deploy again). The new KV keys (`favorites`, `activity:*`, `login_fail:*`) are ignored
by the old code and can stay. If `TOKEN_SALT` was set, delete it
(`npx wrangler pages secret delete TOKEN_SALT --project-name smile-ai`) to bring back the old tokens.

## App configuration
The app reads the server address from `services.json` (generated on CI from the `NOWFROG_SERVICES_JSON` secret):
add `"smileai": "https://smile-ai.pages.dev"` there, or type the address once in Settings › Connections › SmileAI.
The password is typed once in the app; only the token is kept, in the iOS Keychain.
