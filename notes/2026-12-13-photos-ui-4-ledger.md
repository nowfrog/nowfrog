# Photos UI 4 — ledger (2026-12-13)

Branch `photos-ui-4`. Follows `2026-12-13-photos-ui-3-ledger.md` and `2026-12-13-photos-delete-1-ledger.md`. Owner tested
the build on device and listed five problems. Each change below says what changed and why. No device or Mac here, so
nothing was measured on a phone: the reasoning is in each entry, and `os_signpost` intervals (subsystem
`com.nowfrog.app`, category `Photos`) cover every path named below so Instruments can check it.

## 1. Library | Collections and Years | Months | All drag like iOS 26 controls

- New `PhotoSegmentedControl` (`PhotoSegmentedControl.swift`), used by both bars. It behaves like iOS 26's tab bar and
  `UISegmentedControl`: a tap selects. Press on the selection and drag: the thumb grows into a lens (scale 1.1 plus a
  sideways stretch that follows the drag speed, spring-animated) and follows the finger. Each segment it crosses
  highlights and ticks a selection haptic. On release the thumb springs onto the segment under it and the selection is
  committed once. Pressing off the thumb and dragging slides the lens under the finger first. A sideways flick anywhere
  on the control moves to the segment where the flick would come to rest. The glass is still
  `.regular.interactive()`, and the tabs pill keeps its `glassEffectID` morph with the search circle.
- Segments are equal width, as in `UISegmentedControl`: Years/Months/All 74 pt, Library/Collections 92 pt.
- Haptics now come from the control (crossings and taps). The view-level `.sensoryFeedback(trigger: tab/zoom)` was
  removed, because otherwise a drag would tick twice.
- Accessibility: each segment is a button with the selected trait and a default action.

## 2. Viewer: pull-down dismiss works from the first frame

The likely cause of the multi-second wait was the main thread being busy after opening. Both the pager and the
thumbnail strip were SwiftUI `LazyHStack`s over the whole list (thousands of items) and were scrolled to an
unrealised id with `scrollPosition`, so SwiftUI estimated, realised and corrected positions over many frames. The strip
also animated offsets on every item. On top of that, originals were read from the disk cache on the main actor. While
the main thread is busy, the zoom transition's interactive dismissal cannot start.

- **Pager → UIKit** (`PhotoPagerView`): a paging `UICollectionView` with an arithmetic layout. Page i sits at
  i × (width + 20 pt), with a black gap between photos as in Photos. Opening builds one cell at its exact offset.
  Pages are the SwiftUI `PhotoPage` in a `UIHostingConfiguration`, and only the pages on screen exist. A page that
  leaves the screen resets its zoom.
- **Strip → UIKit** (`PhotoStripView`): an arithmetic layout. Every slot is 30 pt, so offset ↔ index is a division.
  The current photo is drawn wider at its aspect and its neighbours move aside in the layout (animated invalidation),
  so the content never shifts under the finger. Snapping is done in `scrollViewWillEndDragging`. User scrolling scrubs
  the viewer with a light haptic per photo, a tap jumps, and swiping the photo re-centres the strip (animated).
  Thumbnails are the grid's small decodes, loaded at utility priority.
- **Dismiss is explicit**: the UIKit zoom transition now gets `ZoomOptions`:
  - `interactiveDismissShouldBegin` refuses only while the photo on screen is zoomed in. It never waits for the original
    or for any setup, and the transition can be interrupted during the opening animation.
  - `alignmentRectProvider` returns the photo's aspect-fit rectangle, so the zoom morphs the cell into the photo rather
    than the whole screen.
- The SwiftUI `simultaneousGesture(DragGesture)` for swipe-up-to-Info is gone. It is now a UIKit pan that recognises
  alongside everything and only begins on an upward drag, so it can never hold up the system's pull-down.
- **No main-thread I/O on open**: `PhotoOriginals.data(for:)` / `file(for:)` read, write and trim the disk cache in
  detached tasks (an original is megabytes). Decoding was already off the main thread. Neighbour preloading still waits
  300 ms after the viewer rests and only touches background work.
- **Instant first frame**: a page draws the decoded original if it is cached, else any thumbnail decode already in
  memory. Opening from a grid, that is the cell's own decode, upscaled. Before, only the full-size pack decode counted,
  which the grid never makes, so the page was black until a decode finished. The sharp pack thumbnail and then the
  original replace it.
- The decoded originals cache is now cost-limited (5 images / 180 MB; each is up to 3000 px).
- Signpost `viewer.open`: from the tap to the viewer's `viewDidAppear`.

## 3. Tap the selected tab again

- Library tapped while on Library scrolls to the newest photos with an animation: the All grid glides to the bottom
  (`setContentOffset(animated:)`), and Years/Months scroll to their bottom. Collections tapped while on Collections
  scrolls to the top. The control's `onReselect` bumps a token that the pages observe. Nothing happens in Select mode.

## 4. Pinch on a grid with a header (place map, person)

- **Cause**: on release, the new layout's `targetContentOffset` kept the photo under the fingers at its screen
  position. With bigger cells, that moved the offset down the content, which moved the header up.
- **Fix**: if the pinch starts with the header on screen (the grid's top edge is below the bar), the cells scale about
  the grid's top edge (the finger's x, y = 0) during the gesture. The committed layout keeps the content offset exactly
  (`PhotoGridLayout.keepOffset`, clamped), so the header does not move and only the columns change. With the header
  scrolled away, the old anchor-under-the-fingers behaviour applies.
- This holds for every grid with a header (place, person). Album, category and camera grids have none.

## 5. Performance pass

- **Manifest apply, no O(n) work on the main actor** (`PhotosModel.apply`):
  - The prune check, the deleted-photo hiding (`hiding`), `byID`, and the Library's order and Months/Years cards are
    built in one background pass and published together, so the Library can draw.
  - Then, in background passes, the Collections data: sections, facets, extras, categories, places, the Pinned covers,
    and the known-ids set. `PhotoManifestExtras(manifest:)` used to run on the main actor.
  - Then Recently Added, and the embedding rows (`vectors(hiding:)` used to copy megabytes on the main actor) plus the
    search index.
  - The order no longer waits for the index (an unfiltered order does not need it), and the extra rebuild at the end
    only runs for a filtered Library.
  - Signpost `photos.apply`.
- **First frame of Photos**: the model loads at launch, so after a push the grid draws from memory. After each
  manifest, the newest screenful is decoded at the size its cells will ask for (stored column count, screen width), so
  the first frame has images, not grey squares. Signpost `grid.open`: from `viewDidLoad` to the first layout with the
  initial scroll.
- **Thumbnail cache**: the NSCache cost limit is 1/16 of device memory, clamped to 160–320 MB (was 160 MB), and the
  count limit is 8000.
- **Far prefetch**: the grid warms ahead of the scroll on top of UIKit's own prefetch (about one screen). The next
  screen is decoded at the cells' size. Two more screens ahead and one behind are decoded at the small 160 px size, which
  a cell shows at once (upscaled) while its sharp decode runs: low-res placeholder, then sharp. Prefetching runs every
  3 rows or on a direction change, with 4 decodes at a time at utility priority. A newer run cancels what the older one
  has not started; decodes already running finish into the cache. Visible cells decode at `.userInitiated` and prefetch
  at `.utility` (it used to be one priority for everything).
- **Grid cells**:
  - SF Symbol images (heart, video, selection check) are cached by name and size. Building a symbol image per
    configured cell cost more than the rest of the cell.
  - `setNeedsLayout` only runs when a badge appears, disappears or changes size.
  - The visible month title ("March 2024") is read from the capture string, with no `Date` parsing or formatting for
    every row scrolled.
- **Body re-evaluation**:
  - `people` is a stored property, rebuilt only when clusters, names or merges change. It was a computed sort over all
    clusters on every read, and Collections, Search, the filter bar and Settings read it in their bodies.
  - The Pinned tiles' covers come from a per-manifest scan (`PhotoPinned`) and from the favorites set. Before, every
    Collections render filtered the library 3–4 times on the main actor (favorites through the search index, videos,
    no date).
  - The viewer's per-photo state changes now only update two UIKit views. The SwiftUI strip used to re-diff thousands of
    items.
- **Collection screens**: a person's, album's, place's (…) photos are gathered off the main thread
  (`indicesInBackground`) while the push animates. Before, they were gathered in `onChange` on the main actor.
- **Years/Months cards**:
  - A card shows any decode already in memory at once.
  - A Years card's sharp image (the original downsampled to 1400 px) is also written as a small JPEG to
    `Caches/nowfrog-photos/keys`. From the next launch it is read and decoded off the main thread, with no Drive and no
    full-size original decode.
  - Months cards stay on thumbnails.
- **Map**: with more than 30 pins, the interactive map only builds annotations for pins in or near the settled region
  (the region widened by half on every side). Each annotation is a hosted view with a thumbnail decode, and the rest of
  the world is built when scrolled to.
- Unchanged and already fine: the manifest is decoded in the `PhotoDataCache` actor, and thumbnail decodes run off the
  main thread and off the actor.

Not changed: the Search page's inline grid (SwiftUI, at most 600 photos) and its `fullScreenCover` viewer host. That
viewer uses the same new pager and strip, but SwiftUI's zoom transition has no `ZoomOptions`.
