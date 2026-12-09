# TVfrog (standard edition) bridge for nowfrog — deploy notes

Target: the TVfrog web app folder on Bluehost (`https://<host>/tvfrog/`, the standard edition; **never** the
`stefy/` subfolder). Everything here is additive and backward compatible: the web app keeps working with or
without the web-client patch, and nowfrog works before this is deployed (see "Before deploy").

## What is in this folder

| File | Goes to | What it does |
|---|---|---|
| `admin/api/_tvfrog_common.php` | `/tvfrog/admin/api/` (new) | Shared code: token check (same rule as before), file lock, atomic write, daily backups in `data/backups/` (30 kept + previous version), document validation, the operations, the date migration. |
| `admin/api/ops.php` | `/tvfrog/admin/api/` (new) | Idempotent change batches from nowfrog (watch/unwatch with the real time, follow, lists, show metadata), applied under one lock. Fixes last-writer-wins for the app. Protects Favourites/Watchlist/Seen from deletion. |
| `admin/api/data_handler.php` | replaces the live file | Same URL and answers. Adds: ETag + 304; POST refuses non-TVfrog JSON (`null`, arrays…); POST refuses a save that would wipe more than half of the shows or watched episodes (the web app's data-loss bug); `If-Match` → 412 for stale copies; lock + backups + atomic write; 405 for other methods. |
| `admin/api/auth.php` | replaces the live file (step 4) | Hash read from `admin/api/.password_hash` (no secret in the source; the old file had a password hint in a comment); optional `deviceName`; `logout`; `devices`; ring of 25 tokens instead of 10; wrong-token `verify` slowed down. |
| `admin/api/.htaccess` | `/tvfrog/admin/api/` (new) | Denies dot files (`.auth_tokens`, `.password_hash`) and `_*.php`. Apache 2.2 + 2.4 syntax. |
| `data/.htaccess` | replaces the live file | Same "deny everything", in both Apache syntaxes. |
| `web/web-client.patch` | applied to `/tvfrog/app.js` and `/tvfrog/sw.js` | Web app fixes: never saves after a failed load; sends `If-Match` and reloads on 412/409; writes the real watch time (ISO, UTC) instead of `true` (bulk "mark all previous" writes `true`: not watched now); "aired" by exact air time / local day; "today" countdown; Seen undeletable; list names unique ignoring case; service worker cache bumped to `tvfrog-v19`, and its install step fetches every shell file with `{cache: 'reload'}` so browsers really take the new `app.js` (see the note in step 5). |
| `migrations/strip_fake_watch_dates.php` | `/tvfrog/admin/api/` temporarily (step 6) | Owner decision 2026-12-08: every day-only date in `watchedEpisodes` becomes `true`; real timestamps are kept; dry run by default; backup first. |
| `tests/` | not deployed | `npm install && node run-tests.mjs` runs all of the above on PHP 8.3 (WebAssembly): 62 checks (functions, endpoints, auth, migration), plus `native_auth_test.php` on a real PHP when `PHP_BIN` (or `php` on PATH) is set. |

`screenshots.php`, `index.html`, `style.css`, `stats.html` are not changed.

## Baseline (the code these files were made from)

Backup `5 - Backups/tvfrog (7-11-26)/backup_2026-11-07_16-08`. SHA-256:

```
677345e36edb379e4071ee88353a8e1b5e324514e3a95e00ebcb8f595231bbd7  admin/api/data_handler.php
a6b658699fbec189429ad6eda6974d2172dfaa0b398e1e46b54a08437098c922  admin/api/screenshots.php
cbf6bd5345e956be3ec93042b811d62ce01bf64dcde5177d72a4c3c081cec656  app.js
a5c3dafbe68c288a8a11a0a85d3e17ff1fb3316e919c1d3c1f696e156f358557  sw.js
ef94d4c2ac2a038b6c2ae673d9573333a0a20f7fac9e2d75af11c6c387a157a3  data/.htaccess
```
`auth.php` (56 lines): login/verify only, hash constant on line 5, ring of 10 — not hashed here because it holds the password hash.

## Steps

### 0. Compare the live code with the baseline
Download `admin/api/*.php`, `app.js`, `sw.js`, `data/.htaccess` from the live server and compare with the hashes above.
If any differs, **stop**: the live code is the reference; re-base the patches on it first.

### 1. Back up (before anything else)
FTP-download the whole `/tvfrog/` folder **except `stefy/`** into
`G:\Il mio Drive\5 - Backups\tvfrog (<date>)\backup_<YYYY-MM-DD_HH-MM>\`, same layout as the earlier backups.
Check that `data/app_data.json` is there, is valid JSON and has the expected size (≈ 425 KB on 2026-11-07),
and that `admin/api/.auth_tokens` was copied. This copy is also the pre-migration copy of the data.

### 2. Server bridge (data_handler + ops)
Upload `admin/api/_tvfrog_common.php`, `admin/api/ops.php`, `admin/api/.htaccess`, `data/.htaccess`, then
replace `admin/api/data_handler.php`.

Verify (token = one from a logged-in browser: `localStorage['tvfrog-auth-token']`):
```
curl -si -H "X-Auth-Token: $T" "https://<host>/tvfrog/admin/api/data_handler.php" | head -20      # 200, ETag header
curl -si -H "X-Auth-Token: $T" -H 'If-None-Match: "<that etag>"' ".../data_handler.php" | head -1  # 304
curl -si -X DELETE -H "X-Auth-Token: $T" ".../data_handler.php" | head -1                          # 405
curl -si -X POST -H "X-Auth-Token: $T" -d 'null' ".../data_handler.php" | head -1                  # 400
curl -si ".../admin/api/.auth_tokens" | head -1          # 403
curl -si ".../admin/api/_tvfrog_common.php" | head -1    # 403
curl -si "https://<host>/tvfrog/data/app_data.json" | head -1   # 403
curl -si -X POST -H "X-Auth-Token: $T" -d '{}' ".../admin/api/ops.php" | head -1   # 400 Missing opId (proves ops.php runs)
```
Then open the web app, tick and untick one episode: both save, and `data/backups/` now exists (check by FTP).

### 3. nowfrog
Settings › Connections › TVfrog: address `https://<host>/tvfrog/`, Log in. TV Shows loads; tick an episode in the
app; reload the web app: the tick is there.

### 4. auth.php (recommended)
1. Copy the bcrypt hash from line 5 of the **live** `auth.php` (only the `$2y$…` value, without quotes) into a
   file named `.password_hash` (no newline needed) and upload it to `/tvfrog/admin/api/`.
   Better: rotate the password at the same time (the old one is hinted in the comment on line 4):
   `php -r 'echo password_hash("<new password>", PASSWORD_DEFAULT);' > .password_hash`.
2. Replace `admin/api/auth.php`.
3. Verify: `curl -si ".../admin/api/.password_hash" | head -1` → 403; log in to the web app in a private window;
   log in from nowfrog (Settings › TVfrog › Log out, Log in). Existing tokens keep working (same token file format,
   entries just gain an optional `device`).
If login fails with "Login is not configured", `.password_hash` is missing or empty.

**Fix (2026-12-09, deployed):** the first patched `auth.php` (SHA-256 `d6a84519…`) held `flock()` on
`.auth_tokens` through one handle and then saved with `file_put_contents(…, LOCK_EX)`, which opens a second handle
and on Linux waits for the first one's lock forever. Every login with the right password (and every `logout`) hung
until the app gave up after 30 s ("You're offline."); wrong passwords still answered 401, and tokens issued before the
deploy kept working, so nothing else showed it. The WebAssembly tests could not catch it (flock never blocks there).
Now the token list is read, changed and written through the locked handle (`tvf_update_tokens`), and
`tests/native_auth_test.php` checks login/verify/logout on a real PHP (`PHP_BIN=… node run-tests.mjs`). Live file:
SHA-256 `6cf979e6…`; backup of the previous one in `tvfrog (8-12-26)/backup_2026-12-09_1122_before-auth-lock-fix/`.
Rollback: re-upload that `auth.php` (logins hang again).

### 5. Web client
In the folder downloaded at step 1: `patch -p1 < web-client.patch` (from this folder; it patches `app.js` and
`sw.js`), then upload both. Verify: reload the web app twice (the service worker swaps to `tvfrog-v19`); tick an
episode → in `app_data.json` its value is a time like `"2026-12-09T21:14:05Z"`; open the app in two tabs, tick
in one, tick in the other → the second shows "changed somewhere else" and reloads instead of overwriting.

Note (2026-12-08, v16 → v17): the first release of this patch (`tvfrog-v16`) precached the shell with a plain
`cache.addAll`, which can be answered from the browser's HTTP cache. The host sends no `Cache-Control`, so a
browser that had loaded TVfrog in the previous few days stored the **old** `app.js` in `tvfrog-v16`, and the
cache-first shell kept serving it. v17 fetches each shell file with `fetch(url, {cache: 'reload'})` during
install, deletes the older shell caches on activate (`skipWaiting` + `clients.claim` as before), so any
browser gets the current `app.js` on the next load after the new worker installs. Bump `CACHE_NAME` again
on every release of `app.js`.

**v19 (2026-12-08, deployed):** with v17 the patched `app.js` finally reached browsers and failed at start-up
(`ReferenceError: Cannot access 'dataLoaded' before initialization`): almost all of `app.js` runs inside one async
`DOMContentLoaded` handler, and `let dataLoaded` / `let dataEtag` were declared after the start-up block
(`// Check token on load` → `initApp()` → `loadData()`). The live file was rolled back (SW `tvfrog-v18`), the two
declarations now sit just above `// Check token on load` (the only top-level declarations the patch adds; the rest
are hoisted functions), and `CACHE_NAME` is `tvfrog-v19`. Checked in a browser against a local stub (Next Up,
Calendar, show page ticks, a tick saved as an ISO time with `If-Match`, a stale save answered 412 and reloaded),
then live: after one reload the page runs the patched `app.js`, Next Up renders, show pages show their ticks,
no errors.

### 6. Migration: strip the fake watch dates (owner decision 2026-12-08)
Only after step 1 (backup). Upload `migrations/strip_fake_watch_dates.php` to `/tvfrog/admin/api/`, then:
```
curl -s -X POST -H "X-Auth-Token: $T" ".../admin/api/strip_fake_watch_dates.php"                     # dry run
curl -s -X POST -H "X-Auth-Token: $T" -d '{"apply":true}' ".../admin/api/strip_fake_watch_dates.php" # apply
```
Dry run: expect `before.dates` ≈ 5,976 (the imported dates), `before.timestamps` = ticks made with nowfrog or the
patched web app (kept), `changed` = `before.dates` (+ any legacy array keys). Apply: `after.dates` = 0, `backup` =
`data/backups/app_data-pre-strip-<time>.json` (check it exists by FTP). **Delete the script from the server.**
Re-running it is harmless (changes 0). Alternative without uploading: run it on a downloaded copy with
`php strip_fake_watch_dates.php app_data.json --apply`, then upload — only if nobody uses the app meanwhile.

nowfrog already ignores the old day-only dates (it only trusts timestamps, or day-only dates from 2026-12-08 on),
so the app is correct before and after the migration; the migration cleans the file for every other reader.

## Rollback
- Code: re-upload `admin/api/data_handler.php`, `admin/api/auth.php`, `app.js`, `sw.js`, `data/.htaccess` from the
  step-1 backup; delete `admin/api/ops.php`, `admin/api/_tvfrog_common.php`, `admin/api/.htaccess`,
  `admin/api/.password_hash`, `admin/api/strip_fake_watch_dates.php`. (Restore order: `data_handler.php` and
  `auth.php` before deleting `_tvfrog_common.php`, which they include.)
- Data: copy `data/backups/app_data-pre-strip-*.json` (before the migration), `data/backups/app_data-prev.json`
  (the version before the last save) or a daily `data/backups/app_data-YYYY-MM-DD.json` over `data/app_data.json`.
  The step-1 download is the copy of last resort.
- Leftovers that are harmless if kept: `data/backups/`, `data/ops_seen.json`, `data/.app_data.lock`.
- nowfrog after a rollback: it falls back to the whole-file mode automatically (below).

## Before deploy (what nowfrog does today)
Without `ops.php` (404), nowfrog sends each queued change by downloading the file, applying the change and posting
it straight back (seconds apart, with `If-Match`, ignored by the old server). It never posts if the download failed
or came back empty. Without the server patch, the unpatched web app can still overwrite a change made in nowfrog if
a browser tab was open since before it (its whole-file save from an old copy): deploy steps 2 and 5 together.

## Notes
- `data/` must stay non-public: it now also holds `backups/` and `ops_seen.json`.
- Watch values in `watchedEpisodes`: `true` (watched, date unknown) or an ISO time (`2026-12-09T21:14:05Z`, UTC)
  written by nowfrog (`ops.php` clamps a future time to the server time) and by the patched web app. Only keys
  matter to the web app and `stats.html`, so both formats work everywhere.
- Not changed, noted for later: screenshots stay public URLs (unguessable names); `stats.html` still counts only
  shows in Seen (nowfrog's stats count every watched show).
