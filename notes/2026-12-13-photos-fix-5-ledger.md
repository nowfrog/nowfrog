# Photos fix 5 — ledger (2026-12-13)

Branch `photos-fix-5`. Follows `2026-12-13-photos-edit-1-ledger.md`. The owner tested on a device and reported three
bugs; a fourth change (Search moves to the top) was added on their request. No Mac or device here: causes are worked
out from the code; nothing was measured on a phone. Video playback code (the viewer's player, `PhotoOriginals` file
loading) was not touched (another branch works on it).

## 1. Markup: the PencilKit tool picker covered the editor's controls

- **Root cause** (`PhotoMarkupCanvas.reportObscured`): the editor already lifted its controls by the height the picker
  reported, but it measured with `picker.frameObscured(in: canvas)`. That is the part of the *canvas's* bounds the
  picker covers, and the canvas is only the photo's rectangle, above the controls. The docked picker sits over the
  controls and tabs, below the photo, so it reported nothing and the controls stayed under it. Had it overlapped the
  photo, lifting the controls would have moved the canvas off the picker, the next report would have been 0 again,
  and the controls would have dropped back. The `- 30` fudge for the safe area was also wrong on some phones.
- **Fix**: measure against the window (`frameObscured(in: window)`, which gives the picker's whole frame), only while
  the picker is visible, minus the window's bottom safe-area inset (the editor's layout already sits inside it).
  Reported only when it changes, and once more 0.4 s after the picker is shown (it docks with an animation). The
  editor pads its whole bottom stack (Markup controls and the Adjust | Filters | Crop | Markup tabs) by exactly that
  height, animated: as in Photos' Markup, the controls sit above the picker and the photo shrinks to fit. Cancel / Done
  are at the top and never were in the picker's way.

## 2. Delete from the open viewer: wrong photo after, ghost on the way out

- **Root cause, landing two photos away**: the viewer kept *positions* in `PhotosModel.photos` (`indices`) and the
  page *number* (`current`). The model rebuilds `photos` whenever a manifest is applied (after a delete, an edit, a new
  manifest, Claude's changes), and every position after a removed photo then names the photo after it. The rebuild after
  a delete is meant to wait until the viewer closes (`viewersOpen`), but that counter follows SwiftUI's
  `onAppear`/`onDisappear` of the viewer, which SwiftUI can also fire when a full-screen cover (the editor, the trim
  bar) covers it, and Claude's `reloadLibrary` and a fresh manifest re-apply without asking. Which of these hit on the
  owner's phone could not be checked here; the two-step offset is what any of them produces. When the rebuild lands while the viewer is open, the
  viewer's own removal of the deleted photo (one step) plus the shifted positions (another step) put it two photos away
  from the right one. Positions also went stale for the neighbours' preloading and the strip.
- **Fix**: the viewer keeps ids (`PhotoViewerList`, NowfrogCore, pure and tested). The positions are looked up again
  from `byID` only when the list or the photos change (`PhotosModel.photosGeneration`, bumped on every rebuild;
  `PhotoViewerResolver` caches the lookup so a swipe never walks thousands of ids). After a delete the photo that took
  its place shows (the previous one when it was the last), as in Photos; a rebuild that drops listed photos (deleted
  elsewhere) does the same; the viewer closes when none is left.
- **Root cause, the ghost when leaving**: the grid's zoom target (`viewerFocus`), the photo's aspect and the flying
  image were updated on a change of the page *number*. After a delete the number stays the same while the photo
  changes, so the pull-down flew the new photo into the *deleted* photo's cell (still in the grid: the grid rebuilds
  only after the viewer closes), with the aspect of the deleted photo; then the rebuild removed that cell and every
  later cell jumped one place. Without a loaded page image, the flying image fell back to the image of the photo
  first opened.
- **Fix**:
  - `viewerFocus`, the aspect and the fallback thumbnail follow the id on screen (`onChange(of: entry?.id)`).
  - The flying image falls back to the current photo's thumbnail (`PhotoViewerContext.thumbnail`), never the start
    image.
  - Deleted photos leave the grids at once: `PhotosModel.unappliedDeletes` (photos deleted while a viewer is open;
    cleared by the rebuild) is filtered out in `PhotoGridController.update`. The zoom back lands in the right cell, and
    the rebuild after closing changes nothing visible.
  - A grid reload keeps the photo at the top in place by its id (the positions it held were into the photos before the
    rebuild: the grid keeps a copy-on-write snapshot of them), so the rebuild after closing does not shift the grid.
- **Tests**: `PhotoViewerListTests` (delete current / last / first / others / a run / everything, unknown ids,
  clamping, resolving against a rebuilt library, from positions): 12 pass on Windows.

## 3. Info: poor contrast in Light and Dark Mode

- **Root cause**: the viewer forces Dark on everything inside it (`.environment(\.colorScheme, .dark)`), and the Info
  sheet inherited that environment while its glass background follows the system. In Light Mode, Info drew white text,
  dark cards and white-on-grey chips over light-grey glass (the owner's screenshot). In Dark Mode, the secondary
  label (60 % white) and the placeholders over translucent glass with the photo behind fell below 4.5:1. The system
  placeholder colour is about 1.9:1 on white; the system secondary label about 3.4:1.
- **Fix** (`PhotoInfoView`, `PhotoInfoStyle`):
  - Info takes the system's appearance (read by the viewer outside its forced environment) and its own background:
    the grouped background at 94 % over a thin material, so a bright or busy photo behind it cannot lower contrast.
  - Cards (camera, place, Add a Location) and chips are on the secondary grouped background (light cards in Light
    Mode, dark in Dark), chips with a hairline and a tinted symbol.
  - Text: primary label for content; `PhotoInfoStyle.secondary` (black 66 % / white 72 %, about 7:1 / 9:1) for the
    time, metadata, coordinates, "Edited", the file-type badge and the Add a Title / Add a Caption prompts; the tint
    (Adjust, Adjust Location, Add a Location, chip symbols) is the app's green made darker in Light Mode and lighter in
    Dark Mode (about 5.4:1 / 8:1; the accent as it is was about 4:1 / 3.9:1).
- **Top pills**: the viewer's glass controls (the date pill, Back, Share, the toolbar capsule, More) took the colour of
  a bright photo behind them and the white text on them nearly vanished. `viewerGlass` puts a 50 % black scrim between
  the glass and the content: white text stays at about 5:1 over a white photo, and over a dark photo it reads as
  ordinary dark glass. The date's second line is white 88 % (was the 60 % secondary).

## 4. Search moves to the top (owner request)

- The search circle beside Library | Collections sat right above the app tab bar's own Search tab. It is gone, with
  its glass morph: the bottom holds only the draggable Library | Collections control, centred.
- A magnifying glass in the top-right toolbar, beside Select (a toolbar item, so the same glass style), on Library
  (every level) and Collections; hidden in Select mode (the toolbar then shows only Done) and on the Search page
  itself. It opens the existing Search page with the field focused. The Search page is otherwise unchanged (its
  field and the way back stay in the bottom bar).

## CI and deploy

- Core: `PhotoViewerListTests` 12 pass locally (Windows toolchain), red first (no type), then green.
- CI `ios-build.yml` (xcode-27): run 49160560982 green on f32516f; origin/main (477c216, search-fix-1) merged, run
  49161711451 green on 0b958b2, pushed to main.
- To check on the device: Markup with the picker docked (controls above it, the photo smaller); delete in the viewer
  (lands on the photo that took its place; pull down flies into that photo's cell, no jump after); Info in Light and
  Dark Mode over a white photo; the viewer's date pill over a bright photo; the search button at the top.
