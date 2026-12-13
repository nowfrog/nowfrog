# Photos UI 2 — ledger (2026-12-13)

Branch `photos-ui-2`. Library › Photos redesigned after Apple Photos on iOS 26. Rulings taken without asking:

1. **Library / Collections / Search as Photos 26 does it**: a floating glass bar at the bottom with a Library | Collections
   pill and a search circle (the search field replaces the pill, in the bar, never `.searchable` in the nav bar). The
   brief allowed "scroll past the library" or "a clear collections area": the separate Collections page is iOS 26's own
   layout and avoids a bottom-anchored grid fighting a section below it.
2. **The app's tab bar is hidden inside Photos when Photos is pushed** (Library tab → Photos), so the two bottom bars
   never stack; when Photos is itself a tab root the app bar stays and Photos' bar floats above it.
3. **Manifest extras (`tags`, `colors`, `flags`, `categories`) are decoded in the app** (`PhotoManifestExtras.swift`),
   not in NowfrogCore's `PhotoManifest.swift`, so the photos-index-2 branch that owns the model/search merges with zero
   conflicts. Every field is optional; without `categories` the app derives them from the photos' tags/colors/flags.
4. **Category membership** = photos whose tags, colors or flags contain the category text (case-insensitive). Group
   `places` is shown as "Scenes" (the map is already "Places"). Category names are shown as published (Italian), first
   letter capitalised; chrome stays English.
5. **Recently Added**: the manifest has no "added" date, so the phone remembers when it first saw each photo
   (`Application Support/nowfrog/photos-seen.json`); the first sync is the baseline. Until something new arrives the
   row shows the newest captures.
6. **Order**: every chronological grid runs oldest → newest with the scroll starting at the bottom (newest), like
   Photos; undated files sit at the very top of All (and in No Date). Search results stay by relevance, top-anchored.
7. **Column steps** 3 / 5 / 7 / 9, default 5, pinch to change (the grid scales live under the fingers, then reflows
   with a spring and keeps the photo under the pinch in view).
8. **Years cards** upgrade their key photo to the Drive original when Drive is connected (few cards); Months cards
   stay on thumbnails (hundreds of cards, data cost).
9. **Key photo** of a year/month: favorite > titled > with faces > photo over video, ties → the middle of the period.
10. **Viewer** uses the system zoom transition (`navigationTransition(.zoom)` + `matchedTransitionSource`), which also
    gives pull-down / pinch-in to dismiss; background always black. Swipe up opens Info. "Delete" does not apply
    (archive is read-only in the app) → its place is the More menu.
11. **Drag to select** starts with a sideways drag in Select mode (vertical drags still scroll), like Photos; no
    auto-scroll at the screen edges yet.
12. Combinable filter chips (type, year, place, people, album, camera, favorites, no date) kept on the Search page;
    the Library has the quick filter menu (All Items / Favorites / Photos / Videos / No Date) in the toolbar.
