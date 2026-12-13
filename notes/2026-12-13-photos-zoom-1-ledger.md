# Photos zoom 1 — ledger (2026-12-13)

Branch `photos-zoom-1`. Follows `2026-12-13-photos-ui-4-ledger.md`. The owner asked for two changes. Nothing here was
measured on a phone (no Mac or device), so each entry gives the reasoning.

## 1. The Library zooms by pinching; Years | Months | All is gone

- **The ladder** (`PhotoZoom` in NowfrogCore, tested in `PhotoZoomTests`): All 3 → 5 → 7 → 9 columns → Months →
  Years. Pinching out moves one level farther per pinch and pinching in moves back. A released pinch moves once it has
  scaled 10 % either way, as column steps already did. Collection grids (album, person, place…) still stop at 9
  columns. With the No Date filter there are no Months, so the Library grid also stops at 9.
- **Column steps are unchanged**: the cells scale under the fingers, then one animated relayout keeps the photo under
  the fingers where it is. At 9 columns the Library grid keeps following the fingers outward, up to a scale of 1/1.3
  before it resists, because Months is next.
- **Changing level**: All, Months and Years are three UIKit pages in one container (`PhotoLibraryZoom.swift`), and all
  three stay alive. A change of level never rebuilds or re-scrolls a page. It crossfades the two pages while both
  scale about the pinch point. Zooming out, the old page shrinks away and the new one shrinks into place. Zooming in,
  both grow. The old page starts from wherever the pinch left it, with no jump at release. With Reduce Motion it is
  a plain crossfade.
- **Anchoring**: before the new level shows, it is scrolled so the same content is under the fingers:
  - All → Months: the card of the month of the photo under the fingers. The point sits at the same fraction of the
    card as it did of the month's rows in the grid.
  - Months → Years: the year's card, at the fraction the point had in that year's block (from its title to its last
    month).
  - Years → Months: the year's block, at the fraction the point had in the card.
  - Months → All: the grid at 9 columns, with the month's rows where the card was.
  - The math is `PhotoZoom.fraction`, `anchoredOffset` (clamped to the scrollable range) and `gridBlock`, and the
    card frames come from `PhotoCardStack`.
- **Months and Years are UIKit now** (`PhotoCardsController`). Their cards are still the SwiftUI `PhotoKeyCard`, in
  reused cells (`UIHostingConfiguration`). The stack of year titles and cards has fixed heights, so any month's or
  year's frame is known before it is drawn. This made exact anchoring possible, which `ScrollPosition` could not give.
  Only the page on screen has cells. A hidden Years page would otherwise fetch its key photos' originals from Drive.
- **Taps** work as before: a year opens Months with its title at the top, and a month (or a year title in Months)
  opens All with the month's first row at the top. Both use the same zoom-in crossfade about the tapped card.
- **Kept**: Library | Collections. Reselecting Library scrolls the page on screen to the newest photos (grid, Months
  or Years). The level is still persisted in `photos.zoom` and the column count in `photos.columns`. Select is still
  only in All. A change of level ticks a selection haptic, as a column change does.
- **VoiceOver** cannot pinch. Library grid cells get a "Show Months" action and Months cards a "Show Years" action.
  Tapping a card goes in.

## 2. Place screen opened with the grid too low under the map

- **Root cause.** This is inferred from the code; it could not be reproduced without a device.
  - The grid set its scroll position once, in its first `viewDidLayoutSubviews`. After that, only two events moved
    it: an inset change and a data reload. Each first tested "was at top / at bottom" against the previous geometry.
  - Two other changes were never handled:
    - the grid view's own size changing after the first pass (a push lays the destination out before its final
      frame);
    - the SwiftUI header (map, person) changing its height after it was first measured. Its height was only measured
      again when SwiftUI happened to call `update`.
  - Nothing re-anchored or clamped the offset after those changes. A place with more photos than one screen therefore
    stayed where the first pass put it: near the top with the map showing, or past the top with a gap. It should have
    been at its newest photos.
  - With fewer photos than a screen, top and bottom are the same offset, so the bug did not show.
  - A pinch fixed it because its path calls `setColumns`, and the SwiftUI round trip re-measures the header. The new
    layout's `targetContentOffset` also clamps the offset into range.
- **Fix** (`PhotoGridController`):
  - The grid holds an edge (`Hold`): bottom for bottom-anchored grids, top for the others.
  - Every geometry change calls `settle()`: a change of view size, insets, header height or data. `settle()` goes
    back to the held edge, or only clamps the offset if the user has scrolled away.
  - Scrolling, a jump, a pinch or the viewer's scroll-into-view sets the hold from where the offset ends.
  - The header's hosting controller reports size changes of its content (`sizingOptions = .preferredContentSize`), and
    the grid measures it again then.
- **Same pattern, other screens**:
  - The person screen has the same kind of header (face, name) and gets the same fix.
  - Album, category, camera, favorites, videos and search grids have no header. They had the first-pass issue for the
    view's size, and the same `settle()` covers them.
  - The Library grid uses the same code.
