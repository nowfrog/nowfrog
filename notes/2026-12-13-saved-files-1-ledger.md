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
