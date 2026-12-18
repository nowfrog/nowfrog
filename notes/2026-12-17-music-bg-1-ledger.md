# music-bg-1 ledger (2026-12-17)

**Reverted on 2026-12-18 (cpu-1).** The cause below was a guess and it was wrong: the phone's own reports say iOS killed
nowfrog for CPU (`cpu_resource_fatal`, over 80% for 60 s in the background), not for memory. The CPU was the automatic
backup hashing the whole Documents folder. See notes/2026-12-18-cpu-1-ledger.md.

Andrea's report: Music stops a few minutes after nowfrog leaves the foreground (phone locked or unlocked, using
another app), and when nowfrog is opened again it starts from scratch. So iOS terminated the process in the background:
it was not paused or suspended.

## What was ruled out (by reading the code, no device)

- Audio session: only AudioEngine, WrappedPreviews and the recorders (Journal, Voice Memos through AudioHandoff) set the
  category; nothing deactivates the session while Music is in use (AudioHandoff deactivates only when Music was never
  opened). The video players (Photos, SmileAI, Saved, Journal) leave the session alone.
- Gaps between tracks: playback is one AVAudioEngine that keeps running (silence while loading or paused), so the app
  is never suspended between tracks. Tracks are downloaded whole and decoded to a memory-mapped PCM file (clean pages):
  no local proxy or resource loader that needs the app in front. Stream resolution is JavaScriptCore on its own thread
  with URLSession.shared, which runs in the background.
- Nothing pauses or stops the player on scenePhase / background (no sleep timer; SpectrumHub only stops the display
  link). Now Playing and remote commands are set normally.
- Background tasks (DownloadsStore, MusicService library backup, SavedModel): every expiration handler ends its task.
- Swift 6 executor checks: the audio-thread blocks (source node, spectrum tap, artwork handler) are formed outside the
  main actor.

## Cause (likely, not proven on a device)

Memory. A Now Playing app in the background is terminated when the app in front needs memory, largest footprint first,
and nowfrog kept everything it had decoded:

- Photos thumbnails NSCache: up to 320 MB; viewer originals: up to 200 MB (3000 px); Years key photos: unbounded.
- Music's artwork cache: 120 images with no byte limit, and every track played adds its 1200 px cover (~6 MB decoded),
  so the footprint grew with every track while listening (up to ~700 MB).
- Every other section's image cache (Books, Movies, TV, Games, ExploreIT, SmileAI, Shop, Wardrobe, playlist covers).
- The Photos originals prefetch kept downloading (2 at a time, up to 1 GB) in the background, since Music keeps
  the app running.

## Fix

- `App/Platform/MemoryTrim.swift`: on `didEnterBackground` and on a memory warning every registered image cache is
  emptied (they reload from disk or the network when a screen asks again). Installed in `NowfrogApp.init`; all NSCaches
  of the app register.
- Music artwork caches now have a byte budget (ArtworkImageCache 64 MB, playlist covers 32 MB) so a long listening
  session does not grow without bound.
- Photos originals prefetch pauses in the background (running downloads cancelled and retried when nowfrog is back in
  front).
- The YouTube JavaScriptCore context is garbage-collected on the same trim.

Not changed: the Photos search index (embeddings as Float, N x 512) stays in memory; if terminations continue, it is
the next thing to load lazily or keep memory-mapped.

## CI

- Run 50146445322 (xcode-27) on 27798b0: success. Main had not moved; pushed to main.
