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
guided, in Italian, and safe to run again (what is already done is skipped):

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
if something is missing it says what in Italian and points to the installer. Unexpected errors print a short
message; the full traceback goes to `%LOCALAPPDATA%\nowfrog-photos\errori.log`.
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
Folder names on Drive (`Senza data`, `Ultimo aggiornamento.txt`) and the console messages stay Italian.

## Tests

```bash
python -m pytest tools/photos            # fast unit tests
python -m pytest tools/photos -m ml      # ML models (downloads weights on first run)
```
