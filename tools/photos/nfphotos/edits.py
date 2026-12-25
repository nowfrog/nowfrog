"""Photo edits made in the app, applied to the library by `process`.

The app writes `<library>/.nowfrog/edits/<photoId>.json` (and, for a visual edit, `<photoId>.jpg`, a full-size
render). Format (v1): {"v":1, "id", "path", "updated", "metaVersion", "date": "YYYY-MM-DDTHH:MM:SS" (local wall
time) | null, "location": {"lat","lon"} | null, "rotate": 0|90|180|270 (clockwise), "render": "<id>.jpg" | null,
"recipe", "videoTrim", "originalDate", "originalLocation"}. The app's files are only read, never written.

Per json whose metaVersion is newer than the one applied (index.db `edits`):
- The first time the file must change, an untouched copy of it is kept in `.nowfrog/originals/<id><ext>`. Every
  later edit is built from that copy, so null fields mean "as the original" (a revert is exact) and nothing piles up.
- date: EXIF DateTimeOriginal/DateTimeDigitized (+ XMP dates) for JPEG/PNG, QuickTime creation dates for videos
  (ffmpeg stream copy, no re-encode); the file is renamed and moved like a new photo (`YYYY/YYYY-MM-DD_HHMMSS.ext`,
  `_2` on clashes); back to its first path when the date returns to the original.
- location: EXIF GPS / QuickTime ISO 6709 location.
- rotate (only without a render): EXIF Orientation composed with the original's, or the video display matrix.
  The compressed pixels are never touched (checked byte for byte before the file is replaced).
- The photo keeps its id (sha256[:16] of the file as first filed): rows keyed by id (faces, labels, embeddings)
  and the app's favorites/albums/titles stay attached. index.db remembers the edited file's hash, so the same photo
  dropped in again is still a duplicate.
- A render (or a rotation) makes the thumbnail, colours, labels, embedding, text and faces come from the new pixels.
When the json disappears (Revert in the app) the untouched copy goes back in place, at its first path, and the
thumbnail and index are made again from it. A photo whose file left the library takes its edit state with it.

Replacing a library file is journaled (edits.moving_*): a run interrupted mid-way is finished by the next one.
"""
from __future__ import annotations

import json
import math
import os
import re
import shutil
import subprocess
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path

from .config import Config
from .dates import LOCAL_TZ, _MIN_YEAR, ffmpeg_exe, image_date, is_video, probe, video_date, video_duration
from .exifedit import compose_orientation, orientation_of, with_metadata
from .ingest import TMP_MARK, _listdir, _unique, media_size, sha256
from .naming import keeps_name, target_dir, target_name
from .store import Store

STATE_DIR = ".nowfrog"
EDITS = "edits"
ORIGINALS = "originals"
ROTATIONS = (0, 90, 180, 270)
IMAGE_EDITABLE = {".jpg", ".jpeg", ".png"}
VIDEO_EDITABLE = {".mov", ".mp4", ".m4v"}
_ID = re.compile(r"^[0-9a-f]{16}$")


class EditError(RuntimeError):
    pass


def edits_dir(cfg: Config) -> Path:
    return cfg.root / STATE_DIR / EDITS


def originals_dir(cfg: Config) -> Path:
    return cfg.root / STATE_DIR / ORIGINALS


def render_paths(cfg: Config, store: Store) -> dict[str, Path]:
    """id -> the app's render, for photos whose thumbnail and index come from it."""
    d = edits_dir(cfg)
    return {pid: d / name for pid, name in store.renders().items()}


# ---- the app's json ---------------------------------------------------------------------------------

@dataclass(frozen=True)
class Edit:
    id: str
    meta: int
    date: datetime | None
    location: tuple[float, float] | None
    rotate: int
    render: str | None
    updated: str


def _num(v) -> float:
    if isinstance(v, bool) or not isinstance(v, (int, float)) or not math.isfinite(v):
        raise ValueError("invalid coordinates")
    return float(v)


def parse_edit(path: Path) -> Edit:
    """The json at `path`, checked. Raises ValueError (with the reason) when it is not usable."""
    data = json.loads(Path(path).read_text(encoding="utf-8-sig"))
    if not isinstance(data, dict) or data.get("v") != 1:
        raise ValueError("unsupported version")
    pid = data.get("id")
    if not isinstance(pid, str) or not _ID.match(pid) or pid != Path(path).stem:
        raise ValueError("invalid id")
    meta = data.get("metaVersion")
    if isinstance(meta, bool) or not isinstance(meta, int) or meta < 0:
        raise ValueError("invalid metaVersion")
    date = None
    if data.get("date") is not None:
        if not isinstance(data["date"], str):
            raise ValueError("invalid date")
        date = datetime.fromisoformat(data["date"]).replace(tzinfo=None, microsecond=0)  # local wall time
        if date.year < _MIN_YEAR or date.year > 2200:
            raise ValueError("invalid date")
    loc = None
    if data.get("location") is not None:
        l = data["location"]
        if not isinstance(l, dict):
            raise ValueError("invalid place")
        lat, lon = _num(l.get("lat")), _num(l.get("lon"))
        if not (-90 <= lat <= 90 and -180 <= lon <= 180) or (lat == 0 and lon == 0):
            raise ValueError("invalid place")
        loc = (lat, lon)
    rotate = data.get("rotate", 0) or 0
    if isinstance(rotate, bool) or rotate not in ROTATIONS:
        raise ValueError("invalid rotation")
    render = data.get("render")
    if render is not None and render != f"{pid}.jpg":
        raise ValueError("invalid render")
    updated = data.get("updated")
    return Edit(pid, meta, date, loc, int(rotate), render, updated if isinstance(updated, str) else "")


def read_edits(cfg: Config, log=None) -> tuple[dict[str, Edit], set[str], bool]:
    """(valid edits by id, ids whose json is unreadable, whether the edits folder exists)."""
    d = edits_dir(cfg)
    if not d.is_dir():
        return {}, set(), False
    good, bad = {}, set()
    for p in sorted(d.glob("*.json")):
        if p.name.startswith("."):
            continue
        try:
            e = parse_edit(p)
        except (OSError, ValueError, UnicodeDecodeError) as ex:
            bad.add(p.stem)
            if log:
                log(f"edit ignored: {p.name} ({ex})")
            continue
        good[e.id] = e
    return good, bad, True


# ---- applying ---------------------------------------------------------------------------------------

@dataclass
class EditsResult:
    changed: int = 0  # photos whose file or thumbnail changed
    pending: int = 0  # dry run: edits that would be applied or reverted
    errors: list[str] = field(default_factory=list)
    renames: list[tuple[str, str]] = field(default_factory=list)


def apply_edits(cfg: Config, store: Store, dry_run: bool = False, log=None, say=print) -> EditsResult:
    """Apply new edits, revert the ones whose json is gone, forget the ones of photos that left the library."""
    from . import health

    log = log or (lambda text: health.log_line(cfg.state_dir, text))
    res = EditsResult()
    specs, bad, present = read_edits(cfg, log)
    if bad:
        say(f"Warning: {len(bad)} unreadable edits ignored (details in errori.log).")
    rows = store.edit_rows()
    if not specs and not rows:
        return res
    trashed = {g["id"] for g in store.gone()}
    if not dry_run:
        _finish_moves(cfg, store, rows)
        _clean_tmp(cfg)
        rows = store.edit_rows()
    photos = {r["id"]: r for r in store.all_photos()}
    reindexed = False
    for pid, e in rows.items():
        # The photo was deleted: its edit state goes with it, once it can't be restored any more.
        if pid not in photos and pid not in trashed and not dry_run:
            _forget(cfg, store, e)
    for pid, spec in specs.items():
        r = photos.get(pid)
        if r is None:
            continue  # a photo deleted in the app (or not filed yet): nothing to edit
        e = rows.get(pid)
        if dry_run:
            if e is None or spec.meta > e["applied_meta"] or spec.meta != e["json_meta"]:
                res.pending += 1
            continue
        try:
            changed, re_ = _apply_one(cfg, store, r, e, spec, res)
        except Exception as ex:  # one bad edit never stops the run
            res.errors.append(f"{r['rel_path']}: edit not applied ({ex})")
            continue
        res.changed += int(changed)
        reindexed |= re_
    gone = [e for pid, e in rows.items() if pid in photos and pid not in specs and pid not in bad]
    if gone and not present:
        say("Warning: edits folder (.nowfrog/edits) not found: no edit was undone.")
        gone = []
    for e in gone:
        if dry_run:
            res.pending += 1
            continue
        try:
            changed, re_ = _revert(cfg, store, photos[e["id"]], e, res)
            res.changed += int(changed)
            reindexed |= re_
        except Exception as ex:
            res.errors.append(f"{photos[e['id']]['rel_path']}: could not restore the original ({ex})")
    if reindexed:
        store.recount_clusters()
    return res


def _apply_one(cfg: Config, store: Store, r: dict, e: dict | None, spec: Edit, res: EditsResult) -> tuple[bool, bool]:
    pid = r["id"]
    if e is None:
        store.add_edit_row(pid, r["rel_path"], r["taken"])
        e = store.edit_row(pid)
    changed = False
    if spec.meta > e["applied_meta"]:
        changed = _apply_meta(cfg, store, r, e, spec, res)
        store.update_edit(pid, applied_meta=spec.meta)
        e = store.edit_row(pid)
    render = edits_dir(cfg) / spec.render if spec.render else None
    if render is not None and not render.is_file():
        render = None  # not synced yet: the next run picks it up
    if render is not None:
        sig = f"r:{spec.updated}:{render.stat().st_size}"
    else:
        sig = f"o:{e['rotate']}" if e["rotate"] else None
    reindex = sig != e["pix_sig"]
    if reindex:
        store.reset_index(pid)
        changed = True
    store.update_edit(pid, json_meta=spec.meta, render=render.name if render else None, pix_sig=sig)
    return changed, reindex


def _taken_dt(s: str | None) -> datetime | None:
    try:
        return datetime.fromisoformat(s) if s else None
    except ValueError:
        return None


def _apply_meta(cfg: Config, store: Store, r: dict, e: dict, spec: Edit, res: EditsResult) -> bool:
    """Make the library file match the json's date, location and rotation (None/0: as the original)."""
    date = spec.date
    if date is not None and date == _taken_dt(e["orig_taken"]):
        date = None  # back to the original date (and name)
    gps = spec.location
    rot = 0 if spec.render else spec.rotate
    if date is None and gps is None and rot == 0:
        if e["pristine"]:
            _restore_pristine(cfg, store, r, e, res)
            return True
        if r["rel_path"] != e["orig_rel"]:
            raise EditError("file moved but the copy of the original is missing")
        return False
    ext = Path(r["rel_path"]).suffix.lower()
    video = is_video(Path(r["rel_path"]))
    if ext not in (VIDEO_EDITABLE if video else IMAGE_EDITABLE):
        raise EditError(f"date, place and rotation cannot be changed for files {ext}")
    src = _ensure_pristine(cfg, store, r, e)
    e = store.edit_row(r["id"])
    new_rel = _target(cfg, r, e, date, ext)
    dst = cfg.root / new_rel
    tmp = dst.with_name(f".{dst.stem}{TMP_MARK}{dst.suffix}")
    dst.parent.mkdir(parents=True, exist_ok=True)
    try:
        if video:
            _write_video(src, tmp, date, gps, rot)
        else:
            data = src.read_bytes()
            orient = compose_orientation(orientation_of(data), rot) if rot else None
            tmp.write_bytes(with_metadata(data, date, gps, orient))
            if orient is not None and orientation_of(tmp.read_bytes()) != orient:
                raise EditError("orientation not written")
        _verify(src, tmp, date, gps, video)
        taken = date.isoformat(timespec="seconds") if date else e["orig_taken"]
        _commit(cfg, store, r, tmp, new_rel, sha256(tmp)[:16], taken, res)
    finally:
        tmp.unlink(missing_ok=True)
    store.update_edit(r["id"], rotate=rot)
    _refresh_place(cfg, store, r["id"])
    return True


def _target(cfg: Config, r: dict, e: dict, date: datetime | None, ext: str) -> str:
    """Library path for the edited file: dated name in the year folder, or back to the first path."""
    cur = r["rel_path"]
    cur_dir, cur_name = cur.rsplit("/", 1)
    if date is None:
        orig = e["orig_rel"]
        if cur == orig or not (cfg.root / orig).exists():
            return orig
        d, name = orig.rsplit("/", 1)
        return f"{d}/{_unique(name, _listdir(cfg.root / d))}"
    dest = target_dir(cfg.root, date)
    dest_rel = dest.relative_to(cfg.root).as_posix()
    if cur_dir == dest_rel and keeps_name(cur_name, date):
        return cur
    taken = _listdir(dest) - ({cur_name} if cur_dir == dest_rel else set())
    return f"{dest_rel}/{target_name(date, ext, taken)}"


def _ensure_pristine(cfg: Config, store: Store, r: dict, e: dict) -> Path:
    """The untouched copy of the original (made now, from the library file, the first time)."""
    d = originals_dir(cfg)
    if e["pristine"]:
        p = d / e["pristine"]
        if not p.is_file():
            raise EditError(f"copy of the original missing ({STATE_DIR}/{ORIGINALS}/{e['pristine']})")
        return p
    if e["file_hash"] or r["rel_path"] != e["orig_rel"]:
        raise EditError("file already edited but the copy of the original is missing")
    src = cfg.root / r["rel_path"]
    h = sha256(src)[:16]
    name = f"{r['id']}{Path(r['rel_path']).suffix.lower()}"
    d.mkdir(parents=True, exist_ok=True)
    dst, tmp = d / name, d / f".{name}{TMP_MARK}"
    shutil.copy2(src, tmp)
    if sha256(tmp)[:16] != h:
        tmp.unlink(missing_ok=True)
        raise EditError("could not copy the original")
    os.replace(tmp, dst)
    store.update_edit(r["id"], pristine=name, pristine_hash=h)
    return dst


def _verify(src: Path, out: Path, date: datetime | None, gps: tuple[float, float] | None, video: bool) -> None:
    """The written file says what was asked (and, where nothing was asked, what the original says)."""
    from .convert import read_gps

    if video:
        a, b = probe(src), probe(out)
        da, db = video_duration(src, a), video_duration(out, b)
        if da is not None and (db is None or abs(da - db) > 0.2):
            raise EditError("video rewritten with a different length")
        if video_date(out, b) != (date or video_date(src, a)):
            raise EditError("date not written to the video")
        from .index_ml import video_gps

        got, want = video_gps(b), gps or video_gps(a)
    else:
        if image_date(out) != (date or image_date(src)):
            raise EditError("date not written")
        got, want = read_gps(out), gps or read_gps(src)
    if (got is None) != (want is None) or (got and (abs(got[0] - want[0]) > 1e-4 or abs(got[1] - want[1]) > 1e-4)):
        raise EditError("place not written")


def _commit(cfg: Config, store: Store, r: dict, tmp: Path, new_rel: str, new_hash: str, taken: str | None,
            res: EditsResult, file_hash: str | None = "same") -> None:
    """Put `tmp` in the library at `new_rel` (replacing the photo's file), journaled."""
    pid, old_rel = r["id"], r["rel_path"]
    dst = cfg.root / new_rel
    if new_rel != old_rel and dst.exists():
        raise EditError(f"{new_rel} already exists")
    store.update_edit(pid, moving_rel=new_rel, moving_hash=new_hash, moving_old=old_rel)
    os.replace(tmp, dst)
    w, h = media_size(dst)
    store.update_photo_file(pid, new_rel, taken, w, h)
    store.update_edit(pid, file_hash=new_hash if file_hash == "same" else file_hash, moving_rel=None, moving_hash=None)
    if new_rel != old_rel:
        (cfg.root / old_rel).unlink(missing_ok=True)
        res.renames.append((old_rel, new_rel))
        print(f"  {old_rel}  ->  {new_rel}", flush=True)
    store.update_edit(pid, moving_old=None)
    r.update(rel_path=new_rel, taken=taken, w=w, h=h)


def _restore_pristine(cfg: Config, store: Store, r: dict, e: dict, res: EditsResult) -> None:
    """The untouched original back in the library, at its first path (when free)."""
    p = originals_dir(cfg) / e["pristine"]
    if not p.is_file():
        raise EditError(f"copy of the original missing ({STATE_DIR}/{ORIGINALS}/{e['pristine']})")
    new_rel = _target(cfg, r, e, None, Path(r["rel_path"]).suffix.lower())
    dst = cfg.root / new_rel
    tmp = dst.with_name(f".{dst.stem}{TMP_MARK}{dst.suffix}")
    dst.parent.mkdir(parents=True, exist_ok=True)
    try:
        shutil.copy2(p, tmp)
        if sha256(tmp)[:16] != e["pristine_hash"]:
            raise EditError("copy of the original differs from the saved one")
        _commit(cfg, store, r, tmp, new_rel, e["pristine_hash"], e["orig_taken"], res, file_hash=None)
    finally:
        tmp.unlink(missing_ok=True)
    p.unlink(missing_ok=True)
    store.update_edit(r["id"], pristine=None, pristine_hash=None, rotate=0)
    _refresh_place(cfg, store, r["id"])


def _revert(cfg: Config, store: Store, r: dict, e: dict, res: EditsResult) -> tuple[bool, bool]:
    """The json is gone: the photo goes back to its original. Returns (anything changed, indexed again)."""
    if e["pristine"]:
        _restore_pristine(cfg, store, r, e, res)
    reindex = e["pix_sig"] is not None
    if reindex:
        store.reset_index(r["id"])
    store.delete_edit(r["id"])
    return bool(e["pristine"] or reindex or e["json_meta"] is not None), reindex


def _forget(cfg: Config, store: Store, e: dict) -> None:
    """A deleted photo: its untouched copy goes to the Drive trash with it, its row goes."""
    if e["pristine"]:
        try:
            (originals_dir(cfg) / e["pristine"]).unlink(missing_ok=True)
        except OSError:
            return  # retried next run
    store.delete_edit(e["id"])


def _finish_moves(cfg: Config, store: Store, rows: dict[str, dict]) -> None:
    """Finish file replacements an interrupted run left half done (see _commit)."""
    for pid, e in rows.items():
        r = store.photo(pid)
        if r is None:
            continue
        if e["moving_rel"]:
            new = cfg.root / e["moving_rel"]
            if new.exists() and sha256(new)[:16] == e["moving_hash"]:
                w, h = media_size(new)
                fh = None if e["moving_hash"] == e["pristine_hash"] else e["moving_hash"]
                store.update_photo_file(pid, e["moving_rel"], r["taken"], w, h)
                # applied_meta is not advanced: the edit is applied again, now in place, and sets the date
                store.update_edit(pid, file_hash=fh, moving_rel=None, moving_hash=None)
                r = store.photo(pid)
            else:
                store.update_edit(pid, moving_rel=None, moving_hash=None, moving_old=None)
                continue
        if e["moving_old"] and e["moving_old"] != r["rel_path"]:
            (cfg.root / e["moving_old"]).unlink(missing_ok=True)
        if e["moving_old"]:
            store.update_edit(pid, moving_old=None)


def _clean_tmp(cfg: Config) -> None:
    d = originals_dir(cfg)
    if d.is_dir():
        for t in d.glob(f".*{TMP_MARK}*"):
            t.unlink(missing_ok=True)


def _refresh_place(cfg: Config, store: Store, pid: str) -> None:
    """Position read again from the edited file (the place name is filled in at the next index)."""
    from .convert import read_gps

    r = store.photo(pid)
    path = cfg.root / r["rel_path"]
    if r["kind"] == "video":
        from .index_ml import video_gps

        gps = video_gps(probe(path))
    else:
        gps = read_gps(path)
    old = store.place(pid)
    if gps is None and old is None:
        return
    if gps and old and abs(old["lat"] - gps[0]) < 1e-7 and abs(old["lon"] - gps[1]) < 1e-7:
        return
    store.set_place(pid, gps)


# ---- videos -----------------------------------------------------------------------------------------

_DISPLAY_ROT = re.compile(r"(?:rotate\s*:\s*|rotation of )(-?\d+(?:\.\d+)?)")


def _video_rotation_cw(info: str) -> int:
    m = _DISPLAY_ROT.search(info)
    if not m:
        return 0
    v = float(m.group(1))
    # ffmpeg prints the display matrix angle counter-clockwise ("rotation of -90.00 degrees" = 90 clockwise)
    return int(round(-v if "rotation of" in m.group(0) else v)) % 360


def _write_video(src: Path, dst: Path, date: datetime | None, gps: tuple[float, float] | None, rot: int) -> None:
    """Copy of `src` with new QuickTime metadata, streams copied as they are (no re-encode)."""
    meta = []
    if date is not None:
        local = date.replace(tzinfo=LOCAL_TZ)
        utc = local.astimezone(timezone.utc)
        meta += ["-metadata", f"creation_time={utc:%Y-%m-%dT%H:%M:%S}.000000Z",
                 "-metadata", f"com.apple.quicktime.creationdate={local:%Y-%m-%dT%H:%M:%S%z}"]
    if gps is not None:
        iso = f"{gps[0]:+08.4f}{gps[1]:+09.4f}/"
        meta += ["-metadata", f"location={iso}", "-metadata", f"com.apple.quicktime.location.ISO6709={iso}"]
    pre = []
    if rot:
        cw = (_video_rotation_cw(probe(src)) + rot) % 360
        pre = ["-display_rotation:v:0", str((-cw) % 360)]  # ffmpeg takes it counter-clockwise
    base = [ffmpeg_exe(), "-v", "error", "-y", *pre, "-i", str(src)]
    tail = ["-c", "copy", "-map_metadata", "0", "-movflags", "use_metadata_tags", *meta, str(dst)]
    err = ""
    # Every stream first; Apple's timed-metadata tracks cannot always be written back, then video + audio only.
    for maps in (["-map", "0"], ["-map", "0:v", "-map", "0:a?"]):
        r = subprocess.run([*base, *maps, *tail], capture_output=True, timeout=1800)
        if r.returncode == 0 and dst.is_file():
            return
        err = r.stderr.decode("utf-8", "replace").strip().splitlines()[-1:] or [""]
        err = err[0]
        dst.unlink(missing_ok=True)
    raise EditError(f"ffmpeg: {err}")
