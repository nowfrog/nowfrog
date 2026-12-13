# saved-files-1 ledger (2026-12-13)

Approved by Andrea: Saved takes files from the app and from every share, and the share sheet remembers choices.

1. Saved "+" is a menu: Link (as before), Photo or Video, File.
   - Photo or Video: `.photosPicker` (multiple, ordered, `preferredItemEncoding: .current`), each item loaded as a
     `FileRepresentation` (`SavedPickedMovie` / `SavedPickedImage` in `App/Sections/Saved/SavedImport.swift`): the
     original file with its name, quality and metadata, no UIImage re-encoding. Temp copy removed after import.
   - File: `.fileImporter([.item], multiple)`, security-scoped access, a coordinated read so iCloud-only files are
     downloaded first, then copied into `Documents/Saved/<id>/`.
   - Both go through `SavedModel.importFile` -> `SavedArchiver.importFile` (same path as share sheet and Shortcuts
     imports, origin `.app`), so item.json / backup / Claude connector (`saved_list` reads `Saved/*/item.json` from
     the backup) see them like any shared file. "Importing n of m" row while running, toast when done, alert listing
     what failed.
2. `ShareRouter`: epub -> [Books, Saved], csv/ofx -> [Finance, Saved]. Every file kind now offers Saved.
3. `ShareMemory` (NowfrogCore/Share): last destination per file kind in the App Group defaults
   (`share.lastDestinationByKind`). The share sheet preselects it when the item accepts it, else the router's guess.
   Going back to the guess forgets the kind (the router decides again). Links and texts are not remembered (the
   router reads their content: film page -> Movies, feed -> RSS, to-do -> Reminders).
   `ShareRouter.destination(for:forced:remembered:)`: forced > remembered > guess. The Shortcuts action still passes
   no memory (an automation stays deterministic).

Tests: ShareRouterTests (Saved for every file kind, forced vs remembered), ShareMemoryTests (new).

## Scope addition: Saved through the Claude connector

(a) `photos_send_to` target `saved`: the Worker queues `photos.send {target:"saved"}`; on the phone the core handler
    sends it to a new `PhotoSaving` (`ClaudeCommandStores.photoSaver`, kept apart from `PhotoSendTarget` so
    App/Sections/Photos is untouched). `App/Sections/Saved/SavedPhotoSaver.swift` takes each original from Google
    Drive (`PhotosModel.originals`, videos hard-linked under their real name), then `SavedModel.importFile`
    (origin `.claude`, ready at once: Andrea's own photos). command_status says "Saved n of m to Saved" or why not.
(b) `save_link` with a direct file address (pdf, image, docx…): already kept as a file item (`SavedSource` ->
    `directFile`, or a page that answers with a file type). Covered by a new archiver test for a Claude docx link
    (awaiting approval -> approve -> kind .file, role document). Tool description now says so.
(c) `saved_add_file`: `content_base64` + `filename` (max 10 MB decoded; clear error past that, suggests url) or
    `url` (queued like save_link, filename stem as title). Bytes in R2 `saved/files/<uuid>`, list in
    `saved/files.json` (max 50 files / 200 MB waiting), separate from `saved/inbox.json` so older apps ignore it.
    `GET /saved/inbox` -> `{links, files}`, `GET /saved/files/:id`, `POST /saved/inbox/ack {urls?, files?}` deletes the
    transit copies. MCP requests stay capped at 64 KB except calls of `largeInput` tools (14.5 MB); audit log
    shortens long strings. Phone: `SavedInbox.drain(takeFile:)` -> `SavedModel.importFile(..., awaitingApproval:
    true)`: a file from Claude waits in "From Claude" for Save / Ignore like Claude's links.
Tests: core (ClaudeCommandPhotosTests, SavedInboxTests, SavedArchiverTests), worker (saved-inbox, mcp-photos);
full worker suite 335 passed, tsc clean.

## CI and deploy
- CI ios-build (xcode-27): 49123790875 (part 1) green; 49125091556 (connector) green; 49126315865 after merging main
  green on the 3rd attempt (TVPerfTests timing 220/214 ms vs 200 ms twice, unrelated); 49131414697 after merging main
  again green. Pushed to main at 3a37eed.
- Worker deployed from 3a37eed: version dcaa59da-68d4-47cd-9784-c70c2d099b77; previous (rollback target)
  bf3b8382-e0c9-4dc1-8a49-04c0156b065d (`npx wrangler rollback bf3b8382-e0c9-4dc1-8a49-04c0156b065d`).
  Checked: /mcp and /saved/inbox answer 401 without a token, OAuth metadata 200, the new version serves 100%.
  No token on this PC, so no authenticated call: the new tools show up the next time Claude reconnects the connector.
