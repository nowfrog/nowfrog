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

The library root is the folder `Photos Archive (DD-MM-YY)` inside `parent`
(`config.toml`: `parent = "G:/Il mio Drive/5 - Backups"`, `name_prefix = "Photos Archive"`).
It is found by the marker file `.nowfrog-photos` (written on the first real run), or else by
its name. After every run that added photos, the folder is renamed to today's date; if Drive
holds it locked, a warning is printed and the rename is retried next run.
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

## Search vocabulary

The app searches in Italian with no ML model on the phone: `nfphotos/concepts.tsv` lists ~1,900
everyday concepts (`it<TAB>en<TAB>prompt`, synonyms separated by `|`, `#` comments; every term unique),
and the export turns them into `vocab.json` (terms + prompts) and `vocab.f16` (one MobileCLIP-S2 text
embedding per concept, same format as `embeddings.f16`) under `photos/v1/`. They are re-embedded only
when `concepts.tsv` changes and uploaded only when changed or never uploaded (`vocab:<hash>` in
`uploaded.txt`). Every `process` run does this; to publish the vocabulary alone, without touching the
library: `python -m nfphotos vocab`.

## Tests

```bash
python -m pytest tools/photos            # fast unit tests
python -m pytest tools/photos -m ml      # ML models (downloads weights on first run)
```
