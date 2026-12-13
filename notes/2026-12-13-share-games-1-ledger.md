# share-games-1 ledger (2026-12-13)

Andrea's complaint: a save file elsewhere (Files, Mail, a download) could not be shared into a HalfFrog game, and
the same gap exists in other sections. Builds on notes/2026-12-13-saved-files-1-ledger.md (ShareRouter, ShareMemory,
ShareIntake).

## 1. Share sheet -> Games

- `ShareDestination.games` (plus `.notes`, `.wardrobe`). Every shared file offers Games, Notes and Saved
  (`ShareRouterTests.testEverySharedFileCanBeAGameSaveOrANoteAttachment`).
- New kind `ShareItemKind.gameSave` for emulator save extensions (sav, srm, state, dsv, sps, mcr, mcd, mc2, gci, eep,
  sra, fla, mpk, duc, psv, vmp, ps2, sl2, st0-9, ss0-9): the router guesses Games for them. zip, 7z, dat and other
  unknown files stay `.other` (guess Saved, Games offered). ShareMemory remembers per kind as before, so after one
  `.zip` sent to Games the next `.zip` starts on Games.
- Target choice: `ShareTarget {id | new title, role, replaceConfirmed}` travels in `ShareInbox.Meta.target` (like
  `smileFolder`). `ShareTargets.spec(destination, kind)` says what a destination asks: Games = a game (required,
  "New game…" allowed), role Save for files, Screenshot or Cover for photos.
- The extension cannot read the app's stores: the app writes `ShareCatalog.json` (ids, titles, a detail line, "has a
  save") into the App Group when it goes to the background, 10 s after launch and after the intake added something
  (`ShareCatalogWriter`, lists built by `ShareCatalogBuilder` in core). Locked and deleted notes are never in it; there
  is no Journal list.
- `ShareTargetPicker` (App/Share, compiled into the app and the extension): searchable list, "New game…" with the file
  name as suggested title, the role picker, and "Replace the save of X?" when the picked game has one. Choosing Games
  opens it at once; Send stays disabled until a game is picked ("Choose a game" in orange). Groups ("All 3 saves")
  can pick one game for all.
- Intake (`ShareTargetIntake`): new game -> `GamesModel.createGame(titled:)` (the target is rewritten with the new id
  so a retry does not make a second game); save -> `GamesModel.importSave`, the same path the game page's importer
  now uses: `GameSaveArchive.zip` keeps a ZIP as it is and wraps any other file in a stored ZIP under its own name
  (HalfFrog saves are ZIPs), then `GamesStore.attachSave` (upload queue, unique name). Screenshot/cover use the
  pickers' `GameImageWork` preparation.
- Replace confirmation: in the sheet when the catalog says the game has a save; again in the app if the catalog was
  stale or the file came from Shortcuts (`.needsReplace` -> "Replace the save of X?" Replace / Choose Another Game /
  Discard / Later). No game picked (Shortcuts, a game deleted meanwhile) -> the app shows the same picker
  (`.needsTarget`), "Later" keeps it until the next launch (like the Finance account question).
- In-app: the game page's save importer now takes any file (`[.item]`, was `.zip` only), "Upload Save".

## 2. Audit: where the app takes a file or photo in-app vs. what the share sheet can deliver

| Section | In-app import (file) | Accepts | Share sheet before | Now |
|---|---|---|---|---|
| Games | GameDetailView fileImporter (save) | zip only -> any file | none | Games: pick game / New game, Save (replace asks) |
| Games | GameDetailView photosPicker + fileImporter (screenshots) | images | none | Games, photo: Screenshot |
| Games | GameEditorView PhotosPicker (cover) | image | none | Games, photo: Cover |
| Notes | NoteEditorView photosPicker, camera, fileImporter([.item]) | images, any file | none | Notes: pick note or new note named after the file (images inline, files as attachment lines; `NotesStore.attachShared`; locked notes refused and never listed) |
| Wardrobe | WardrobeItemViews PhotosPicker/camera (item photo), WardrobeView bulk photosPicker | images | none | Wardrobe: new item (as Add from Photos) or new photo of a picked item |
| Shop | ShopComponents PhotosPicker/camera (item photos) | images | links only | Shop, photo: add to a picked item or a new item by name |
| Books | BookEditorView PhotosPicker/camera (cover) | image | pdf/epub only | Books, photo: cover of a picked book or a new book (photo replaces a cover link, as the editor) |
| Books | BooksView fileImporter (json/zip) | library backup import | — | not added: restoring a backup stays a deliberate in-app action |
| Movies | MovieDetailView / MovieAddSheet PhotosPicker (screenshots) | images | links only | Movies, photo: screenshot of a picked film (no new film by name: films come from TMDB) |
| TV Shows | TVShowDetailView PhotosPicker (screenshots) | images | links only | TV Shows, photo: screenshot of a picked show |
| RSS | RSSView fileImporter (OPML) | opml/xml | feed links only | new kind `.opml` -> RSS imports every feed (RSSModel.importOPML) |
| Social Queue | SocialBulkView / SocialComposeView PhotosPicker + fileImporter | images, videos | links and texts | photo/video -> a draft with it in the active channel (Bulk Upload's path), caption later |
| Finance | FinanceEditors fileImporter (statements) | csv, ofx, qfx, tsv, txt | csv, ofx, qfx | tsv added (`.csv` kind); plain .txt stays a text share |
| ExploreIT | ExploreUploadView PhotosPicker + fileImporter | images | ExploreIT | unchanged (covered) |
| SmileAI | SmileAIView / SmileShortsView pickers | images, videos | SmileAI | unchanged (covered) |
| Saved | SavedView photosPicker + fileImporter | any | Saved | unchanged (covered) |
| Voice Memos | (share only) | audio | Voice Memos | unchanged (covered) |
| Journal | JournalEditorView PhotosPicker/camera, JournalSettings folder import | images, folder | none | NOT added: the Journal is private; no share destination, no catalog list (tests: `testTheJournalIsNeverADestination`) |
| Music (Spotifrog) | PlaylistPage / ProfileScreen photosPicker, backup fileImporters | image, json | none | not added: a playlist/profile picture and backup restores are one-off settings, ported 1:1 from Spotifrog |
| Profile | ProfilePhotoUI PhotosPicker/camera | image | none | not added: one profile picture, set in place |
| Calendar / Reminders | — | no attachments in the app | — | nothing to add |

Shortcuts "Send to nowfrog" lists Games, Notes and Wardrobe too; an item without a pick waits for the in-app picker.

## 3. Claude connector

- `games_set_save {game, filename?, content_base64? | url?}` (kind confirm, largeInput): Games tools talk to HalfFrog
  directly (they were never queued for the phone), so this one does too. Prepare: decode (≤10 MB) or fetch the url
  (≤10 MB), wrap non-ZIPs in a stored ZIP (worker/src/stored-zip.ts, port of StoredZip), stage in R2
  `games/save-transit/<uuid>` (stale ones swept after 1 h), pending action stores only the key. Summary says
  "replacing its current save X" when there is one. Confirm: multipart `api/saves` (link=0, SaveFileName unique name
  ported), game updated with `saveFile`, transit deleted in `finally`.
- `games_add_screenshot {game, filename?, content_base64? | url?}` (write): JPEG/PNG/WebP only (the Worker cannot
  convert HEIC), app's hash name, duplicates answer `already_there`, no thumbnail (the server falls back to the
  original).
- Not mirrored: Notes attachments, Wardrobe/Shop/Book/Film/Show photos. Notes and Wardrobe are phone-only and would
  need the saved_add_file transit plus new phone command types; files Claude has already reach the phone through
  `saved_add_file`, and from Saved the owner can send them on. Follow-up if wanted.

## Tests
- Core: ShareRouterTests (new kinds, every file offers Games/Notes/Saved, photos to library items), ShareTargetsTests
  (specs, readiness, replace confirmation, catalog search/file, no Journal), ShareCatalogBuilderTests (locked/deleted
  notes excluded, archived clothes, trashed/merged Shop items), ShareInboxTests (target round trip, older entries),
  GameSaveArchiveTests, NotesStoreTests.testSharedFileGoesIntoANoteOrANewOne.
- Worker: mcp-games (+10), stored-zip (5); full suite 359 passed, tsc clean.

## CI and deploy
- CI ios-build (xcode-27): 49165128481 on f775f1d green; after merging main 49166585398 on b05480f green. Pushed to
  main at b05480f.
- Worker deployed from b05480f: version 10118dea-a600-4cc3-85a4-8eb6969804bb; previous (rollback target)
  95ceb823-93b1-4264-9125-658f3e03cffa (`npx wrangler rollback 95ceb823-93b1-4264-9125-658f3e03cffa`).
  Checked: /mcp, /saved/inbox, /commands/inbox answer 401 without a token, OAuth metadata 200. The new tools show up
  the next time Claude reconnects the connector.
