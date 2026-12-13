# Photos edit 1 — ledger (2026-12-13)

Branch `photos-edit-1`. Owner decision (relayed by the coordinator): Apple-Photos-like, non-destructive editing in
Library › Photos. The PC side (applying date/location/rotation to the original, thumbnails from renders) is
`photos-edit-pc` (notes/2026-12-13-photos-edit-pc-ledger.md); this branch is the app, the shared format's app side,
and the Claude connector tools.

## Rulings

1. **Shared file format** (`PhotoEdit`, NowfrogCore `Photos/PhotoEdit.swift`), exactly the fixed v1 fields: `v`, `id`,
   `path`, `updated` (ISO 8601 UTC), `metaVersion`, `date` (local `YYYY-MM-DDTHH:MM:SS` or null), `location`
   (`{lat, lon}` or null), `rotate` (0/90/180/270), `render` (`<id>.jpg` or null), `recipe`, `videoTrim`
   (`{start, end}` seconds or null); nulls written out, keys sorted. `originalDate` / `originalLocation` are written once
   the date / place first changes (explicit null when the original had none); the PC ignores them (it keeps an
   untouched copy and rebuilds from it) — the app uses them to show the original values right after a Revert.
2. **Conventions agreed with the PC side**: `rotate` = degrees clockwise from the original as displayed; the PC applies
   it only when `render` is null; null date/location = as the original. `metaVersion` +1 on every change of date,
   location, rotation, and also when a render appears or disappears (so each version has one (rotate, render) state;
   harmless for the PC, it rebuilds from its copy).
3. **Recipe** (`PhotoEditRecipe`, app-defined, only non-defaults encoded): `flipH`, `straighten` (°), `vertical`,
   `horizontal` (−1…1), `crop` (fractions after rotation/flip/straighten/perspective), `aspect` (UI), `auto`, `adjust`
   (Apple's 15 sliders, −1…1; sharpness/definition/noise reduction 0…1), `filter` (Vivid … Noir) + `filterAmount`,
   `markup` (PencilKit drawing base64 + canvas size + text labels), `place` (the edited location's name, looked up on
   the phone), `rotations` (log of uploaded states `{v, r, render}`), `restore` (Revert's local marker). A render is
   needed for any pixel edit; rotation, date, place and trim alone need none.
4. **Rotation the original on Drive carries** = the state of the applied version (manifest `edit.metaVersion`): its
   `r` when it had no render, else 0 (`PhotoEdit.baseRotation`). The app adds `rotate − base` to the original and to
   the pack thumbnail (never twice), and swaps w/h accordingly; with a render, w/h are also cropped.
5. **Overlay until applied**: while `manifest edit.metaVersion < recipe.metaVersion` the app shows the recipe's date,
   GPS and place (sorting, Info, map, search index, Years/Months). Photos whose date changed move to their new place
   (`PhotoManifest.overlaying`, newest first, undated last) and the embedding rows are permuted to match. When a new
   manifest raises a photo's `metaVersion`, its cached original is dropped (the PC rewrote and maybe renamed it;
   originals are resolved by the manifest's current path).
6. **Storage**: recipes in `Documents/Photos/edits/<id>.json` (backup) and an upload queue in
   `Documents/Photos/edits-queue.json` (latest request per photo wins). Renders and edited thumbnails never live in
   Documents (the backup goes to R2): full renders are made from the original at upload time; edited thumbnails are
   in Caches (`nowfrog-photos/edited`). Nothing photo-like is ever sent to the Worker/R2.
7. **Drive**: `.nowfrog/edits/` resolved fresh each time strictly under the library folder (each level exactly one
   folder whose parent is the level above; created when missing on upload). File names only `<safe id>.json|.jpg`.
   Resumable upload (open + PUT; an existing file is replaced, never duplicated; two files with the name =
   ambiguous, nothing written). Needs the full `drive` scope: the same incremental consent as delete. The render is
   uploaded before the JSON, so the PC never sees a JSON whose render is missing. Not connected / no scope / offline
   stops the run (all stays queued); other failures skip that photo until the next run (app active, Drive connected,
   each save). Settings › Photos shows how many edits wait and why.
8. **Revert** (PC ruling 3): trash `<id>.json` and `<id>.jpg` on Drive (queued) and forget the recipe. If the manifest
   still shows the photo's `edit`, a local-only restore marker (never uploaded) overlays the original values (date,
   place, rotation, a thumbnail from the original) until the manifest drops the `edit`, then it is forgotten.
9. **Delete** (existing flow): the deleted photos' recipes go and `<id>.json`/`.jpg` are trashed on Drive (queued);
   the PC trashes its copy of the original.
10. **Claude connector**: `photos_set_date`, `photos_set_location`, `photos_rotate` (write) and `photos_revert`
    (confirm, pinned) queue `photos.set_date {photoId, date}`, `photos.set_location {photoId, lat, lon}`,
    `photos.rotate {photoId, degrees ∈ 90/180/270 clockwise}`, `photos.revert {photoId}`; behind the Settings › Claude
    Photos switch. `photos_get` shows `edited` from the backed-up recipe and still-queued commands. On the phone the
    handlers check the manifest knows the photo (not deleted), then go through the same `PhotoEditor` as Info.
11. **UI**: viewer bottom bar gains Edit (slider icon; Trim for videos); More gains Adjust Date & Time, Adjust Location,
    Rotate Left, Revert to Original. Info gains Adjust (date) and Adjust Location / Add a Location, and an "Edited"
    label. The editor (Adjust / Filters / Crop / Markup tabs, dials, undo/redo, hold to compare) and the video trim bar
    live in `App/Sections/Photos/Edit/`. Sharing/sending an edited photo sends the rendered version.

## CI and deploy

- CI `ios-build.yml` (xcode-27): run 49151809931 failed (the `edits` setter was private to PhotosModel.swift; fixed),
  49153088203 green, then origin/main (51ca3c6) merged and 49154365546 green on 82fda39, pushed to main.
- Core tests run locally before (PhotoEdit*, ClaudeCommandPhotos, GoogleDrive, PhotoDeletion, PhotoLibrary: 67 pass).
- Worker: `tsc` clean, vitest 344 passed. Deployed version 95ceb823-93b1-4264-9125-658f3e03cffa; previous (rollback)
  dcaa59da-68d4-47cd-9784-c70c2d099b77. Unauthenticated /mcp, /commands, /backup, /sync answer 401.
- To check on the device: editor smoothness, the PencilKit tool picker against the bottom controls, the video trim loop,
  and a full round trip with the PC script (date edit → manifest metaVersion → no double rotation → Revert).
