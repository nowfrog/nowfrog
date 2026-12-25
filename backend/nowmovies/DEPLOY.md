# NowMovies server bridge: deploy guide

This folder mirrors `public_html/nowmovies/` on the host. It adds a JSON API for the native app
(`admin/api.php`), moves the shared logic into `admin/lib.php`, and patches the website's
`admin/update_list.php`, `scripts.js` and `sw.js`. Data files (`liste/*.json`, `screenshots/`) are
not shipped: the live ones stay where they are and keep the same format.

In this guide, `https://<site>/nowmovies/` stands for the real address.

Files:

| File | Upload to | Status |
|---|---|---|
| `admin/lib.php` | `nowmovies/admin/lib.php` | new |
| `admin/api.php` | `nowmovies/admin/api.php` | new |
| `admin/update_list.php` | `nowmovies/admin/update_list.php` | patched production file |
| `admin/.htaccess` | `nowmovies/admin/.htaccess` | new |
| `liste/.htaccess` | `nowmovies/liste/.htaccess` | new |
| `screenshots/.htaccess` | `nowmovies/screenshots/.htaccess` | new (the only upload folder) |
| `sw.js` | `nowmovies/sw.js` | patched production file |
| `scripts.js` | `nowmovies/scripts.js` | patched production file |
| `stats.html` | `nowmovies/stats.html` | patched production file |
| `config.example.php` | **never upload into public_html**; template for `~/nowmovies-private/config.php` | new |

`admin/db_export.php` is **deliberately not shipped and must stay untouched on the server** (owner
decision). It is unrelated to NowMovies data; a separate review of it is still recommended.

Requirements: PHP 7.1 or newer (the production file already needs 7.1), curl or an HTTPS stream
wrapper. GD is optional (only for thumbnails; without it `thumb` redirects to the original image).

---

## 1. What this fixes

| # | Problem in the 2026-11-07 code | Fix |
|---|---|---|
| 1 | TMDB key and admin password hash were inline in `admin/update_list.php`. | Both now live in `~/nowmovies-private/config.php`, outside `public_html`, loaded by `nm_config()`. No secret is in any uploaded file. |
| 2 | No locking and no atomic writes: two edits at once (website + app) could overwrite each other; a crash mid-write could truncate a list. | Every read-modify-write of a list or the manifest runs under one `flock` lock (`admin/.nowmovies-write.lock`). Files are written to `<file>.tmp-<random>` and `rename()`d into place; the previous version is kept as `<file>.bak`. A list file that cannot be decoded now stops the request instead of being replaced by an almost empty list. |
| 3 | TLS verification was turned off for TMDB calls. | On for curl (`CURLOPT_SSL_VERIFYPEER`, `VERIFYHOST 2`) and for the `file_get_contents` fallback. Optional `ca_bundle` in the config if the host's CA roots are too old. |
| 4 | `saveManifest()` dropped the `name` field, so lists could not have display names. | `name` is kept (written only when set). |
| 5 | The new-list colour picker was ignored; new lists were always grey. | `create` accepts `color` (the website now sends it) and `list_display_name`; with no colour it picks one from the original `randomListColor()` palette. |
| 6 | Deleting a screenshot removed its path from one list only; other lists kept a dangling path that the next `add` merged back. | `delete_single_screenshot` removes the path from every list containing the film, deletes the file and its cached thumbnails. |
| 7 | A new list was written as `[]` (JSON array). | Empty lists are written as `{}`; `[]` is still accepted when reading. |
| 8 | The admin session never expired app-side (`login_time` was stored but not checked). | Sessions older than 7 days count as logged out. Session cookie gets HttpOnly, SameSite=Lax and Secure (on HTTPS); the session id is regenerated at login. |
| 9 | No CSRF protection and no real login throttling. | Cookie-authenticated requests with an `Origin` header from another host get 403. Login (website and app) is limited to 10 failures per IP in 15 minutes (429), on top of the existing 2 s delay. |
| 10 | The service worker never installed (it pre-cached `./manifest.json`, which does not exist) and, once fixed, would have served stale code forever (cache-first, fixed cache name). | Pre-caches `./site.webmanifest`, caches assets one by one, cache renamed `nowmovies-v2`, app shell is network-first with cache fallback offline. |
| 11 | Moving a film out of the watchlist ignored the `add` response and always removed it, so a failed add lost the film. | `moveFromWatchlist` removes from the watchlist only after a successful `add`; on failure it shows the error and keeps the film. The app has an atomic `move` action. |
| 12 | The remove button ignored server responses. | Responses are checked and errors shown. |
| 13 | The website forgot the admin login on every reload (`auth_status` was never called). | On load the page calls `auth_status` and restores the admin UI if the session is still valid. |
| 14 | `placeholder.png` (used for films without a poster) does not exist. | Inline SVG placeholder. |
| 15 | Ratings were free text (`7/10`, `5,5`, `-`, empty). | Written normalized: `"7"`, `"7.5"` (0 to 10, one decimal). Unparsable input on the website counts as "no rating given". Existing data is not rewritten until a film is touched (or `sync_all` is run). |
| 16 | The website's screenshot upload (`add` with `screenshots[]`) kept any file name and extension, so a non-image (for example a script) could be stored in the public `screenshots/` folder. | Uploads go through the same checks as the app API: extension allowlist (jpg, jpeg, png, heic, heif, webp) plus a content check (`getimagesize`, or the HEIC `ftyp` box), max 25 MB, sanitised names with no extra dots (`x.php.jpg` becomes `x_php.jpg`). A rejected file stops the request before anything is written. New `screenshots/.htaccess` denies script-like files and switches PHP off for the whole folder (including `_thumbs/`). |
| 17 | Cast names and characters in the film modal were inserted as HTML (`innerHTML` with TMDB/list data). | Built with DOM nodes and `textContent`; `profile_path` is validated before it becomes an image URL. |
| 18 | Admin search results (title, year) and the search error message were inserted as HTML. | `textContent`. |
| 19 | `stats.html` built person cards, poster cards, info cards and the summary sentences (director/actor names, titles, genres, countries) as HTML strings from TMDB/list data, and put the manifest colour into a `style` attribute unchecked. | All of them are built with `createElement` + `textContent` (bold parts are `<strong>` elements with text). `poster_path`/`profile_path` must match `^/[A-Za-z0-9._/-]+$`, `imdb_id` must match `^ttd+$`, manifest colours must match `^#[0-9A-Fa-f]{3,8}$` (else grey). The remaining `innerHTML` holds only static markup, numbers and the validated colour. |

Also: a list slug `manifest` is refused (it would have overwritten `liste/manifest.json`); deleting
a list renames its file to `liste/<slug>.json.bak` instead of unlinking it.

Not changed: the website's other behaviour, response shapes and (Italian) messages; the nav rebuild
after create/delete; global search; the stats page's content and charts (only its HTML building changed).

Side effect to expect: the first write to each list re-encodes it with unescaped slashes
(`"/abc.jpg"` instead of `"\/abc.jpg"`). The data is identical; only a text diff looks big.

---

## 2. Bridge API (`admin/api.php`)

- URL: `https://<site>/nowmovies/admin/api.php?action=<name>` (the action may also be a body field).
- Body: JSON with `Content-Type: application/json`, otherwise form fields (multipart for uploads).
- Auth: `Authorization: Bearer <token>` from `token_login`. If the host strips that header, send the
  same token as `X-NowMovies-Token: <token>`. The website session cookie also works (writes then
  need a same-site `Origin`).
- Answers are JSON, `{"ok": true, ...}` on success, `{"error": "..."}` with a real status on failure:
  400 bad input, 401 not logged in / bad token, 403 cross-site, 404 not found, 405 wrong method,
  409 conflict, 429 throttled, 502 TMDB failed, 500 other. `thumb` is the only non-JSON action.
- tmdb ids are integers in JSON; list keys inside the files stay strings. Slugs are reduced to
  `[a-z0-9_-]`. Writes require POST. Writes marked "idempotent" are safe to replay from an offline queue.
- Tokens are HMAC-SHA256 signed (`base64url(payload).base64url(sig)`, payload `{sub:"admin", iat, exp}`),
  valid `token_ttl_days` (default 180). Changing `token_secret` revokes all of them.

| Action | Method / auth | Input | Success body |
|---|---|---|---|
| `token_login` | POST, public | `password` | `token`, `expires_at` (ISO 8601 UTC). Wrong password: 2 s delay + 401. |
| `whoami` | GET, public | | `authenticated`, `via` (`bearer`/`session`/null), `expires_at` or null |
| `lists_meta` | GET, public | | `lists: [{slug, name\|null, description, color, protected, count, mtime, bytes, etag}]` in manifest order; `etag` = md5 of the file |
| `movie` | GET, public | `id` | `movie` (record from the first list containing it), `lists`, `rating` (normalized or null), `screenshots` (union). 404 if in no list |
| `thumb` | GET, public | `path` (`screenshots/<id>/<file>`), `w` 100..1200 (default 600) | JPEG (q 80, width `w`, cached in `screenshots/_thumbs/`, `Cache-Control: public, max-age=31536000`), or 302 to the original when GD/format is unavailable |
| `tmdb_search` | POST, auth | `query`, `language` (default `en-US`) | `results: [{id, title, original_title, year, release_date, poster_path, overview}]` (max 20) |
| `tmdb_movie` | POST, auth | `id`, `language`? | `movie` in the stored-record shape. 404 if TMDB has no such film |
| `tmdb_now_playing` | GET/POST, auth | `region` (default `IT`), `language` (default `en-US`), `pages` (1 to 3, default 3) | `region, language, dates: {minimum, maximum}, results: [{id, title, original_title, release_date, poster_path, backdrop_path, overview, genres: [names], popularity}]`. TMDB `movie/now_playing`, kept 12 h in `admin/.nowmovies-now-playing-*.json`. Used by the app's "Now in Cinemas" (new in 1.1.1: upload `admin/api.php` again) |
| `resolve` | POST, auth | `query`: `tmdb:123`, `123`, a TMDB URL, or anything containing `tt1234567` | `tmdb_id`. 404 if not resolvable |
| `add` | POST, auth, idempotent | `list`, `tmdb_id`, `rating`? (absent = keep, null/""/"-" = clear everywhere), `added_date`? | `movie`, `lists_updated` (slugs). TMDB refresh; if TMDB fails but the film is stored somewhere, that record is reused. Rating: given > this list > other lists, synced to every list; screenshots: union, synced; `added_date`: given > existing in this list > today when new. Creates the list file and manifest entry if missing |
| `move` | POST, auth, idempotent | `tmdb_id`, `from`, `to`, `rating`?, `added_date`? | `movie`, `lists_updated`. One locked operation: write to `to`, then remove from `from`. Already in `to` and not in `from` = ok, nothing changes. In neither and TMDB down = 502, nothing changes |
| `remove` | POST, auth, idempotent | `list`, `tmdb_id` | `removed` (false if it was not there) |
| `remove_everywhere` | POST, auth, idempotent | `tmdb_id`, `delete_screenshots`? (default false) | `lists` (slugs it was removed from), `deleted_screenshots` |
| `set_rating` | POST, auth, idempotent | `tmdb_id`, `rating` (string/number, or null/"" to clear) | `rating`, `lists_updated`. 404 if in no list |
| `set_added_date` | POST, auth, idempotent | `list`, `tmdb_id`, `date` (`YYYY-MM-DD` or null to clear) | `added_date`. 404 if not in that list |
| `upload_screenshots` | POST multipart, auth | `tmdb_id`, files `screenshots[]` (jpg/jpeg/png/heic/heif/webp, max 25 MB each) | `uploaded` (paths), `screenshots` (full union, written to every list with the film). 404 if in no list. Re-uploading identical bytes reuses the existing file (replay-safe) |
| `delete_screenshot` | POST, auth, idempotent | `tmdb_id`, `path` | `remaining`. Removes the path from every list, deletes the file and its thumbnails |
| `create_list` | POST, auth, idempotent | `name`, `slug`?, `color`? (`#rrggbb`), `description`? | `existed`, `list` ({slug, name, description, color, protected}). Slug from `slug`, else from `name` (lowercase, spaces to `_`, `[a-z0-9_]`). No colour = random palette colour |
| `update_list` | POST, auth | `slug`, `name`? ("" clears), `color`?, `description`? | `list`. 404 if not in the manifest |
| `delete_list` | POST, auth, idempotent | `slug` | `deleted`. 409 for `favourites`, `watchlist` and protected lists. File kept as `liste/<slug>.json.bak`; screenshots untouched |
| `reorder_lists` | POST, auth, idempotent | `slugs` (array) | `order`. Named slugs first in that order, the rest keep their relative order; unknown slugs ignored |
| `refresh_metadata` | POST, auth | `tmdb_ids` (max 50) **or** `list` (+ `offset`, 50 films per call), `language`? | `refreshed` (count), `failed` (ids), `total`, `next_offset` (null when done). Keeps `your-rating`, `added_date`, `screenshots` |

`update_list.php` (website) keeps all its actions and answers. Changes visible to it: `create`
accepts `color` and `list_display_name`; `add` accepts `added_date`; Bearer tokens are accepted;
`login` can answer 429; cookie requests from another origin get 403; a damaged list file now
answers HTTP 500 instead of being overwritten.

---

## 3. Deploy procedure

Use FTP/SFTP or the host's File Manager. Do not edit files directly on the server.

### Step 0. Check the live code against the 2026-11-07 backup

Download the live `nowmovies/` folder (at least `admin/update_list.php`, `scripts.js`, `sw.js`,
`stats.html`, `index.html`) and compare with the 2026-11-07 backup:

```sh
diff -u backup_2026-11-07_16-08/admin/update_list.php live/admin/update_list.php
diff -u --strip-trailing-cr backup_2026-11-07_16-08/scripts.js live/scripts.js
diff -u backup_2026-11-07_16-08/sw.js live/sw.js
diff -u --strip-trailing-cr backup_2026-11-07_16-08/stats.html live/stats.html
```

If any of them differ, merge those live changes into the files in this folder before uploading.
(`scripts.js` and `stats.html` in production use CRLF line endings and these copies use LF; that is not a change.)

### Step 1. Full backup

Download the whole `public_html/nowmovies/` folder (including dotfiles) and keep it until the new
version has been in use for a while. This is also the rollback copy.

### Step 2. Create the private config (outside public_html)

1. In the home folder (the one that contains `public_html`), create `nowmovies-private/` and inside
   it `config.php`, starting from `config.example.php`.
2. Copy the TMDB key and the bcrypt hash out of the **current live** `admin/update_list.php`
   (lines 5 and 6: `$apiKey` and `$adminPassword`) into `tmdb_api_key` and `admin_password_hash`.
   Copy the values only, never the files themselves, and do not paste them anywhere else.
3. Generate a new `token_secret`: `php -r 'echo bin2hex(random_bytes(32)), PHP_EOL;'` (on any
   machine with PHP, or the host's terminal).
4. Permissions: folder 700, `config.php` 600.

If the host does not allow a folder next to `public_html`, set the environment variable
`NOWMOVIES_CONFIG` (for example `SetEnv NOWMOVIES_CONFIG /full/path/config.php` in a server config
the host supports) to another non-public path.

### Step 3. Upload, in this order

1. `admin/lib.php`, `admin/api.php` (nothing uses them yet, so the site is unaffected).
2. Check that the config is found:
   ```sh
   curl -s 'https://<site>/nowmovies/admin/api.php?action=whoami'
   # expected: {"ok":true,"authenticated":false,"via":null,"expires_at":null}
   # {"error":"Server not configured"} means step 2 is wrong: fix it before going on.
   ```
3. `admin/update_list.php`, then `sw.js`, then `scripts.js`, then `stats.html`.
4. `screenshots/.htaccess`, `admin/.htaccess` and `liste/.htaccess` (step 5).

### Step 4. Leave `admin/db_export.php` alone

It stays exactly as it is on the server (owner decision). Do not overwrite or delete it. A separate
review of that file is still recommended.

### Step 5. Access rules

- `admin/.htaccess`: passes the `Authorization` header to PHP and denies dotfiles
  (`.nowmovies-write.lock`, `.nowmovies-login-failures.json`, `.nowmovies-meta-cache.json`), `*.bak`,
  `*.tmp-*`, `*.lock` and `lib.php`.
- `liste/.htaccess`: denies `*.bak`, `*.tmp-*` and dotfiles; the list JSON files stay public.
- `screenshots/.htaccess` (upload folder, covers every film folder and `_thumbs/`): denies any
  `.php*`, `.phtml`, `.phar`, `.cgi`, `.pl`, `.py`, `.sh`, `.shtml` file and dotfiles, removes the PHP
  handler (`RemoveHandler`/`RemoveType`) and, where mod_php is used, sets `php_flag engine off`
  (wrapped in `<IfModule>` because that directive is a 500 error on CGI/FastCGI hosts). It is the
  only folder that receives uploads.

Before uploading it, list `screenshots/` by FTP and check that it holds only images (and their
folders); delete anything else after downloading a copy for inspection. After uploading it:

```sh
curl -s -o /dev/null -w '%{http_code}\n' 'https://<site>/nowmovies/screenshots/<id>/<file>.jpeg'   # 200
curl -s -o /dev/null -w '%{http_code}\n' 'https://<site>/nowmovies/screenshots/nope.php'          # 403 (or 404)
```

If the site shows "500 Internal Server Error" right after uploading an `.htaccess`, delete it and
report: the host may not allow one of its directives.

Upload limits: `upload_screenshots` accepts up to 25 MB per file, but PHP's `upload_max_filesize`
and `post_max_size` on the host may be lower; raise them in the host's PHP settings if needed.

### Step 6. Verify

Read-only checks first:

```sh
BASE='https://<site>/nowmovies/admin/api.php'
curl -s "$BASE?action=lists_meta"                       # every list, with count/etag
curl -s "$BASE?action=whoami"                           # authenticated:false
curl -s "$BASE?action=movie&id=<an id from a list>"     # record, lists, rating, screenshots
curl -sI "$BASE?action=thumb&path=screenshots/<id>/<file>&w=400"   # 200 image/jpeg, or 302
curl -s -o /dev/null -w '%{http_code}\n' 'https://<site>/nowmovies/liste/manifest.json.bak'  # 403 or 404
curl -s -o /dev/null -w '%{http_code}\n' 'https://<site>/nowmovies/admin/.nowmovies-write.lock'  # 403 or 404
```

Then log in (type the password at the prompt so it does not end up in the shell history):

```sh
read -rs NM_PW
TOKEN=$(curl -s -X POST "$BASE?action=token_login" -H 'Content-Type: application/json' \
  --data "{\"password\":\"$NM_PW\"}" | sed -n 's/.*"token":"\([^"]*\)".*/\1/p'); unset NM_PW
AUTH="Authorization: Bearer $TOKEN"
curl -s "$BASE?action=whoami" -H "$AUTH"                # authenticated:true, via:"bearer"
```

If `whoami` says `authenticated:false` with a fresh token, the host strips the header: retry with
`-H "X-NowMovies-Token: $TOKEN"` and use that header in the app.

A harmless write cycle on a scratch list:

```sh
J='Content-Type: application/json'
curl -s -X POST "$BASE?action=create_list"  -H "$AUTH" -H "$J" --data '{"name":"zz test","slug":"zz_test","color":"#5856d6"}'
curl -s -X POST "$BASE?action=tmdb_search"  -H "$AUTH" -H "$J" --data '{"query":"Fight Club"}'
curl -s -X POST "$BASE?action=add"          -H "$AUTH" -H "$J" --data '{"list":"zz_test","tmdb_id":550}'
curl -s -X POST "$BASE?action=set_rating"   -H "$AUTH" -H "$J" --data '{"tmdb_id":550,"rating":"7,5"}'
#   -> rating "7.5"; lists_updated also names every real list that holds this film
curl -s -X POST "$BASE?action=delete_list"  -H "$AUTH" -H "$J" --data '{"slug":"zz_test"}'
```

Note: `set_rating` changes the rating in every list that contains the film, so pick a film that is
in no real list (or set the original rating back afterwards). After the test, delete
`liste/zz_test.json.bak` by FTP.

Then on the website (desktop and phone): log in; reload the page (the admin bar must still be
there); add a film to a list; remove it; move a watchlist film to a `seen_` list; create a list with
a colour and delete it; delete a screenshot and check it disappears from every list showing the
film; check that the browser's devtools show the service worker `nowmovies-v2` as activated.

### Step 7. Rollback

1. Put back `admin/update_list.php`, `scripts.js`, `sw.js` and `stats.html` from the step 1 backup.
2. Delete `admin/api.php`, `admin/lib.php`, `admin/.htaccess`, `liste/.htaccess` and the
   `admin/.nowmovies-*` files. Keep `screenshots/.htaccess` (it is safe with the old code too).
3. `~/nowmovies-private/config.php` can stay (nothing reads it after the rollback).

The list files written by the new code stay readable by the old code (`{}` is read as an empty
list). The old `saveManifest()` will drop any `name` set in the meantime. Browsers that already run
the `nowmovies-v2` service worker keep it (the old `sw.js` fails to install), which is harmless
because it is network-first.

---

## 4. Changed lines in `scripts.js`

Line numbers are those of the new file (old file numbers in brackets). Everything else is
byte-identical to the 2026-11-07 production file apart from CRLF -> LF.

| Lines (new) | Lines (old) | Change |
|---|---|---|
| 61-62 | after 60 | `PLACEHOLDER_POSTER` inline SVG constant |
| 210 | 208 | card poster fallback uses `PLACEHOLDER_POSTER` instead of `placeholder.png` |
| 338 | 336 | modal poster fallback uses `PLACEHOLDER_POSTER` |
| 398-412 | 397-398 | cast list built with `createElement` + `textContent`; `profile_path` must match `^/[A-Za-z0-9._/-]+$` (XSS fix) |
| 616-628 | after 600 | new helper `postAdminAction(fd)` (returns the error message or null) |
| 648-653 | 620 | `moveFromWatchlist`: check the `add` result; on failure alert and keep the film |
| 661-662 | 628 | `moveFromWatchlist`: check the watchlist `remove` result |
| 682-687 | after 647 | remove handler: `removeErrors` list and `removeFrom()` helper |
| 704, 713, 723 | 664, 673, 683 | remove handler: calls go through `removeFrom()` |
| 727-728 | after 686 | remove handler: alert collected errors |
| 1073-1094 | after 1030 | `enterAdminMode()` (the former login-success block) and `restoreAdminSession()` (`auth_status`) |
| 1110 | 1046-1052 | login success calls `enterAdminMode()` |
| 1377-1384 | 1319 | admin search result title/year via `textContent` (XSS fix) |
| 1393-1397 | 1328 | admin search error message via `textContent` (XSS fix) |
| 1575 | after 1505 | new-list form sends `color` from `#admin-new-list-color` |
| 1856-1857 | 1786 | `initializeApp` awaits the nav, then calls `restoreAdminSession()` |

All remaining `innerHTML` assignments in `scripts.js` are static strings or `''`.

## 5. Changed parts of `stats.html`

Only the inline script changed (CRLF -> LF apart): new helpers `safeColor`, `tmdbImg`, `nmEl`, `ph`
(before `pr()`), and DOM-built versions of `rtCard`, `facts`, `mkPosters`, `mkPeople`, `mkIc`,
`mkIc2`; `selectStats` and `showList` pass the manifest colour through `safeColor`; `showList` and
`showWatched` insert the summary sentences into an empty `#ffB` container after `ct.innerHTML`.
Check with `diff -u --strip-trailing-cr` against the 2026-11-07 file.
