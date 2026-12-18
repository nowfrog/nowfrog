# photos-swipe-1 — ledger (2026-12-18)

Two requests from the owner. No Mac, simulator or phone here: layout and gestures are reasoned from the code, only
compiled by CI; the "to check" list is at the end.

## 1. Photos: no Library | Collections pill, a swipe between the pages

- The pill is gone (and `PhotoSegmentedControl.swift`, used only there). Library is the first page, Collections the one
  to its right. The title names the page; nothing else was added.
- **`PhotosPager.swift`**: a horizontal paging `ScrollView` with the two pages at fixed full-screen frames. A real
  scroll view rather than a custom pan, so nested scrolling (vertical grid, carousels first and then the page at their
  edge), cancelled taps and the physics are the system's.
  - It ignores the safe area, so each page gets the bars' insets: the grid already took explicit insets; Collections
    uses clear `safeAreaBar`s of the same heights (content clears the bars, soft edge kept).
  - The page only changes state when it crosses the middle (`onScrollGeometryChange` on `PhotosPage.at`), never per
    frame, so the grid is moved, not updated. Both pages stay alive with their scroll position.
  - Lazy: Collections is built when the first swipe starts, its live map when the page first comes to rest.
  - Selecting: the pager's scrolling is off; the sideways drag selects as before.
- **UIKit tuning** (`PhotoLibraryController.tunePager`): one finger only (two are the pinch), `scrollsToTop` off, and
  iOS 26's swipe back from anywhere in the content waits for the pager. So a swipe right in the middle of the Library
  no longer leaves Photos; the left screen edge and the back button still do.
- Opening Search and coming back returns to the page it was opened from (scroll position is not kept across Search, as
  before).
- The active-filter chip stays at the bottom, on the Library only; its space is kept on both pages so turning the page
  never changes the grid's insets. With no filter there is no bottom bar at all.
- Accessibility: "Show Collections" action on the grid's cells and the Months/Years cards, "Show Library" on the
  Collections headings, and the same item in the More menu only while VoiceOver or Switch Control is on.
- Nothing outside `PhotosView` ever selected Collections (the old tab was private state; no deep link, App Intent or
  route touches it), so there was no route to move.
- Lost with the pill: tapping Library again to jump to the newest photos, and Collections again to go to the top (the
  status bar tap still goes to the top).
- Core: `PhotosPage`, `PhotosPagerState` (`Photos/PhotosPager.swift`), `PhotosPagerTests`, written first.

## 2. Search: gap between the field and the chips when the keyboard opens

- **Cause** (from the code, not measured): the field belonged to the navigation bar (`.searchable`), the chips to the
  page, as the first row of the List. Starting the search collapses the title and shortens the bar. The list fits on
  screen and does not bounce (`basedOnSize`), so it kept the scroll offset of the taller bar, and the chips stayed put.
- **Fix** (`SearchView.swift`): title, field and chips are one `safeAreaBar` view. Starting the search collapses the
  title and the other two move up in one SwiftUI layout and animation. The field is the app's own `ContentSearchBar`,
  as on every other page.
- Earlier fixes kept: the field is pinned, so always visible; with no text there is no list at all, so nothing scrolls,
  bounces or slides over the title. The list is built only once the search is active and the bar's height is settled.
- Differences: the chips stay pinned under the field while results scroll (they used to scroll away with them), and
  the row with the profile button stays visible during a search (the system field hid it).

## To check on the device
- Photos: swipe both ways; vertical scroll, pinch to Months/Years; drag selection; carousels in Collections; edge swipe
  back; opening and closing a photo; the bars' soft edges on both pages; tab bar minimizing on scroll.
- Search: open the tab, Cancel, tap the field: field and chips move together; type, scroll results, open one and back.

## CI
- Run 50353662118 (xcode-27) on 443a7c0cd3dbb9741d86fe375159ca209dd89321: success. main had not moved (e8692fe); pushed to main.
