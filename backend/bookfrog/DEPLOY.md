# BookFrog server changes for nowfrog

Everything here is additive and backward-compatible: the web app at `<site>/bookfrog/` keeps working, its data
files keep their format, and nothing is migrated. Until this is deployed the nowfrog Books section still
**reads** the library (it falls back to the public `api.php?action=getBooks/getLists`), but it cannot log in,
and edits stay queued on the phone.

| File | What it is |
|---|---|
| `bridge.php` | New endpoint for the app: device tokens, revisioned library, small idempotent writes, covers, activity events, lookups behind login. No secret inside (it reads the admin hash and the Google key from `api.php`, or from `data/.secrets.php` if you create one). |
| `patches/api.php.patch` | Fixes in the web API (dossier bugs 1, 3, 4, 6, 10, 12) and reading dates/events for web edits. Diff against the live `api.php` (sha256 `5c23b30c…2142851`, unchanged since 2026-08-24). Does not touch the lines with the password hash or the Google key. |
| `patches/js-app.js.patch`, `patches/js-db.js.patch`, `patches/sw.js.patch` | Web client fixes (bugs 1, 4, 7, 8, 9, 11, 14). |
| `htaccess/data/.htaccess` | Denies direct downloads of `data/*.json` (bug 13). |
| `htaccess/covers/.htaccess` | Nothing in `covers/` can run as code (bug 3); `covers/.trash/` is not served. |

## 1. Back up first

Download the whole `/bookfrog` folder over FTP (the SAVEME `backup_bookfrog.py` job does exactly this; it is
currently `"enabled": false`, run it by hand or re-enable it). Keep at least `api.php`, `js/`, `sw.js`,
`data/` and `covers/`.

Check that the live `api.php` is still the studied one:

```bash
sha256sum api.php   # 5c23b30c23c13a98ada651e8a43781364d5449af3d0d6bf2ff3261abf2142851
```

If it differs, the patch may still apply (it uses context), but read the rejects before uploading anything.

## 2. Patch and upload

In a copy of the downloaded folder (Git Bash has `patch`):

```bash
cd bookfrog-copy
patch -p1 --dry-run < .../backend/bookfrog/patches/api.php.patch     # must say "checking file api.php" only
patch -p1 < .../backend/bookfrog/patches/api.php.patch
patch -p1 < .../backend/bookfrog/patches/js-app.js.patch
patch -p1 < .../backend/bookfrog/patches/js-db.js.patch
patch -p1 < .../backend/bookfrog/patches/sw.js.patch
php -l api.php                                                       # if PHP is at hand
```

Upload, in this order:

1. `htaccess/data/.htaccess` → `/bookfrog/data/.htaccess`
2. `htaccess/covers/.htaccess` → `/bookfrog/covers/.htaccess`
3. `bridge.php` → `/bookfrog/bridge.php`
4. patched `api.php` → `/bookfrog/api.php`
5. patched `js/app.js`, `js/db.js`, `sw.js`

Housekeeping from the dossier (optional, after the backup):

- delete the obsolete `/bookfrog/books.json` (5.3 MB June import with base64 covers, public) and the 0-byte
  `/bookfrog/covers/-`;
- delete `setup_hash.php` from the Drive project folder (it holds the admin password in plain text);
- the Google Books key has been in Drive backups for months: consider making a new one restricted to the
  Books API and putting it in `data/.secrets.php`:

  ```php
  <?php return ['googleKey' => 'NEW-KEY', 'adminHash' => '$2y$12$...same hash as api.php...'];
  ```

  `bridge.php` prefers this file; `api.php` keeps its own copy until you edit it by hand.

PHP requirements: 7.4+ (the live code already uses arrow functions), `mbstring` (standard on Bluehost).

## 3. Verify

Read-only checks (replace `<site>`):

```bash
curl -s "https://<site>/bookfrog/bridge.php?action=library" | head -c 200     # {"rev":"…","serverTime":…,"books":[…
curl -s "https://<site>/bookfrog/bridge.php?action=status"                    # {"loggedIn":false,"rev":"…"}
curl -s -o /dev/null -w "%{http_code}\n" "https://<site>/bookfrog/data/books.json"   # 403
curl -s "https://<site>/bookfrog/api.php?action=getBooks" | head -c 100      # still works for the web app
```

Then:

1. Web app: open `<site>/bookfrog/`, pull to refresh twice (new service worker), log in as admin, edit a book
   that has tags (e.g. one in "Physical"): after saving, the tags and the legacy fields are still in
   `data/books.json` (download it over FTP, the browser can no longer fetch it).
2. Web app: upload a cover; the file in `covers/` is named `cover_<id>_<ms>.jpg` and the book points at it.
3. nowfrog: Settings › Connections › BookFrog › Log in with the admin password. The status turns "Synced".
   Mark a book "Reading": `data/events.json` gets a `started` event and the book a `startedAt`.
4. nowfrog offline (airplane mode): edit a book, add a cover, create a list; back online the changes arrive
   and the web app shows them after a reload.

## 4. Roll back

- Restore the backed-up `api.php`, `js/app.js`, `js/db.js`, `sw.js`.
- Delete `bridge.php`, `data/.htaccess`, `covers/.htaccess`.
- New files the bridge may have created can stay (the web app ignores them) or be deleted:
  `data/events.json`, `data/.tokens.json`, `data/.login-failures.json`, `data/.bridge.lock`, `covers/.trash/`.
- Book records may carry new keys (`startedAt`, `finishedAt`, `updatedAt`, `lastReadingPage`): the web app
  ignores unknown keys, so nothing needs to be undone.

## What the bridge does (reference)

All `POST bridge.php?action=…` with a JSON body (`Content-Type: application/json`, otherwise 415) and the
token in `X-Auth-Token` (also accepted: `Authorization: Bearer`, which some CGI setups drop). Reads are `GET`.

| Action | Body / query | Answer |
|---|---|---|
| `login` | `{password, deviceName}` | `{token, expiresAt}`; tokens last a year and are stored hashed in `data/.tokens.json`; 5 failures per IP in 15 min → 429 |
| `logout` | — | revokes this token |
| `status` (GET) | — | `{loggedIn, rev}` |
| `library` (GET, public) | `rev=` | `{rev, unchanged:true}` or `{rev, serverTime, books, lists}` |
| `events` (GET) | `after=` | `{events, next}` from `data/events.json` |
| `createBook` | `{book}` | upsert by the phone's id (a replay merges) |
| `patchBook` | `{id, fields}` | merges the fields; `null` removes a key; 404 if the book is gone |
| `deleteBook` | `{id}` | also leaves every list; cover to `covers/.trash/` |
| `clearBooks` | — | empties books and the lists' ids |
| `uploadCover` | `{bookId, dataUrl}` | real images only; new file name each time; sets `book.cover` |
| `deleteCover` | `{bookId}` | |
| `createList` | `{id, name}` | idempotent |
| `renameList`, `deleteList` | `{id, name?}` | |
| `reorderLists` | `{ids}` | |
| `addToList`, `removeFromList`, `reorderList` | `{listId, bookIds}` | |
| `addEvents` | `{events}` | activity events (`added`, `started`, `finished`, `abandoned`, `read` with pages); duplicates by id ignored |
| `importBooks` | `{books}` | restore: whole-object upsert, `coverData` → cover file |
| `importLists` | `{lists}` | restore: merge by id |
| `lookupISBN`, `lookupTitle` | `{isbn}` / `{title}` | same answers as `api.php` (Google Books, then Open Library) |
