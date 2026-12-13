# Photos video 1 — ledger (2026-12-13)

Branch `photos-video-1`. Owner requests (relayed by the coordinator): videos start playing while they download, and
find out why some videos show the crossed-out play button instead of playing. Originals stay on Google Drive; nothing
photo- or video-like goes to the Worker or R2.

## 1. The crossed-out play button

- The glyph is AVKit's: `VideoPlayer` shows it when its `AVPlayerItem` fails. The app draws no such icon.
- **Formats are not the cause.** Every video in the library was probed on the PC (`ffmpeg -i`, one at a time):
  191 videos, 162 `.mov` + 29 `.mp4`, all QuickTime/MPEG-4.

  | Video | Audio | Count |
  |---|---|---|
  | HEVC Main 10 (`hvc1`, 4:2:0 10-bit, iPhone HDR) | AAC | 121 |
  | HEVC Main 10 (`hvc1`) | APAC (iPhone spatial audio) | 1 |
  | HEVC Main (`hvc1`, 4:2:0 8-bit) | AAC | 9 |
  | HEVC Main (`hvc1`), 2560×1280 360° camera | none | 1 |
  | H.264 High (`avc1`, 4:2:0 8-bit), 1080p50 camera | LPCM s16le | 29 |
  | H.264 High / Baseline / Constrained Baseline (`avc1`, 4:2:0 8-bit) | AAC | 30 |

  All of them are formats AVFoundation plays on an iPhone. No AVI/MKV/WMV/3GP, no MPEG-4 Part 2/DivX/MJPEG, no
  10-bit or 4:2:2 H.264, no `hev1`, no AMR/ADPCM. The new classifier (`nfphotos/videocompat.py`) agrees: 191 "ok".
  File names stay private (not committed).
- **Cause found in the app (from the code; not reproduced on a device):** `PhotoOriginals.file(for:)` downloaded the
  whole video, then `LRUDiskCache.adopt` moved it into the originals cache and trimmed the cache to its cap. A video
  larger than the cap (default 1000 MB; choices from 250 MB) was the only file that could still be evicted, so the
  same `adopt` deleted it and the player got the path of a deleted file: crossed-out play button. The library has 4
  videos over 250 MB, 2 over 900 MB and 1 over 1 GB. Test: `testTheCacheEvictsAFileLargerThanItsCapRightAway`.
  - Also fixed on the way: a 401 during that download no longer means "not connected" at once (the token is
    refreshed once first).
- If the button still appears for another reason, the new panel shows AVFoundation's error code and the app logs
  domain/code (`com.nowfrog.app`, category `photos-video`), so the next report can tell causes apart.

## 2. Streaming

- `PhotoVideoStream` (app) is the `AVAssetResourceLoaderDelegate` of an `AVURLAsset` with a `nowfrog-drive://` URL.
  - Each loading request is served in order: bytes already on the phone are read from the partial file (1 MB at a
    time); gaps are fetched from Drive (`alt=media`, `Range: bytes=a-b`, the current token from
    `GoogleDriveClient.mediaRequest`), written into the partial file and handed to AVFoundation as they arrive.
  - Content information (UTI from the extension, length from `Content-Range`, byte ranges supported) is filled before
    the first bytes are handed over; an info-only request costs a 2-byte GET.
  - 401 → token refreshed once; 404 → path re-resolved once; other statuses fail the request (the player then shows
    the Drive error and the play button again, to retry). A 200 to a ranged GET (range ignored) is handled by skipping.
  - Data arrives through one shared `URLSession` delegate (`PhotoVideoChunks`) as chunks, not byte by byte. Leaving a
    fetch early cancels its data task.
  - Cancelled loading requests cancel their fetch. Leaving the page stops the stream and the player.
- `VideoPartialFile` (Core, tested): a sparse file `partial-<id>.<ext>` + `partial-<id>.<ext>.json` (Drive path,
  length, byte ranges held) in `Caches/…/video-parts/`. Another path or another length means another file: the bytes
  are dropped. Notes are written every 4 MB and when a request ends.
  - When every byte is there, the file moves into the originals cache as `<id>.<ext>` (so trim, share and the next
    play use it), unless it is larger than the cap: then it stays a complete partial and plays from there.
  - The three most recently played partial videos are kept. "Clear" in Settings removes them; the originals size
    includes them. An edit the PC applied to a video drops its partial too.
- Cached videos (cache, or a complete partial) play straight from the file. Prefetch still skips videos; the
  background download pauses while a video streams.
- `file(for:)` (trim editor, share, SmileAI) still downloads the whole file when it is not on the phone; one larger
  than the cap is kept as a complete partial instead of being evicted.
- Trim: the item gets `forwardPlaybackEndTime`/`reversePlaybackEndTime` and seeks to the start once ready, for the
  streamed and the cached player alike.

## 3. Format fallback

- Containers AVFoundation cannot open (`.avi .mkv .wmv .flv .mpg .webm .mts …`, `VideoFormat.support`) never start a
  download: the page shows "This video format can't be played on iPhone." with **Open in Google Drive**
  (`https://drive.google.com/file/d/<id>/view`, opens the Drive app when installed; Drive plays most formats). Trim
  says the same in a toast.
- A player that fails with a non-network error shows the same panel (plus the error code). A network or Drive error
  shows the error text and the play button again.

## 4. PC conversion (built, OFF)

- `nfphotos/videocompat.py`: `verdict(ext, ffmpeg -i text)` says whether the iPhone plays a file and which streams
  must change; `to_iphone_mp4` writes an MP4 (video copied when it plays already, `hev1` only re-tagged `hvc1`,
  else H.264 CRF 18 8-bit 4:2:0; audio copied when MP4 carries it, else AAC 192k), with the capture date
  (`creation_time` UTC + `com.apple.quicktime.creationdate` local) and ISO 6709 place, then verifies playability,
  duration (±0.5 s / 1 %), date and place; a failed check removes the MP4 and keeps the original.
- Ingest: with `convert_videos = true` in config.toml, a video the iPhone can't play is converted into a hidden temp
  MP4 in the root, filed like a HEIC → JPEG (`YYYY/<date>.mp4`), and the original is deleted only after the MP4 is
  filed (the journal covers an interrupted run). Off by default. Today it would convert **0** of the 191 videos.
- Not done: converting videos already in the library (none need it), and the containers ingest does not take at all
  (`.wmv .flv .mpg …` are not in `VIDEO_EXTS`, so dropped files of those types are left in the root).

## Tests

- Core `VideoStreamingTests` (20): byte ranges (merge, contiguous, next start, missing, JSON), Content-Range parse and
  Range header, container support / UTI / cache key, Drive web link, partial file (out-of-order writes, refusing
  missing bytes, reopening, reset on new path or length, promotion into the cache, too large for the cap, adopt a
  whole download, prune, discard, size), and the cache evicting a file larger than its cap.
- Python `tests/test_videocompat.py` (21): verdicts for the library's real formats and for AVI MJPEG, Xvid, WMV, 3GP
  H.263/AMR, H.264 4:2:2 10-bit, `hev1`, ADPCM, MKV; MJPEG+LPCM → H.264/AAC with date and place; `hev1` re-tag with an
  identical video stream; failed verification leaves nothing; ingest off by default / on / dry run.

## CI

- `ios-build.yml` (xcode-27): run 49160998727 failed (explicit `self` needed in the stream's info closure; fixed),
  49161898319 green on 7e2ef54 (with origin/main merged). Main then moved (photos-fix-5, viewer edits): merged
  cleanly, CI run again before pushing to main (see the coordinator report for the final run id).
- Local: Core `VideoStreamingTests` 20 pass (Windows toolchain); Python fast suite 354 passed (`-m "not ml"`).
