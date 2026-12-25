# YouTube watch history from Google Takeout

Feeds Life Clock › Time Spent › **YouTube & Shorts (estimate)**.

Google Takeout exports every product every 2 months to Google Drive (split `takeout-…-001.zip`, `-002.zip`, …).
`youtube_takeout.py` reads **only** the YouTube watch-history member of each new zip
(`Takeout/YouTube e YouTube Music/cronologia/cronologia visualizzazioni.json|html`, or the English
`Takeout/YouTube and YouTube Music/history/watch-history.json|html`), straight from the archive: nothing is
extracted, changed or deleted. It keeps video id + watched-at second (+ a flag for `/shorts/` links), skips ads
("From Google Ads" / "Da Google Ads"), removed videos and YouTube Music, and sends only the views not sent before
to the Worker (`POST /youtube/history`, the app's bearer token). Then it asks the Worker to look up the durations
(`POST /youtube/fill`, YouTube Data API `videos.list`, 50 ids a call, each video once) until none is left.

The phone reads only daily totals (`GET /youtube/daily?tz=…`) and keeps them in
`Documents/Profile/youtube-watch-time.json`.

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
  `--resend`: send every view again (the Worker dedupes, so it is harmless).
- It is idempotent: zips already read (name, size, date in `state.json`) are skipped, views already sent
  (`sent.txt`) are not sent again, and an interrupted duration lookup goes on at the next run.
- If the photo pipeline (`nfphotos`) is running, it does nothing and says so.

## Schedule (optional)

None of the PC scripts runs on a scheduler today; to run this one every Sunday at 10:00:

```bat
schtasks /Create /TN "nowfrog YouTube Takeout" /SC WEEKLY /D SUN /ST 10:00 ^
  /TR "\"C:\Users\nowfrog\dev\nowfrog\scripts\youtube-takeout.cmd\" --no-pause"
```

Remove it with `schtasks /Delete /TN "nowfrog YouTube Takeout"`.

## Tests

`python -I -X utf8 scripts/tests/test_youtube_takeout.py -v` (synthetic fixtures in
`scripts/tests/fixtures/youtube-takeout/`, fake ids only).
