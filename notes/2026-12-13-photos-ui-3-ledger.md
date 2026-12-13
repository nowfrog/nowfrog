# Photos UI 3 — ledger (2026-12-13)

Branch `photos-ui-3`. Follows `2026-12-13-photos-ui-2-ledger.md`. Rulings taken without asking:

1. **Viewer thumbnail strip** (Photos-style scrubber above the glass toolbar). Every slot is the same width in the
   layout, so strip offset ↔ photo is a plain division; the current photo is drawn wider at its own aspect and its
   neighbours are moved aside (offsets, not layout), so the content never shifts under the finger. Scrolling the strip
   (user phases only: tracking/interacting/decelerating) sets the viewer's page live with a light haptic per photo;
   a custom snap behaviour rests on a thumbnail; a tap jumps; swiping the photo re-centres the strip (animated).
   It lives in the chrome, so a single tap hides it with the bars. Thumbnails are the grid's own (packs); videos get a
   small video glyph. Pages scrubbed past wait 250 ms before asking Drive for the original (no download burst).
2. **All full-screen grids are a UICollectionView** (`PhotoCollectionGrid.swift`): the Library's All grid and every
   collection (album, person, place, country, category, camera, Recently Added, Favorites, Videos, No Date, "See All"
   search results). Why not SwiftUI LazyVGrid: with ~10k cells it re-diffs the whole ForEach on every state change,
   cannot reuse cells, cannot be pinched without relayout jumps, and has no edge auto-scroll; UIKit gives reuse,
   prefetching (`UICollectionViewDataSourcePrefetching`), an O(visible) arithmetic layout, animated layout
   transitions and the UIKit zoom transition. The Search page's inline results (≤ 600 at 4 columns inside a page with
   other sections) stay SwiftUI; its drag-to-select got the same edge auto-scroll.
3. **Layout**: custom `PhotoGridLayout` (square cells 1 pt apart, frames computed arithmetically, nothing cached per
   item). The header (person avatar/name, place map) is a hosted SwiftUI view living in the top content inset, so it
   scrolls with the photos but is not part of the layout: a pinch never moves or scales it (fixes the place screen
   that slid down to half height).
4. **Pinch** like Photos: during the gesture the layout only applies a scale about the pinch point to the cells
   (rubber band past the next column step and at 3/9); no relayout, no intermediate column counts. On release the
   new count (3/5/7/9; threshold ±10 %) is committed once with `setCollectionViewLayout(animated:)`: every cell
   animates from its current (scaled) frame to its new frame, and the new layout's `targetContentOffset` keeps the
   photo under the fingers at the same screen point. Cells keep their image during the change and upgrade to the
   new size bucket afterwards (never blank). Below the threshold the cells spring back.
5. **Drag to select** (UIKit grid and Search page): still starts with a sideways drag; near the top/bottom edge (90 pt
   zone inside the bars) a display link scrolls continuously at up to 1500 pt/s, proportional to the depth into the
   zone (full speed over a bar), and keeps extending the selection.
6. **Edge to edge**: the grid fills the screen and scrolls behind the status bar/title and the floating pills; the
   bars' heights are content insets (first/last rows scroll clear). Scroll edge effects are soft (UIKit:
   `top/bottomEdgeEffect` + `UIScrollEdgeElementContainerInteraction` regions under the bars; SwiftUI pages:
   `.scrollEdgeEffectStyle(.soft)`). The bottom chrome uses `.safeAreaBar` (iOS 26) instead of `.safeAreaInset`.
   The old SwiftUI grid's `.clipped()` (the "box") is gone.
7. **Viewer from a UIKit grid**: presented by UIKit with `preferredTransition = .zoom` from the cell (pull down to zoom
   back; the source cell is scrolled into view first). The viewer got an optional `close` closure for this path; the
   SwiftUI `fullScreenCover` host stays for the Search page.
8. **Thumbnails**: packs on disk are memory-mapped once (no file open per thumbnail); decoding runs off the main
   thread and off the actor (ImageIO, several at once), downsampled to the cell's pixel bucket (160/256/384/512 px);
   NSCache keyed by id+bucket with a cost limit (160 MB); concurrent requests for one image share one decode; cells
   cancel on reuse and prefetching warms the cache.
9. **Main thread**: the Library's order and Months/Years cards are rebuilt off the main thread (a newer rebuild
   supersedes an older one); `byID`, sections and facets too. Favorites are a `Set` (`isFavorite` was an array scan
   per cell and per photo in key-photo scoring). Collection screens compute their list when the route/data change,
   not on every render. Manifest/embeddings were already parsed in the `PhotoDataCache` actor.
10. **Map**: unchanged look; with more than 20 places, nearby pins merge on a ~7×5 grid per screen that follows the
    zoom (count badge = photos); tapping a merged pin zooms into it.
11. **Viewer**: neighbours' thumbnails (±3) and originals (±1, Drive connected) are fetched and decoded off the main
    thread once the viewer rests 300 ms on a photo; a small cache (6 originals) makes swipes land sharp.
12. **Measuring**: `os_signpost` intervals (subsystem `com.nowfrog.app`, category `Photos`): `thumb.decode`,
    `grid.cell`, `grid.pinch`, `library.rebuild` — visible in Instruments' Points of Interest. Not measured on device
    here (no Mac); expected: cell configuration is a cache lookup + a few property sets (well under 1 ms), decodes
    are off the main thread, so scrolling should hold 120 Hz; favorite toggles no longer stall the main thread on a
    large library.
13. **The app's tab bar is never hidden by Photos any more** (supersedes photos-ui-2 ruling 2). Hiding it with
    `.toolbar(.hidden, for: .tabBar)` on pushed Photos screens (and `isPresented`-dependent visibility on the Photos
    root) made the tab bar reappear during an interactive back swipe and, after a cancelled/completed pop back to
    Life › Library, stay hidden for good. Now no Photos view declares any tab-bar visibility, so there is no state to
    leak: an interactive back started then cancelled, a completed back, popping from a deep stack (viewer → place →
    back ×3) and switching tabs all leave the tab bar exactly as the parent screens declare it (visible). Photos'
    Library | Collections + search bar (and the selection bar) are `safeAreaBar`s, so they float above the app's tab
    bar, as they already did when Photos is itself a tab root; the grids' bottom inset includes both bars.
