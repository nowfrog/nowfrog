# YouTube watch history from Google Takeout

Feeds Life Clock › Time Spent › **YouTube & Shorts (estimate)**.

Google Takeout exports every product every 2 months to Google Drive (split `takeout-…-001.zip`, `-002.zip`, …).

## The app imports it (no PC needed)

nowfrog reads the newest export from Google Drive by itself, through the Photos Google Drive connection
(Settings › Photos, `drive.readonly`, tokens in the Keychain: no other consent and no Google sign-in on the Worker).
At most once a day, when the app comes to the foreground and from the background refresh, it:

1. lists only `name contains 'takeout-' and mimeType = 'application/zip' and 'me' in owners` files, newest first,
   drops any Drive does not mark `ownedByMe` (a zip someone shares with Andrea is never imported) and any whose
   export stamp is in the future, and takes the newest export (parts grouped by the timestamp in their name) it has
   not imported yet. It does not restrict the search to one folder: Takeout's delivery folder can be moved or renamed;
2. reads, with HTTP `Range` requests on `files/{id}?alt=media`, only the End of Central Directory record (ZIP64 too),
   the central directory, the local header and the compressed bytes of the YouTube watch-history member
   (`Takeout/YouTube e YouTube Music/cronologia/cronologia visualizzazioni.json|html`, or the English
   `Takeout/YouTube and YouTube Music/history/watch-history.json|html`): the multi-GB zip is never downloaded;
3. inflates it as a stream (Apple's raw deflate, `compression_stream`), stopping the moment the output would pass the
   size the zip's central directory declares or 200 MB (every range read has the same cap), checks the CRC, and
   parses it in NowfrogCore (`YouTubeTakeout`) with the rules below;
4. POSTs only the views after the last one it sent to `POST /youtube/history` (the app token; the Worker dedupes
   anyway), then calls `POST /youtube/fill` until the durations are looked up.

Its state is `Library/Application Support/nowfrog/youtube-takeout-import.json` (Drive ids of the zips read, the
newest watched-at second sent, the last import's time and new views): never a title, a video id or a file name.
Today shows "Importing YouTube history… 2/3 files" while it runs, then **"New YouTube data imported · 412 views ·
Time Spent updated"** once (tap: Time Spent; ✕: seen), and after 70 days without a new export **"No new YouTube
export yet: check that Google Takeout's 2-month export is still on"** (✕ hides it until the next import). Nothing of
it goes to widgets or Spotlight. The phone reads back only daily totals (`GET /youtube/daily?tz=…`, kept in
`Documents/Profile/youtube-watch-time.json`).

**Parsing rules** (the app and the script): keep video id + watched-at second (+ a flag for `/shorts/` links); skip
ads ("From Google Ads" / "Da Google Ads"), removed videos (no link), YouTube Music and anything that is not a video
(channels, posts). The durations come from the YouTube Data API on the Worker (`videos.list`, 50 ids a call, each
video once; the Worker needs `YOUTUBE_API_KEY`, the Presence key).

**Estimate rule**: each view counts the video's full duration, capped at 60 minutes per view (livestreams); a view is
a Short when the link was `/shorts/` or the video lasts 60 seconds or less. Unknown durations count 0.

## Manual fallback: the PC script

`youtube_takeout.py` does the same from the PC, reading the zips in Google Drive for Desktop's local folder
(`G:\Il mio Drive`) straight from the archive (nothing extracted, changed or deleted), for when the app cannot
(Drive not connected in the app, a huge export, testing). Run it by hand; it does not need to be scheduled, since the
app imports by itself. If an old Windows task "nowfrog YouTube Takeout" still exists, it can go:
`schtasks /Delete /TN "nowfrog YouTube Takeout"`. Both the app and the script may send the same export: the Worker
dedupes on (video, second).

### Setup (once)

1. Python ≥ 3.11 (no packages needed).
2. `%LOCALAPPDATA%\nowfrog-youtube\config.toml` (never in the repo):

   ```toml
   # where Takeout saves the exports; unset = searched under drive_root
   # ("*Backups*/Google Takeout*", "Google Takeout*" or "Takeout")
   takeout_dir = "G:/Il mio Drive/5 - Backups/Google Takeout"
   drive_root = "G:/Il mio Drive"
   # the nowfrog server credentials file: the password is read from its indented line after "Password"
   credentials = "G:/…/CREDENTIALS - nowfrog server.md"
   # url = "https://…"   # unset = "nowfrog" in App/Config/services.json
   ```

   Or set `NOWFROG_PASSWORD` / `NOWFROG_URL` in the environment. The login token is cached in
   `%LOCALAPPDATA%\nowfrog-youtube\token.json` (90 days); password and token are never printed.
3. The Worker needs `YOUTUBE_API_KEY` (the Presence key): `cd worker && npx wrangler secret put YOUTUBE_API_KEY`.
   Without it the views are stored and the durations wait ("durations still to look up").

### Run

- Double-click `scripts\youtube-takeout.cmd`, or `python -I -X utf8 scripts/youtube_takeout.py`.
- `--dry-run`: read and count, send and remember nothing. `--takeout-dir PATH`: another folder for this run.
  `--resend`: send every view again (the Worker dedupes, so it is harmless). `--no-pause`: `youtube-takeout.cmd` does not
  wait for a key at the end (must be its first argument).
- Every run rewrites `%LOCALAPPDATA%\nowfrog-youtube\last-run.log` with what it printed (start, zips read, views sent,
  durations left, errors, exit code); never the password or the token.
- Exit codes (the `.cmd` passes them on): **0** done, nothing new, or skipped because nfphotos is running; **1** error (no password, Worker unreachable, login refused, unexpected
  failure; the log says which); **2** wrong arguments.
- It is idempotent: zips already read (name, size, date in `state.json`) are skipped, views already sent
  (`sent.txt`) are not sent again, and an interrupted duration lookup goes on at the next run.
- If the photo pipeline (`nfphotos`) is running, it does nothing, logs one line and exits 0: run it again later.

## Tests

- Script: `python -I -X utf8 scripts/tests/test_youtube_takeout.py -v` (synthetic fixtures in
  `scripts/tests/fixtures/youtube-takeout/`, fake ids only; also the unattended `main`: log, exit codes, nfphotos).
- App logic: `bash scripts/core-test.sh --filter "YouTube|ZipRangeReader"` (the parser ported from the script's
  tests, the range reader on synthetic ZIP and ZIP64 archives, the importer against a fake Drive and Worker, and
  when Today shows which row).
- Worker: `cd worker && npx vitest run test/youtube.test.ts` (history, durations, daily totals).
