# 2026-12-13 — photos-speed-1 ledger

Goal: opening a photo in Library › Photos is instant, and the pull-down closes the viewer from the first frame.
Originals still come only from Google Drive; nothing new goes to the Worker or R2.

## 1. Originals downloaded ahead (Wi‑Fi only)

- `PhotoOriginalsPrefetch` (app) downloads originals from Drive to the phone's disk cache in the background.
  - It runs only when `NWPathMonitor` reports a satisfied, non-expensive, unconstrained path, and not in Low Power Mode.
  - It uses its own `URLSession`: no cellular, no expensive or constrained networks, `.background` service class.
  - Two downloads at a time at utility priority. Each download is a cancellable task.
- Order and limits live in `OriginalsPrefetchQueue` (Core, pure, tested):
  1. The photos the grid shows (`PhotoOriginals.focus`, the one-line hook in `PhotoCollectionGrid.warmAround`: the
     visible rows plus the next screen).
  2. Then the whole library, newest first. Videos are skipped.
  - A download starts only if cached + running + one more (the average real size so far) fits under the cap.
  - `LRUDiskCache.adopt(onlyIfFits:)` refuses a file that would still pass the cap and deletes it. Nothing is ever
    evicted to make room for a prefetch.
  - Unlimited mode stops while the phone has less than 2 GB free.
  - Prefetched files are back-dated to their capture date, so the LRU drops them before anything that was opened.
- When the person waits for an original (the viewer, its neighbours, a video, share), running prefetch downloads
  are cancelled and queued again. Nothing new starts until the wait is over.
- Settings › Photos:
  - New option "Keep Entire Library on This iPhone" (no cap; the whole library downloads on Wi‑Fi).
  - Cap choices are now 250 MB – 20 GB.
  - The originals size refreshes every 3 s.
  - A "Download" row shows the state: to go / waiting for Wi‑Fi / paused / space full / all on this iPhone.
- `LRUDiskCache` keeps a running total after listing the folder once. Before, every store listed the whole folder,
  which does not scale to a full library. The folder is listed again only when the cache is over the cap.
- Originals now download with a download task straight to a file, which then moves into the cache. Before, the bytes
  were streamed through `URLSessionTransport`'s byte-by-byte `maxBytes` loop and held in memory.
- The viewer decodes the original straight from the cached file (`CGImageSourceCreateWithURL`) off the main thread,
  then calls `preparingForDisplay()`, so putting it on screen costs the main thread nothing.

## 2. Drive ids in bulk

- `GoogleDriveClient.indexLibrary()` lists the library folder, then every folder in it. Each listing is a paginated
  `files.list` (`'<folder>' in parents and trashed = false`, `fields=nextPageToken,files(id,name,mimeType)`,
  `pageSize=1000`).
  - It replaces the persisted id map, so stale ids go.
  - Names that appear twice in a folder are left out of the map and resolved one by one, as before.
- It runs when Drive connects, when the library folder is found again, and at launch when the last run is older
  than 6 h. The prefetch starts after it.
- A lookup miss (a new photo) lists that photo's folder again, at most once a minute per folder. Otherwise the old
  per-name lookup runs.
- 404 → invalidate → retry is unchanged.
- `resolveForTrash` is untouched: it still resolves fresh by name, with all its checks.

## 3. Viewer opening

- The tap in the grid starts the original right away (`PhotoOriginals.warmUp`). The page's load joins it: there is
  one in-flight download per photo, shared by the viewer, its neighbours and the prefetch.
- The tapped page, and pages reached by swiping, load the original with no 250 ms wait. Only pages reached through
  the thumbnail strip keep the wait.
- Neighbours ±2 are preloaded, nearest first (before: ±1). The decoded-originals cache holds 6 images / 200 MB.

## 4. Pull-down dismiss: cause and fix

- **Cause.** The viewer was a `.fullScreen` modal with UIKit's zoom transition (`preferredTransition = .zoom`).
  - The pull-down was that transition's interactive dismissal.
  - The interactive dismissal can only start once UIKit has finished the modal presentation.
  - The presentation could not finish until the zoom spring settled.
  - The spring started only after the viewer's first SwiftUI layout. The work of opening (hosting the viewer, the
    glass bars, the strip, the first page) delayed it further.
  - Result: for 1–2 s the drag was simply refused.
  - `interactiveDismissShouldBegin` was never the gate: it returned true. The previous fix (photos-ui-4) assumed
    the transition was interruptible.
  - Inferred from the code and UIKit's behaviour; not measured on the device.
- **Fix.** `PhotoViewerController` (new, `PhotoViewerTransition.swift`).
  - The viewer is presented `overFullScreen` and **not animated**, so it is on screen and takes touches at once.
  - The zoom is the controller's own. A snapshot of the photo flies from the grid cell (hidden meanwhile) to the
    photo's aspect-fit rectangle over a fading black backdrop: 0.36 s, interruptible.
  - The pull-down is a plain pan on the controller's view, recognised alongside the pager. It begins on a downward,
    mostly vertical drag over the photo, unless the photo is zoomed in or Info is up.
    - It can grab the photo even mid-zoom.
    - The photo follows the finger and shrinks, and the grid shows through.
    - On release (fast enough, or past 90 pt) it springs into its cell with the finger's speed, then dismisses
      without animation. Otherwise it springs back.
  - Pinch-in below 75 % of the fitted size closes the same way.
  - The Back button and routes out of Info close the same way (they wait for Info to close first).
  - The SwiftUI path (`PhotoViewerHost`, used by grids inside SwiftUI scroll views such as Search) still uses
    SwiftUI's zoom transition.

## Tests

- Core: `GoogleDriveIndexTests` covers pagination, the persisted map, zero lookups after the index, the
  folder-refresh-on-miss throttle and stale ids.
- Core: `OriginalsPrefetchTests` covers ordering, focus, concurrency, cap without eviction, the estimate, free space,
  requeue, and the disk cache's total, `onlyIfFits` and back-dated eviction.
