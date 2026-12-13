# Photos setup 1 — ledger (2026-12-13)

Branch `photos-setup-1`. Goal: the nowfrog Photos PC pipeline moves to a new PC with a guided installer; the
state that cannot be rebuilt travels inside the library on Drive. Rulings taken without asking:

1. **What is backed up** to `<root>/.nowfrog/`: `index.db` (SQLite backup API snapshot, consistent while open),
   `config.toml`, `export/uploaded.txt` (packs and vocabulary already on R2; everything else in `export/` is rebuilt
   from `index.db`: manifest, embeddings, vocabulary), plus `backup.json` (time of the last change, photo count,
   sha256 of each file). Not the venv, models, model caches or packs (packs are immutable and already on R2).
2. **When**: after every real `process` run (never a dry run), as one call at the end of `cli.main`, using the root
   `run_process` returns. A failed backup only warns: the photos are already filed and published.
3. **Atomic and quiet**: the database is first snapshotted locally (`state_dir/backup-index.db.tmp`), then each file is
   copied to `<name>.tmp` next to the target and `os.replace`d. A file whose sha256 matches `backup.json` and whose
   copy is there with the same size is not copied again, so Drive does not re-upload an unchanged 100 MB database
   every run; `backup.json` is rewritten only when something changed, so its time is "last change". Order: database
   first, then `uploaded.txt`, then `backup.json` (a ledger newer than its database could mark a rebuilt pack as
   already uploaded).
4. **Restore decision** (`statebackup.plan_restore`): no backup → nothing; backup and no local `index.db` → restore;
   both → keep the local one unless the backup is newer (backup.json time vs local mtime, 60 s tolerance), and then
   **ask** (default no) showing both dates and photo counts. A replaced local database is kept as
   `index.db.prima-del-ripristino`. The backup copy is checked with `PRAGMA quick_check` before it replaces anything.
5. **Restored packs not on R2**: after a restore, thumbs rows pointing at a pack that is neither in `uploaded.txt` nor
   present locally are deleted, so the next export rebuilds those thumbnails (an upload that failed on the old PC
   would otherwise leave the manifest pointing at a pack that exists nowhere).
6. **config.toml on restore**: the backup's settings win except the machine keys `parent`, `root`, `state_dir`, which
   stay as found on this PC (line-based merge, comments kept).
7. **Installer split**: `Installa nowfrog foto.cmd` → `setup.ps1` (PowerShell) does only step 1 (find or install
   Python ≥ 3.12; no Python exists yet to run anything else), then hands over to `python -m nfphotos.setup_wizard`
   run by that system Python. The wizard and everything it imports (`config`, `statebackup`, `health`) is stdlib only,
   so it runs before the venv exists, and all its logic is unit-tested with injected prompts and runners.
8. **Node.js minimum 20** (current wrangler needs ≥ 20); `winget install OpenJS.NodeJS.LTS`. After a winget install
   PATH is re-read from the registry (and `C:\Program Files\nodejs` added) so no new window is needed.
9. **Cloudflare**: `wrangler.jsonc` has no `account_id`, so any login is accepted and its email/accounts are shown; if a
   future config names an `account_id`, a login without it is refused with a logout/login offer. `worker/` npm deps
   are installed (`npm ci`) when `node_modules/wrangler` is missing: without them `npx wrangler` inside `upload` would
   stop on npm's "Ok to proceed?" prompt with its output captured. Step skipped when `upload = false`.
10. **Library step**: the user may type either the parent folder or the library folder itself (the one with the
    marker); the parent is saved in `config.toml` (created if missing, `parent` replaced if different).
11. **venv step is idempotent but always refreshes**: venv created only if missing; CPU torch installed only if
    `import torch` fails; `pip install -e tools/photos[ml,dev]` always runs (a no-op when satisfied, picks up new
    dependencies after a `git pull`); `nfphotos models --all` downloads face models (with a progress line), MobileCLIP
    weights and the RapidOCR models into the state folder.
12. **Launcher copy**: the final step offers (default yes) to copy `Elabora foto.cmd` into the library root when it is
    missing or different there.
13. **Health checks before a real `process`** (`health.preflight`): ML packages importable, face models present, and
    when uploading: `npx` found, `worker/node_modules/wrangler` present, `wrangler whoami` logged in. Any failure →
    Italian message + "run the installer", exit code 3, nothing touched. `whoami` failing for another reason
    (offline) only warns: the photos are still filed and the upload reports its own error. Dry runs skip them.
14. **Crashes**: any unexpected exception in `nfphotos` prints a short Italian message and appends the full traceback
    (time, arguments) to `state_dir/errori.log` (rotated to `errori.log.1` past 1 MB); an import failure in
    `__main__` (broken venv) gets the same treatment. Ctrl+C → "Interrotto." exit 130, no log.
15. Minimal footprint in files photos-index-2 also edits: `cli.py` gets the preflight call, the backup call, the
    `--all` flag and the top-level wrapper (`main` → `_main`), no change to `run_process`; new tests live in new files.
16. **Known limits.** (a) A new PC with no backup in the library starts a fresh index: pack names restart at
    `p0001`, overwriting the old packs on R2 that the phone may have cached as immutable; the first run after this
    branch creates the backup, so this only affects a PC switch before any run with this code. (b) Photos whose
    `visual` row (photos-index-2 colours, read from local packs) was never computed before a restore are retried every
    run but stay without colours, since their pack is only on R2 (none expected: every export computes them).
    (c) npm ≥ 11 skips install scripts not in `allowScripts` (esbuild, workerd); `wrangler whoami` works without them
    and `r2 object put --remote` needs neither, but an upload from a brand-new PC was not exercised here.
17. Merged origin/main with photos-index-2 (fixed `Photos Archive` name, labels, `Ultimo aggiornamento.txt`): no
    conflicts; the backup call uses the root `run_process` returns, which is now always `cfg.root`.
