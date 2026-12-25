# nfphotos — nowfrog Photos, PC pipeline

Turns new photos and videos dropped loose into the library root into date-named files
filed by year (`YYYY/YYYY-MM-DD_HHMMSS.jpg`; no capture date → `Senza data/`, name kept),
converts HEIC to JPEG, indexes them locally (concepts, faces, text, place, date) and publishes thumbnail packs,
manifest and embeddings to R2 (`nowfrog-backup/photos/v1/`) for the app.
The manifest also carries each file's camera (`cam`, EXIF Make + Model or the QuickTime make/model of a video)
and lens; they are read at export time, so an existing index gets them on the next run without re-indexing.

Spec: `docs/superpowers/specs/2026-12-12-photos-design.md`.

## Setup (once) and Nuovo PC

Double-click `tools\photos\Installa nowfrog foto.cmd` (needs this repo on the PC: `git clone`). It is
guided, and safe to run again (what is already done is skipped):

1. Python ≥ 3.12 (offers `winget install Python.Python.3.12`), 2. Node.js LTS (`winget install
OpenJS.NodeJS.LTS`), 3. Google Drive for desktop and the library (finds it by its marker; you can type
another path), 4. Cloudflare: `worker/` npm deps and `npx wrangler login` if needed, 5. the venv in
`%LOCALAPPDATA%\nowfrog-photos\`, packages and models (faces, MobileCLIP, OCR), 6. restore of the state
from the library, 7. a dry run, and a copy of `Elabora foto.cmd` into the library root.

**State backup**: after every real run, `index.db` (consistent SQLite snapshot), `config.toml` and
`export/uploaded.txt` are copied to `<library>\.nowfrog\` (only what changed, each file replaced
atomically). On a new PC the installer restores them when there is no local `index.db`; it never replaces an
existing one without asking. So the new PC neither re-indexes nor re-uploads. Venv, models and packs are not
backed up (rebuilt, or already on R2).

Before a real run `process` checks the environment, the face models and (when uploading) the Cloudflare login;
if something is missing it says what and points to the installer. Unexpected errors print a short
message; the full traceback goes to `%LOCALAPPDATA%\nowfrog-photos\errori.log`.

Drive streams the library, so a file may not be there when it is read. The script tries again, then lists it under
"To retry": the next run does only those. "Damaged photos" are files that were read in full and do not open
(`driveread.py`). Once everything is published the run asks whether to delete them: only
those with an intact copy in the library, all, or none (Enter). They go to the Drive trash (`damaged.py`). Without
a keyboard: `process --delete-damaged copies|all`.
Nothing private is ever written inside the repo.

The library root is the folder `Photos Archive` inside `parent`
(`config.toml`: `parent = "G:/Il mio Drive/5 - Backups"`, `name_prefix = "Photos Archive"`).
It is found by the marker file `.nowfrog-photos` (written on the first real run), or else by
its name (the old dated name `Photos Archive (DD-MM-YY)` is still recognised). Its name never
changes, so a PC mirror of Drive does not recopy the archive; after every run that changed
something, `Ultimo aggiornamento.txt` in it is overwritten with the date and the run's counts.
Inside it: `YYYY/` folders, `Senza data/`, and new files lying loose until the next run.
Exact duplicates of a library file are deleted; iPhone Live Photo videos (≤ 3.5 s, same name
as a still) are deleted once the still is filed.

## Use

- Double-click `Elabora foto.cmd` (it can live anywhere, e.g. inside the library root) to process
  the new files loose in the root.
- Drop files or folders on it to move just those into the library and process them
  (the archive's own `YYYY/` and `Senza data/` folders are never taken as sources).
- `config.toml` `upload = false` indexes and exports locally without publishing to R2.
- Dry run: `python -m nfphotos process --dry-run`.

## Deleted photos

Deleting a photo in the app moves its original to the Google Drive trash (recoverable from Drive
for 30 days). At the start of every `process` run, photos whose file is no longer in the library
(and that no interrupted move is about to file) leave `index.db` with everything indexed for them;
face clusters are counted again without renumbering, and the export publishes a manifest without
them (packs stay as they are). The summary says `Foto rimosse: N`. When most of the library looks
missing (Drive not synced, wrong folder) nothing is removed and the run reports it as an error.
A photo restored from the Drive trash after such a run comes back by dropping it loose in the root.

## Edits made in the app

The app saves a photo's edit as `<library>\.nowfrog\edits\<photoId>.json` (and, for a visual edit, the full-size
render `<photoId>.jpg`). Every `process` run (`nfphotos/edits.py`):

- applies each json whose `metaVersion` is newer than the one applied (`index.db` table `edits`): the capture
  date (EXIF DateTimeOriginal/DateTimeDigitized and XMP dates for JPEG/PNG; QuickTime creation dates for videos,
  ffmpeg stream copy, never re-encoded), the place (EXIF GPS / QuickTime location) and, without a render, the
  rotation (EXIF Orientation composed with the original's, or the video display matrix). A new date renames and
  moves the file like a new photo (`YYYY/YYYY-MM-DD_HHMMSS.ext`, `_2` on clashes). JPEG/PNG pixels are never
  touched: only the Exif block changes, checked byte for byte before the file is replaced. Other formats (HEIC,
  TIFF, GIF…) report an error and stay as they are.
- before the first change keeps an untouched copy of the original in `<library>\.nowfrog\originals\<photoId>.<ext>`;
  every later edit is built from it, and a revert puts it back exactly (at its first path when free).
- keeps the photo's id across rewrites and renames (rows keyed by id, and the app's favorites, albums and titles,
  stay attached); the same photo dropped in again, original or edited, is still a duplicate.
- with a render, makes the thumbnail, colours, labels, embedding, text and faces from the render.
- when the json disappears (Revert in the app) restores the original and indexes it again; a photo deleted in the
  app takes its edit state (and its untouched copy) with it. A json that cannot be read is skipped (one line in
  `errori.log`), never taken as a revert.
- the manifest gets `edit: {"metaVersion", "render"}` on edited photos. The summary says `Modifiche applicate: N`.

`.nowfrog\` is never a source for ingest, duplicates or renames.

## Search vocabulary

The app searches in Italian with no ML model on the phone: `nfphotos/concepts.tsv` lists ~6,900
everyday concepts (`it<TAB>en<TAB>prompt`, synonyms and plurals separated by `|`, `#` comments, every term
unique; `#! group=<g> [flag=<flag>]` sets the group of the lines below and the photo flag they imply),
and the export turns them into `vocab.json` (terms + prompts) and `vocab.f16` (one MobileCLIP-S2 text
embedding per concept, same format as `embeddings.f16`) under `photos/v1/`. They are re-embedded only
when `concepts.tsv` changes and uploaded only when changed or never uploaded (`vocab:<hash>` in
`uploaded.txt`). Every `process` run does this; to publish the vocabulary alone, without touching the
library: `python -m nfphotos vocab`.

## Labels and categories

Every export also labels every photo from what is already in `index.db` (nothing is re-embedded):
`tags` (up to 15 concepts that stand out for the photo, against a background of generic prompts and the
concept's own level across the library; a tag also brings the concepts named in its Italian name, e.g.
"bambini in spiaggia" brings "spiaggia"), `colors` (up to 3 colour names from k-means on the thumbnail) and
`flags` (selfie, screenshot, document, receipt, portrait, landscape, night, black and white, food,
animal, text, short video). Every label is English: a tag is the concept's first English term in
`concepts.tsv`; the Italian terms stay search synonyms (the app and Claude map "spiaggia" to "beach").
They go into `manifest.json` with the top-level `categories` (every label on at least 2 photos, with a
cover photo and a group). Thresholds: `labels.TagParams`. An `index.db` from before the switch to English
(Italian colour names in `visual`) is migrated by the next export, from the stored vectors and pixels.
Folder names on Drive (`Senza data`, `Ultimo aggiornamento.txt`) and the launchers' names stay Italian (the app looks for `Senza data`).

## Atlas (places on the map)

Every `process` run also places the photos that have a position on the Atlas map (`nfphotos/atlas.py`, spec
`docs/superpowers/specs/2026-12-25-atlas-design.md`): country, region and smallest administrative unit (comuni in
Italy, the deepest openly licensed level elsewhere), offline, with shapely. Only new photos, photos whose place was
edited and photos of a country whose boundaries changed are assigned; the summary says `Photos placed on the Atlas map: N`.
The export writes `export/atlas/` (`atlas.json`, `shapes.json`, `flags/<iso2>.png`, and `countries/<ISO3>.json`: every
region and unit of each built country, so the app can mark or scratch off places without photos), uploaded with the
rest to `photos/v1/atlas/` when changed. To mark places in a country with no photos yet, list it in `config.toml`:
`atlas_countries = ["JPN", "ISL"]` (ISO alpha-3; its boundaries are fetched on the next run).

Boundaries (`nfphotos/boundaries.py`) are downloaded the first time a photo falls in a country (only its ISO code goes
out: ISTAT for Italy, geoBoundaries for the rest, Natural Earth for countries; licences in `docs/atlas/CREDITS.md`) and
kept in `config.toml` `atlas_dir` (default `%LOCALAPPDATA%\nowfrog-photos\atlas`; a few MB of built pack and ~15 MB of
downloads per country; the downloads in `raw/` can be deleted once `built/` exists).
To place an existing index without touching the library (the first time, the backfill): `python -m nfphotos atlas`
(`--no-upload` to export only). Preview of the globe: `python -m nfphotos.atlaspreview <export/atlas> out.png`; a Scratch-mode frame
mid-reveal: add `--scratch` (or `--scratch <unit id>`, `--country ITA`, `--progress 0.55`).
A photo more than ~2 km off the coast (on a boat) is not a visit.

## Tests

```bash
python -m pytest tools/photos            # fast unit tests
python -m pytest tools/photos -m ml      # ML models (downloads weights on first run)
```

## Copies

A photo or video that shows the same as one already in the library (same shot from another export) is not filed; when
the new file is better it takes the old one's place. Copies already there are counted at the end of a run and deleted
only on a "1" (or `--delete-copies`), after comparing the real files: see `nfphotos/copies.py`. The manifest's `merged`
(deleted id -> id that stays) lets the app move favorites, titles and albums.

## Near duplicates

Shots of the same scene within 30 seconds of each other (bursts, retries) are grouped again at every export and published
as the manifest's `similar` (`[[best, others…]…]`) for the app's Collections › Duplicates. The script deletes none of
them: see `nfphotos/similar.py`.
