# Photos edit (PC side) — ledger (2026-12-13)

Branch `photos-edit-pc`. Owner decision (relayed by the coordinator): non-destructive photo editing in the iOS app.
The app writes `<library>/.nowfrog/edits/<photoId>.json` (fixed format v1) and optionally `<photoId>.jpg` (full-size
render with metadata); `nfphotos process` applies them. The app side is built in parallel by another agent.
This supersedes the design spec's "No photo editing" non-goal.

## Rulings

1. **Ids are content-based and stored, not recomputed.** `photos.id` = sha256[:16] of the file as first filed, kept in
   index.db; nothing re-derives it from the path or the current bytes. An edit that rewrites or renames the file keeps
   the row (and its id), so faces, embeddings, labels and the app's favorites/albums/titles/edits stay attached. No
   alias table is needed. index.db `edits.file_hash` remembers the edited file's hash: `Store.find`/ingest treat the
   same photo dropped in again (original or edited copy) as a duplicate instead of refiling it. Known limit: a
   from-scratch index (index.db and its `.nowfrog` backup both lost) would give an edited file a new id.
2. **Untouched copy of the original.** Before the first change to a file, a verified copy goes to
   `<library>/.nowfrog/originals/<id><ext>` (Drive only; never R2). Every later edit is built from that copy with the
   json's full desired state, so: null date/location and rotate 0 mean "as the original"; a revert is byte-exact; EXIF
   never grows edit after edit. `originalDate`/`originalLocation` in the json are therefore not needed (read but
   unused): the copy is the truth, also when the original had no date or no GPS (GPS removed, file back to
   `Senza data/` under its first name). Extra Drive space only for edited photos (a video edit doubles that video).
3. **Revert when the json disappears.** The app's Revert can delete the json before the PC ever sees an intermediate
   "originals" json, so a vanished json restores the untouched copy at its first path (unique name if taken),
   re-indexes when the thumbnail came from a render/rotation, drops the row and the copy. Guards: an unreadable json is
   never a revert (skipped, one `errori.log` line `modifica ignorata: <file> (<reason>)`, console warning); a missing
   `.nowfrog/edits/` folder reverts nothing (warning).
4. **Lossless writes.** JPEG/PNG: own append-only TIFF editor (`exifedit.py`, stdlib only; no piexif/exiftool on the
   PC): changed IFDs are appended and repointed, every other byte (MakerNote, IFD1 thumbnail, unknown tags, ICC, XMP
   except its date fields) stays. Before replacing, the scan data (JPEG, from SOS) / IHDR+IDAT (PNG) are compared byte
   for byte with the copy, and date/GPS/orientation are read back. Dates: DateTimeOriginal + DateTimeDigitized, XMP
   `xmp:CreateDate`/`photoshop:DateCreated`/`exif:DateTimeOriginal|Digitized` (time zone suffix kept). GPS: version,
   refs, lat/lon; old altitude/positioning error dropped (they described the old place). Videos (.mov/.mp4/.m4v):
   ffmpeg `-c copy -map 0 -map_metadata 0 -movflags use_metadata_tags` with `creation_time` (UTC) +
   `com.apple.quicktime.creationdate` (Europe/Rome offset), ISO 6709 `location` + `com.apple.quicktime.location.ISO6709`;
   if `-map 0` fails (Apple timed-metadata tracks) it retries with video + audio only (global metadata kept, those data
   tracks dropped; the untouched copy keeps them). Duration, date and place are verified. HEIC/TIFF/GIF/…: error
   "data, luogo e rotazione non modificabili per i file .ext" every run until the edit is reverted; file untouched.
   The library has 1 HEIC and 1 TIFF today.
5. **Rotation** = `rotate` degrees **clockwise** from the original as displayed (assumption; the app agent must use
   the same convention), applied only when `render` is null: EXIF Orientation composed with the original's (table
   checked against Pillow `exif_transpose` for all 8×4 cases), video display matrix (`-display_rotation`, CCW in
   ffmpeg). w/h in index.db follow; thumbnail and index are made again (face boxes are relative to the displayed image).
6. **Rename rules** = ingest's: `YYYY/YYYY-MM-DD_HHMMSS.ext`, `_2`… on clashes, a file already named for its date keeps
   its name; date back to the original → first path. The json's `path` is never rewritten (the app's files are only
   read); the manifest carries the new path, the mapping lives in index.db (`photos.rel_path`, `edits.orig_rel`).
7. **Journal.** Each replacement records `moving_rel/moving_hash/moving_old` before `os.replace`; the next run finishes
   a half-done one (row updated, stale old file removed) and re-applies the edit in place. Temp files are hidden
   `.<name>.nfphotos-tmp.<ext>` next to the target (ingest's `recover` already removes leftovers).
8. **Renders.** With `<id>.jpg` present, thumbnail (new pack; packs stay immutable), colours, labels, CLIP embedding,
   OCR and faces come from the render; GPS/place from the original. Signature `r:<updated>:<size>`: a new render
   re-indexes. Render missing (not synced yet) → original until it arrives. Faces are re-detected and re-assigned
   to clusters by centroid (cluster ids never renumbered); `recount_clusters` after.
9. **Manifest**: `"edit":{"metaVersion":N}` (+ `"render":"<id>.jpg"` when the file exists) only on photos with a json;
   N = metaVersion applied to the file (0 before any). Omitted otherwise. No other manifest change.
10. **Place names** for positions written by an edit are stored unnamed and named by `index_ml.name_places` right
    after indexing (cheap offline geocoder).
11. **Delete**: prune drops the photo as before; the next edits pass forgets its row and sends its untouched copy to
    the Drive trash. Jsons of unknown ids are ignored silently (the app trashes them).
12. `.nowfrog/` exclusion verified: ingest only takes files lying in the root (or dropped paths outside the root's
    subfolders, skipping dot folders); prune works on index rows. Test covers root scan and dropping `.nowfrog`,
    `.nowfrog/edits` or the root.
13. Summary line `Modifiche applicate: N` (always printed); an applied or reverted edit counts as a change for
    `Ultimo aggiornamento.txt`. Dry run counts pending edits and writes nothing.

## Tests

`tests/test_exifedit.py` (39: orientation composition ×32, JPEG/PNG writes with untouched segments, XMP, big-endian
TIFF, garbage) and `tests/test_edits.py` (34: date + rename + clash, undated → dated → back, GPS set/restore and
add/remove, lossless rotation ×5, render ignores rotation, revert by json removal, missing folder, malformed json +
errori.log, parse refusals ×9, duplicate detection after edit, interrupted replacement, delete cleanup, orphan json,
video date/place/rotation with stream md5 unchanged, unsupported format, manifest edit field + thumbnail/index from
render + revert through `run_process`, dry run, no-edit run writes nothing, `.nowfrog` never a source).

## Real run (2026-12-13, after 970623a on main)

One `process` on the library (no edits exist yet): Elaborati 0, Foto rimosse 0, Modifiche applicate 0, Errori 0,
exit 0. index.db gained the empty `edits` table; no file in the library moved or changed, no `.nowfrog/edits` or
`.nowfrog/originals` created. manifest.json identical to the previous one apart from `generated` (1855 photos, none
with `edit`); published to R2 as usual, state backup refreshed.
