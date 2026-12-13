# Photos delete 1 — ledger (2026-12-13)

Branch `photos-delete-1`. Owner decision (relayed by the coordinator): deleting a photo in the app deletes it at once
by moving the original to the **Google Drive trash** (Andrea can restore it from Drive for 30 days); no app-side
"Recently Deleted".

## Rulings

1. **Scope, incremental** (coordinator's security review): connecting Drive still asks for `drive.readonly`; the first
   delete asks for `https://www.googleapis.com/auth/drive` on top (`include_granted_scopes=true`). Tokens now record the
   granted `scope`; tokens saved before (no `scope`) or read-only ones cannot delete, and a 403
   `insufficientPermissions` / `ACCESS_TOKEN_SCOPE_INSUFFICIENT` on the PATCH also means "Reconnect Google Drive to
   delete photos". The full `drive` scope was the owner's informed choice (the narrower `drive.file` cannot touch files
   the app did not create).
2. **What may be trashed** (security review): only a manifest path of the form `YYYY/<name>` or `Senza data/<name>`
   (no empty, `.` or `..` part, no leading slash, no backslash). It is resolved fresh, not from the cached ids: the
   folder must be a folder directly in the library folder (found by its marker), the file must not be a folder and must
   have that folder as parent, and each name must match exactly one item (two files with the same name → "several
   files on Google Drive are named …", nothing trashed). The library folder id is never trashed.
3. **Resolve once, trash that id** (security review): `PhotoDeleter.prepare` resolves every photo before the
   confirmation (the app shows the sheet with the result; Claude's command resolves when the phone runs it, after
   Andrea confirmed in the chat); `delete(plan)` PATCHes exactly those file ids and never looks a name up again. A 404
   on the PATCH, or a path no longer on Drive when resolving, counts as already deleted (hidden too).
4. **Batch**: one photo at a time with a result each. Not connected / no scope / auth / library not found stop the
   batch (the rest fail with the same reason); other failures (500, not in the archive, duplicates) fail that photo
   only. A command is `applied` when at least one photo went (message: "Moved 2 of 3 to the Google Drive trash. Not
   deleted: <id> (<reason>)"), `failed` when none did.
5. **Hidden at once, until the manifest drops them**: `Documents/Photos/library.json` gains `deleted` (photo ids).
   Marking a photo deleted also removes it from favorites, titles/captions and albums (and album covers); people names
   stay. The app builds everything (grids, search, albums, people, categories, map, counts) from
   `PhotoManifest.hiding(deleted)`: photos dropped, cluster counts/covers and category counts/covers recomputed, empty
   ones dropped, embedding rows kept in step. When a manifest no longer lists a deleted id, the id is pruned.
6. **Claude's `photos.delete` on the phone** (security review): Andrea confirms in the chat (`confirm_action`), so the
   phone does not ask again; the handler takes at most 50 ids, refuses while Photos has not loaded a manifest, and
   accepts only ids of the current manifest that are not already deleted (others are skipped with a note).
7. **Worker `photos_delete`**: kind confirm, 1–50 ids, pinned to the exact ids (a photo deleted or gone between
   summary and confirm fails the confirmation). Queued `photos.delete` commands and library.json `deleted` hide the
   photos from every Photos tool at once (search uses the full manifest for the embedding rows and filters the hits;
   people and categories are recounted). MCP-COVERAGE's old "never deleted through Claude" rule is replaced by this
   confirmed tool (owner decision).
8. **PC prune**: at the start of every `process` run (before ingest; a dry run only counts), photos whose file is not
   in the library and that no pending journal row is moving are dropped from index.db with all their rows; clusters are
   recounted, never renumbered; a cluster left with no face stays in index.db (so the person's number and name come back
   with a new photo) but is left out of the manifest. The export re-publishes manifest and embeddings; packs are
   untouched. When more than half of the library (and at least 20 files) looks missing, nothing is removed and the run
   reports it as an error (Drive not synced / wrong folder). Summary line "Foto rimosse: N"; a removal counts as a
   change for `Ultimo aggiornamento.txt`. cli.py change kept to one helper and three lines.
9. Known limit: a photo restored from the Drive trash after the PC pruned it is back in its folder but not indexed;
   dropping it loose in the root files it again.
10. **App UI against current main** (photos-ui-3 had not landed when the UI step started): Delete (trash, destructive)
    is the last item of the viewer's More menu and of the selection bar's More menu, through one isolated modifier
    (`photoDeleteFlow`, `PhotoDelete.swift`): Drive not set up / not connected → a toast says why and nothing is
    deleted; connected without the trash scope → "Reconnect Google Drive to delete photos" alert that runs the
    incremental sign-in and continues; then the photos are resolved on Drive, one confirmation like Photos ("Delete 3
    Photos" / "These photos will be moved to the Google Drive trash.", plus how many can't be deleted and why), trash,
    success/error haptic, a toast with partial failures. Offline: resolving fails, the toast gives the reason, nothing
    is deleted. Settings › Photos shows the same reconnect row while the connection cannot delete.
11. **After photos-ui-3 landed** (UIKit grids, viewer strip): the UIKit grids get the rebuilt index lists from the
    model (a delete re-applies the manifest without the deleted ids, so every grid's data source reloads). The viewer
    keeps positions in `photos`, so while a viewer is open the rebuild waits until it closes; the viewer drops the
    deleted photo from its own list at once and shows the next one (the previous at the end), closing when none is
    left. Collection search results re-run when the photo count changes. The selection leaves Select mode after a
    delete.
12. Worker deployed from this branch: version 06c20557-7159-4ab7-8e80-8283cb2519fd; previous
    1898c019-3252-459a-9aa0-d26ec0e3ab47 (rollback: `npx wrangler rollback 1898c019-3252-459a-9aa0-d26ec0e3ab47`).
    iOS CI green on dc080e9 (run 49106228583); the ledger-only commit after it changes no code.
