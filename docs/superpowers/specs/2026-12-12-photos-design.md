# Photos — design

Status: draft for Andrea's approval (2026-12-12).

## Intent

One place for all of Andrea's photos (old archive and new iPhone shots), browsable in nowfrog as fast as Google Photos, with Apple-Photos-style search: people (faces), things and scenes ("boat"), text in the photo, place and date. Every photo plugs into the rest of nowfrog like Saved does (ExploreIT, SmileAI, Social, Notes, Journal, FrogShop, share sheet).

## Goals

- Andrea drops photos into a Drive folder and runs one script; everything else is automatic.
- Files are renamed by capture date so plain folder order is chronological.
- iPhone HEIC becomes JPEG.
- Search by concept, face, text, place, date — on the phone, offline once indexed.
- Grid scrolls instantly; full photo opens in about a second.

## Non-goals

- No automatic upload from the Camera Roll (Andrea adds photos himself).
- No photo editing.
- Videos are renamed and indexed by a frame, not converted or transcoded.

## Anti-goals

- Photos or faces sent to third-party AI services for indexing.
- A grid that waits on Drive for every thumbnail.
- Losing a photo: a file is deleted only after its replacement is verified.

## Approaches considered

- **A. Everything from Drive** (thumbnails, index, originals via Google OAuth). Simple, but Drive serves many small files slowly and rate-limits: never Google-Photos fast.
- **B. Thumbnails + index on nowfrog's R2, originals on Drive.** Chosen (Claude's recommendation; Andrea to confirm). The grid loads packed thumbnails through the existing Worker auth; originals come from Drive only when a photo is opened or shared full-size.
- **C. Claude agents look at every photo and assign categories.** Rejected: slow and costly at tens of thousands of photos, sends photos out, and fixed categories search worse than open-vocabulary embeddings. Agents may later suggest album/trip names from the index.

## Decided

- **Script** `Process photos` on the PC (Windows, Python). Double-click processes `Foto/Da elaborare/`; dragging files or folders onto it also works.
- **Steps per file:**
  1. Read capture date (EXIF DateTimeOriginal, then QuickTime creation date for videos). No date → `Foto/Senza data/`, never an invented date.
  2. Skip exact duplicates (content hash already in the index).
  3. HEIC → JPEG (high quality), keeping EXIF date, GPS and orientation. **The HEIC is deleted** (Andrea's decision) only after the JPEG decodes and its EXIF date matches.
  4. Rename `YYYY-MM-DD_HHMMSS.jpg` (suffix `_2`, `_3` on clashes), move to `Foto/YYYY/MM/`.
  5. Index: image embedding (CLIP/SigLIP-class model, open vocabulary), faces detected and clustered, OCR text, GPS → place name, date.
  6. Make small thumbnails, packed into a few large files; upload packs + index to R2.
  7. Show a summary (processed, converted, duplicates, no date, errors).
- **Indexing runs locally on the CPU** (no NVIDIA GPU): first full run is hours (overnight); later runs only touch new files.
- **Faces:** clusters are named once by Andrea in the app; names are stored in the index.
- **App:** new Photos section — grid by date, search bar (concept + people + text + place + date), people view, map/places later. Index and thumbnail packs cached on disk. Original fetched from Drive (Google sign-in, read-only Drive scope) on open.
- **Favorites and albums** like Apple Photos: heart a photo (Favorites album), create/rename/delete albums, add/remove photos, album cover. Stored by the app (`Photos/albums.json` in the nowfrog backup), referencing photos by content hash so a rename or move on Drive never breaks an album. Searchable as a filter ("barca" in "Sicilia 2019").
- **Title and caption** per photo, like Apple Photos (Info › Add a caption): set in the app, stored with albums in `Photos/albums.json` by content hash, searchable. The file name on Drive stays the date.
- **Integration:** from one or many photos — send to ExploreIT / SmileAI (with picker, like Saved carousels), Social draft, attach to Note / Journal / Reminder / FrogShop item, iOS share sheet.
- **Claude connector (MCP):** every management action is also a tool — search (text, title, place, date, person; concept search via the index), get a photo (Claude can see the thumbnail), set title/caption, favorite, albums (create, rename, delete, add, remove, cover), name a person cluster, send photos to ExploreIT / SmileAI / Social draft. Changes to app-held data (titles, albums, favorites, people names) go through the existing command inbox like Finance; destructive ones (delete album) return a pending action to confirm.
- **Privacy:** the index (including faces) and thumbnails are private data: never committed to the public repo, only on Drive/R2 behind the Worker's auth. Photos stay out of Spotlight/widgets by default.

## Left to the builder

- Exact models (embedding, face, OCR) sized for an 8 GB CPU-only laptop; the phone runs the text side of the embedding model for search.
- Thumbnail pack format and sizes; index format.
- Whether existing ExploreIT/Saved upload code is reused directly or behind a shared "send photos to…" action.

## Open

- Size: about 10,000 photos and videos (Andrea's estimate, maybe fewer). First full index ~2–3 hours on CPU; thumbnail packs ~300 MB on R2, inside the free tier.
- Approach B taken as accepted (Andrea did not object); revisit if he does.
