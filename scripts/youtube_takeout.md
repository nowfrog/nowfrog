# YouTube watch history from Google Takeout

Feeds Life Clock › Time Spent › **YouTube & Shorts (estimate)**.

Google Takeout exports every product every 2 months to Google Drive (split `takeout-…-001.zip`, `-002.zip`, …).
The PC sees them through Google Drive for Desktop's local folder (`G:\Il mio Drive`), the same way the photo pipeline
reads Photos: no Google sign-in on the Worker or the phone. A Windows scheduled task ("nowfrog YouTube Takeout") runs
`youtube-takeout.cmd --no-pause`, so new exports arrive by themselves. `youtube_takeout.py` reads **only** the
YouTube watch-history member of each new zip (`Takeout/YouTube e YouTube Music/cronologia/cronologia visualizzazioni.json|html`, or the English
`Takeout/YouTube and YouTube Music/history/watch-history.json|html`), straight from the archive: nothing is
extracted, changed or deleted. It keeps video id + watched-at second (+ a flag for `/shorts/` links), skips ads
("From Google Ads" / "Da Google Ads"), removed videos and YouTube Music, and sends only the views not sent before
to the Worker (`POST /youtube/history`, the app's bearer token). Then it asks the Worker to look up the durations
(`POST /youtube/fill`, YouTube Data API `videos.list`, 50 ids a call, each video once) until none is left.

Every POST of one run carries the same `run` id, and the Worker keeps a record of the last run that brought new views
(`youtube/v1/import.json`: when, how many). The phone reads only:

- the daily totals (`GET /youtube/daily?tz=…`), kept in `Documents/Profile/youtube-watch-time.json`;
- the import record (`GET /youtube/import-status` → `lastImportAt`, `newViews`, `imports`, `views`, `pending`,
  `historyUpdatedAt`; counts and times only), cached in Application Support. Today shows
  **"New YouTube data imported · 412 views · Time Spent updated"** once per import (tap: Time Spent; ✕: seen), and
  when no import arrived for more than 70 days, **"No new YouTube export yet: check that Google Takeout's 2-month
  export is still on"** (✕ hides it until the next import). Nothing of it goes to widgets or Spotlight.

**Estimate rule**: each view counts the video's full duration, capped at 60 minutes per view (livestreams); a view is
a Short when the link was `/shorts/` or the video lasts 60 seconds or less. Unknown durations count 0.

## Setup (once)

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

## Run

- Double-click `scripts\youtube-takeout.cmd`, or `python -I -X utf8 scripts/youtube_takeout.py`.
- `--dry-run`: read and count, send and remember nothing. `--takeout-dir PATH`: another folder for this run.
  `--resend`: send every view again (the Worker dedupes, so it is harmless). `--no-pause`: unattended (the scheduled
  task): `youtube-takeout.cmd` does not wait for a key at the end (must be the first argument of the `.cmd`).
- Every run rewrites `%LOCALAPPDATA%\nowfrog-youtube\last-run.log` with what it printed (start, zips read, views sent,
  durations left, errors, exit code); never the password or the token.
- Exit codes (the `.cmd` passes them on, so Task Scheduler's "Last Run Result" shows them): **0** done, nothing new,
  or skipped because nfphotos is running; **1** error (no password, Worker unreachable, login refused, unexpected
  failure; the log says which, and the next run tries again); **2** wrong arguments.
- It is idempotent: zips already read (name, size, date in `state.json`) are skipped, views already sent
  (`sent.txt`) are not sent again, and an interrupted duration lookup goes on at the next run.
- If the photo pipeline (`nfphotos`) is running, it does nothing, logs one line and exits 0: the next scheduled run
  picks the export up.

## Schedule

The task "nowfrog YouTube Takeout" is already set up on the PC. To create it again (every Sunday at 10:00; the PC
must be on and Google Drive for Desktop signed in):

```bat
schtasks /Create /TN "nowfrog YouTube Takeout" /SC WEEKLY /D SUN /ST 10:00 ^
  /TR "\"C:\Users\nowfrog\dev\nowfrog\scripts\youtube-takeout.cmd\" --no-pause"
```

Check it with `schtasks /Query /TN "nowfrog YouTube Takeout" /V /FO LIST` (Last Run Result = the exit code) and
`last-run.log`; remove it with `schtasks /Delete /TN "nowfrog YouTube Takeout"`.

## Tests

- Script: `python -I -X utf8 scripts/tests/test_youtube_takeout.py -v` (synthetic fixtures in
  `scripts/tests/fixtures/youtube-takeout/`, fake ids only; also the unattended `main`: log, exit codes, nfphotos).
- Worker: `cd worker && npx vitest run test/youtube.test.ts` (history, durations, daily totals, import status).
- App logic: `bash scripts/core-test.sh --filter YouTube` (`YouTubeImportCard`: when Today shows which row).
