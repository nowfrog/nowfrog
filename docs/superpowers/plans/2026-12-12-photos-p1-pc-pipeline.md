# Photos P1 — PC pipeline Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** One double-click on the PC turns whatever Andrea dropped into `Foto/Da elaborare` into date-named JPEGs (and videos) filed by month, indexed (concepts, faces, text, place, date) and published to R2 as thumbnail packs + manifest + embeddings the app (P2) will read.

**Architecture:** Python package `nfphotos` in `tools/photos/`, run from a private venv in `%LOCALAPPDATA%\nowfrog-photos\`. State lives in a local SQLite DB (copied to the Drive library after each run). Export writes immutable thumbnail packs plus a rewritten manifest and embedding matrix, uploaded with `wrangler r2 object put` (no new credentials). The Worker gets read-only `/photos/*` routes behind its existing auth.

**Tech Stack:** Python 3.14 (fallback 3.12 if a wheel is missing), Pillow + pillow-heif, imageio-ffmpeg, open_clip (MobileCLIP-S2, CPU torch), OpenCV YuNet + SFace (ONNX from opencv_zoo), rapidocr-onnxruntime, reverse_geocoder, pytest. Worker: Hono + vitest.

**Spec:** `docs/superpowers/specs/2026-12-12-photos-design.md`

## Global Constraints

- Library root: `G:\Il mio Drive\Foto\` (configurable in `%LOCALAPPDATA%\nowfrog-photos\config.toml`). User-facing folders are Italian: `Da elaborare/`, `Senza data/`, `YYYY/MM/`.
- File name: `YYYY-MM-DD_HHMMSS.<ext>`; clash → `_2`, `_3`, …; ext lower-case (`.jpg`, `.mov`, `.mp4`, `.png` kept as png).
- Never invent a date: no capture date → `Senza data/`, original name kept.
- HEIC is deleted only after the JPEG decodes and its EXIF DateTimeOriginal equals the source's. On any failure the HEIC stays in `Da elaborare/`.
- JPEG quality 92, EXIF (date, GPS, orientation) preserved.
- Nothing private in the repo: no photos, index, face data, real paths beyond the generic root default, no hostnames. Test fixtures are generated images.
- No photo/face leaves the PC except thumbnails/manifest/embeddings to R2 `nowfrog-backup/photos/v1/`.
- Run `bash scripts/check-secrets.sh` before every commit; commit trailer per session rules.

## Review Focus

1. iPhone Live Photo pairs (`IMG_1234.HEIC` + `IMG_1234.MOV` ≤ 3.5 s): the MOV must not become a separate "video" in the library; it is deleted (Andrea: ignore Live videos), only after the still has been filed. Test in Task 3.
2. Same photo dropped twice (or HEIC dropped after its JPEG): skipped as duplicate by source hash, file left in `Da elaborare/_Doppioni/` — never deleted. Test in Task 4.
3. Run interrupted mid-way (PC sleeps): re-running resumes; no file is lost or half-renamed (move is the last step, DB row committed after move). Test in Task 4.
4. Video `creation_time` is UTC: name uses Europe/Rome local time so it sorts with photos from the same moment. Test in Task 2.
5. Faces re-run: existing cluster ids never change when new photos arrive (names Andrea gave stay attached). Test in Task 6.

---

### Task 1: Package, venv setup, launcher

**Files:**
- Create: `tools/photos/pyproject.toml`, `tools/photos/nfphotos/__init__.py`, `tools/photos/nfphotos/config.py`, `tools/photos/nfphotos/cli.py`, `tools/photos/setup.ps1`, `tools/photos/Elabora foto.cmd`, `tools/photos/README.md`
- Test: `tools/photos/tests/test_config.py`

**Interfaces:**
- Produces: `Config(root: Path, inbox: Path, nodate: Path, dupes: Path, state_dir: Path, r2_prefix: str = "photos/v1")`; `load_config(path: Path | None = None) -> Config`; CLI `python -m nfphotos process [paths...]` (no paths → inbox), `python -m nfphotos process --dry-run`.

- [ ] Step 1: test `load_config` on a temp toml returns derived folders (`inbox == root/"Da elaborare"`, `nodate == root/"Senza data"`, `dupes == inbox/"_Doppioni"`).
- [ ] Step 2: run `pytest tools/photos/tests/test_config.py` → FAIL (module missing).
- [ ] Step 3: implement config + CLI skeleton (argparse). `setup.ps1` creates `%LOCALAPPDATA%\nowfrog-photos\venv`, `pip install -e tools/photos[ml]`, downloads YuNet/SFace ONNX into `state_dir/models`. Launcher `.cmd` runs the venv python with `%*` (drag-and-drop passes paths), then `pause`. Verify `pip install torch` works on 3.14; if not, install 3.12 with `py install 3.12` and ledger a Ruling.
- [ ] Step 4: pytest PASS; `"%LOCALAPPDATA%\nowfrog-photos\venv\Scripts\python" -m nfphotos --help` prints usage.
- [ ] Step 5: commit.

### Task 2: Capture date and naming

**Files:** Create `tools/photos/nfphotos/dates.py`, `tools/photos/nfphotos/naming.py`; Test `tests/test_dates.py`, `tests/test_naming.py`, `tests/fixtures.py` (generates JPEG/HEIC with given EXIF, tiny MP4 with given `creation_time` via imageio-ffmpeg).

**Interfaces:**
- Produces: `capture_date(path: Path) -> datetime | None` (naive local time); `target_name(dt: datetime, ext: str, taken: set[str]) -> str`; `target_dir(root: Path, dt: datetime) -> Path` (`root/YYYY/MM`).

- [ ] Step 1: tests — JPEG `DateTimeOriginal 2019:08:14 18:32:05` → `datetime(2019,8,14,18,32,5)`; HEIC same; JPEG without EXIF → `None` (file mtime is NOT used); MP4 `creation_time=2026-07-01T10:00:00Z` → `2026-07-01 12:00:00` (Europe/Rome); `target_name(dt,".JPG",{"2019-08-14_183205.jpg"}) == "2019-08-14_183205_2.jpg"`.
- [ ] Step 2: run → FAIL.
- [ ] Step 3: implement (Pillow `getexif()` + `get_ifd(0x8769)`, pillow-heif `register_heif_opener()`, ffmpeg `-i` stderr parse of `creation_time`, `zoneinfo("Europe/Rome")`).
- [ ] Step 4: PASS. Step 5: commit.

### Task 3: HEIC → JPEG and Live Photo pairs

**Files:** Create `tools/photos/nfphotos/convert.py`; Test `tests/test_convert.py`.

**Interfaces:**
- Consumes: `capture_date`.
- Produces: `heic_to_jpeg(src: Path, dst: Path) -> None` (raises `ConvertError` if verify fails; deletes nothing); `live_pairs(files: list[Path]) -> dict[Path, Path]` (HEIC/JPG → its MOV partner).

- [ ] Step 1: tests — converted JPEG opens, size equals source, EXIF date and GPS equal source, orientation tag kept; `live_pairs` pairs `IMG_1.HEIC`+`IMG_1.MOV` (2.8 s) but not `IMG_2.HEIC`+`IMG_2.MOV` (12 s).
- [ ] Step 2: FAIL. Step 3: implement (quality 92, `exif=` passthrough). Step 4: PASS. Step 5: commit.

### Task 4: Ingest pipeline (no ML yet)

**Files:** Create `tools/photos/nfphotos/store.py` (SQLite), `tools/photos/nfphotos/ingest.py`; Modify `cli.py`; Test `tests/test_ingest.py`.

**Interfaces:**
- Consumes: Tasks 1–3.
- Produces: `Store(path)` with table `photos(id TEXT PK /* sha256[:16] of final file */, src_hash TEXT UNIQUE, rel_path TEXT, taken TEXT, kind TEXT /* photo|video */, w INT, h INT, indexed INT DEFAULT 0, exported INT DEFAULT 0)`; `ingest(cfg: Config, paths: list[Path], dry_run: bool) -> Summary(processed, converted, duplicates, no_date, live, errors: list[str])`.

- [ ] Step 1: tests on a temp root — HEIC with date ends as `2019/08/2019-08-14_183205.jpg`, HEIC gone, row present; same file dropped again → moved to `_Doppioni/`, count 1; no-date PNG → `Senza data/` with original name; Live MOV deleted after its still is filed, a 12 s MOV with the same stem is kept as a video; dry-run changes nothing on disk and returns the same summary; simulated crash after convert/before move then re-run → single final file, no orphan JPEG in inbox.
- [ ] Step 2: FAIL. Step 3: implement; order per file: hash → dedupe check → convert to temp in inbox → move to target → DB commit → delete HEIC. Recurses into subfolders of the inbox, skips `_Doppioni`. Step 4: PASS. Step 5: commit.

### Task 5: Concepts, text, place

**Files:** Create `tools/photos/nfphotos/index_ml.py`; Modify `store.py` (tables `embeddings(id PK, vec BLOB /* float16[512] */)`, `ocr(id PK, text)`, `places(id PK, lat, lon, place)`), `cli.py` (`process` runs `index_pending` after ingest); Test `tests/test_index_ml.py` (marked `ml`).

**Interfaces:**
- Produces: `embed_images(paths: list[Path]) -> np.ndarray[float16, (n,512)]` (MobileCLIP-S2 `datacompdr`, L2-normalised); `embed_text(q: str) -> np.ndarray`; `ocr_text(path) -> str`; `place_name(lat, lon) -> str` ("Taormina, IT"); `index_pending(cfg, store) -> int`. Videos: frame at 1 s via ffmpeg.

- [ ] Step 1: tests — a generated image of a red square scores higher cosine with "a red square" than with "a boat"; OCR of a rendered "NOWFROG 2026" image contains "NOWFROG"; `place_name(37.85, 15.28)` contains "Taormina"; GPS read from EXIF of fixture.
- [ ] Step 2: FAIL. Step 3: implement, batches of 32, progress line per batch. Step 4: PASS (`pytest -m ml`). Step 5: commit.

### Task 6: Faces with stable clusters

**Files:** Create `tools/photos/nfphotos/faces.py`; Modify `store.py` (`faces(face_id PK, photo_id, x,y,w,h REAL /* 0–1 */, vec BLOB, cluster INT)`, `clusters(cluster PK, centroid BLOB, n INT)`); Test `tests/test_faces.py`.

**Interfaces:**
- Produces: `detect_faces(path) -> list[Face(box, vec)]` (YuNet score ≥ 0.8, min side 40 px, SFace 128-d); `assign_clusters(store, threshold=0.363) -> None` (cosine to centroid ≥ threshold joins, else new id = max+1; centroids updated incrementally; existing ids never renumbered).

- [ ] Step 1: tests with synthetic vectors — two near vectors share a cluster, a far one gets a new id; adding new faces later never changes earlier `cluster` values; detection on a fixture with no face returns `[]`.
- [ ] Step 2: FAIL. Step 3: implement; hook into `index_pending`. Step 4: PASS. Step 5: commit.

### Task 7: Export and upload

**Files:** Create `tools/photos/nfphotos/export.py`, `tools/photos/nfphotos/upload.py`; Modify `cli.py`; Test `tests/test_export.py`.

**Interfaces:**
- Produces in `state_dir/export/` then R2 `photos/v1/`:
  - `packs/p<NNNN>.bin`: concatenated JPEG thumbs, long side 400 px, q 75; a pack closes at 500 photos; packs are immutable once uploaded.
  - `manifest.json`: `{"version":1,"generated":ISO,"photos":[{"id","path" /* relative to root, forward slashes */,"taken","kind","w","h","pack","off","len","place"?,"text"?,"faces":[{"c":cluster,"b":[x,y,w,h]}]}], "clusters":[{"c","n","cover":photo_id}]}` sorted by `taken` desc.
  - `embeddings.f16`: row i = photo i of the manifest, 512 float16 little-endian.
- `upload(cfg, changed: list[Path]) -> None`: `npx wrangler r2 object put nowfrog-backup/photos/v1/<name> --file <f> --remote` from `worker/`, new packs first, manifest last.

- [ ] Step 1: tests — byte range `off/len` of every manifest entry decodes as a JPEG of that photo's aspect; embeddings file size == 1024 × len(photos); a second export after one new photo writes one new/partial pack and does not rewrite full packs; manifest contains no absolute path.
- [ ] Step 2: FAIL. Step 3: implement (upload mocked in tests via a runner injection). Step 4: PASS. Step 5: commit.

### Task 8: Worker read routes

**Files:** Create `worker/src/photos.ts`, `worker/test/photos.test.ts`; Modify `worker/src/index.ts` (`app.route("/photos", photos)` under the same auth as `/backup`).

**Interfaces:**
- Produces: `GET /photos/manifest` (JSON, `ETag`, 304 on `If-None-Match`), `GET /photos/embeddings` (binary), `GET /photos/packs/:name` (`^p\d{4}\.bin$` only, `Cache-Control: private, max-age=31536000, immutable`, supports `Range`). 404 when missing. No write routes.

- [ ] Step 1: vitest — unauthenticated 401; bad pack name 400; Range request returns 206 with exact bytes; manifest 304 with matching ETag.
- [ ] Step 2: FAIL. Step 3: implement. Step 4: `npx vitest run` all green. Step 5: commit; deploy `npx wrangler deploy` (note previous version id for rollback), verify `/photos/manifest` returns 404 (nothing uploaded) with auth, 401 without.

### Task 9: First real run

- [ ] Step 1: `setup.ps1` on this PC; copy `Elabora foto.cmd` into `G:\Il mio Drive\Foto\`.
- [ ] Step 2: dry run on Andrea's `Da elaborare/`: report counts (photos, HEIC, videos, no date, live, duplicates) and a sample of 20 old→new names; send to Andrea and wait for his OK (deletion of HEIC is irreversible).
- [ ] Step 3: real run (overnight if needed, `run_in_background`); verify: file counts match report, random 20 JPEGs open with correct dates, R2 `photos/v1/manifest.json` photo count equals DB count, `/photos/manifest` via Worker returns it.
- [ ] Step 4: copy `index.db` to `Foto/_nowfrog/index.db` (Drive backup); commit any fixes.

P2 (app Photos section: grid from packs, search with MobileCLIP text encoder on device + Italian→English query translation, people naming, favorites/albums, Drive originals via Google sign-in, send to ExploreIT/SmileAI/Social/Notes/Journal/FrogShop/share sheet) gets its own plan once P1's manifest format is live.
