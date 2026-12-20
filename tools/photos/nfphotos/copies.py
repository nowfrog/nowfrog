"""Copies: the same picture filed twice from files that are not byte for byte the same.

The same shot comes back from another export (phone, cloud, messages) with other metadata or another compression, so
its hash differs and the exact-duplicate check lets it in. Two photos are copies when they have the same displayed size
and show the same picture; two videos when they have the same shape and length and match at five moments (one may be a
smaller export). The real files are compared. Both dated, they must be of the same second; one may have lost its date.
Shots of a burst and edited versions differ and stay.

One stays: the edited one if any, else the one with most pixels, then the largest file. It gets the date and position
only the copy had. What the user gave the copy in the app (favorite, title, albums) is on the phone under its id: the manifest's `merged` says which photo took its place.
"""
from __future__ import annotations

import io
import subprocess
from collections import defaultdict
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps

from . import ui
from .config import Config
from .dates import ffmpeg_exe, video_duration
from .driveread import NotReady, Reader
from .naming import target_dir, target_name
from .store import Store

LIKELY = 0.95  # embeddings at least this alike are worth comparing
LIKELY_VIDEO = 0.93
SAME_LENGTH = 0.25  # seconds
MOMENTS = (0.1, 0.3, 0.5, 0.7, 0.9)
FILM_ALIKE = 0.95  # correlation of each moment
SIDE = 1024
# Of 255, measured on real pairs: another compression moves single points by up to 90 and 8 x 8 blocks by about 50;
# a shot where anything moved has a block off by 100 or more. In doubt both stay.
MAX_DIFF, BLOCK_DIFF, MEAN_DIFF = 90, 50.0, 7.0


@dataclass
class Merged:
    paths: list[str] = field(default_factory=list)
    errors: list[str] = field(default_factory=list)
    freed: int = 0


def picture(data: bytes) -> tuple[tuple[int, int], np.ndarray] | None:
    """(displayed size, the picture reduced), or None when it does not open whole."""
    try:
        with Image.open(io.BytesIO(data)) as im:
            im.load()
            im = ImageOps.exif_transpose(im).convert("RGB")
        size = im.size
        im.thumbnail((SIDE, SIDE), Image.BOX, reducing_gap=None)
        return size, np.asarray(im, dtype=np.int16)
    except (OSError, SyntaxError, ValueError):
        return None


def same_picture(a, b) -> bool:
    if a is None or b is None or a[0] != b[0]:
        return False
    d = np.abs(a[1] - b[1]).max(axis=2)
    h, w = d.shape[0] // 8 * 8, d.shape[1] // 8 * 8
    block = d[:h, :w].reshape(h // 8, 8, w // 8, 8).mean(axis=(1, 3)).max() if h and w else d.max()
    return int(d.max()) <= MAX_DIFF and float(block) <= BLOCK_DIFF and float(d.mean()) <= MEAN_DIFF


def film(path: Path, length: float) -> list | None:
    """The video at five moments, small and grey, or None when one can't be read."""
    out = []
    for at in MOMENTS:
        r = subprocess.run([ffmpeg_exe(), "-v", "error", "-ss", f"{length * at:.3f}", "-i", str(path), "-frames:v", "1",
                            "-vf", "scale=64:64:flags=area,format=gray", "-f", "rawvideo", "-"],
                           capture_output=True, timeout=180)
        if len(r.stdout) < 64 * 64:
            return None
        out.append(np.frombuffer(r.stdout[:64 * 64], dtype=np.uint8).astype(np.float32))
    return out


def _film(reader: Reader, path: Path, length: float) -> list | None:
    """film(), with a second try once Drive has delivered the whole video: reading pieces of it there can be too slow."""
    try:
        return film(path, length)
    except subprocess.TimeoutExpired:
        reader.sha256(path)
    try:
        return film(path, length)
    except subprocess.TimeoutExpired as e:
        raise NotReady("Drive is too slow, it will be compared next time") from e


def same_film(a, b) -> bool:
    """Every moment matches. Compared by shape, not brightness: one export may be HDR and the other not."""
    if a is None or b is None:
        return False
    return all(_alike(x, y) for x, y in zip(a, b))


def _alike(x, y) -> bool:
    sx, sy = float(x.std()), float(y.std())
    if sx < 2 or sy < 2:  # a plain frame (black, white) says nothing but its brightness
        return sx < 2 and sy < 2 and abs(float(x.mean()) - float(y.mean())) < 25
    return float(np.corrcoef(x, y)[0, 1]) >= FILM_ALIKE


def _unit(v):
    v = np.asarray(v, dtype=np.float32)
    n = float(np.linalg.norm(v))
    return v / n if n else v


def _same_shape(a: dict, b: dict) -> bool:
    if not (a["w"] and a["h"] and b["w"] and b["h"]):
        return False
    return abs(a["w"] / a["h"] - b["w"] / b["h"]) < 0.02


def _dates_agree(a: dict, b: dict) -> bool:
    """The same second, or a date one of the two exports lost."""
    return not (a["taken"] and b["taken"]) or a["taken"][:19] == b["taken"][:19]


def _candidates(a: dict, b: dict) -> bool:
    if not _dates_agree(a, b):
        return False
    if a["kind"] == "video":
        return _same_shape(a, b) and abs(a["duration"] - b["duration"]) <= SAME_LENGTH
    return (a["w"], a["h"]) == (b["w"], b["h"])


def likely(store: Store) -> list[list[dict]]:
    """Groups of photos (and of videos) that look like copies from the index alone (no file is read)."""
    known, out = store.different_pairs(), []
    for kind, alike in (("photo", LIKELY), ("video", LIKELY_VIDEO)):
        rows, vecs = [], []
        for r in store.all_photos():
            if r["kind"] != kind or r["indexed"] != 1 or (v := store.embedding(r["id"])) is None:
                continue
            if kind == "video":
                vis = store.visual(r["id"])
                if not vis or vis["duration"] is None:
                    continue
                r["duration"] = vis["duration"]
            rows.append(r)
            vecs.append(_unit(v))
        if len(rows) < 2:
            continue
        m, group = np.stack(vecs), list(range(len(rows)))

        def top(i):
            while group[i] != i:
                i = group[i]
            return i

        for i in range(len(rows) - 1):
            for j in np.nonzero(m[i + 1:] @ m[i] >= alike)[0] + i + 1:
                x, y = rows[i], rows[int(j)]
                if _candidates(x, y) and frozenset((x["id"], y["id"])) not in known:
                    group[top(int(j))] = top(i)
        found = defaultdict(list)
        for i, r in enumerate(rows):
            found[top(i)].append(r)
        out += [g for g in found.values() if len(g) > 1]
    return out


def count(groups: list[list[dict]]) -> int:
    return sum(len(g) - 1 for g in groups)


def _give_date(cfg: Config, store: Store, keep: dict, taken: str) -> None:
    """The photo that stays had lost its date: it gets the copy's, and moves from "Senza data" to its year."""
    from .ingest import _listdir, _move

    dt = datetime.fromisoformat(taken)
    dest = target_dir(cfg.root, dt)
    name = target_name(dt, Path(keep["rel_path"]).suffix, _listdir(dest))
    rel = f"{dest.relative_to(cfg.root).as_posix()}/{name}"
    src = cfg.root / keep["rel_path"]
    # Journalled like a new photo, so an interrupted run finishes it (ingest.recover).
    store.add_pending({**{k: keep[k] for k in ("id", "src_hash", "kind", "w", "h")}, "src": str(src), "rel_path": rel,
                       "taken": taken, "converted": 0, "live": None})
    try:
        _move(src, dest / name)
    except OSError:
        store.drop_pending(str(src))
        raise
    store.update_photo_file(keep["id"], rel, taken, keep["w"], keep["h"])
    store.drop_pending(str(src))
    keep["rel_path"], keep["taken"] = rel, taken


def merge_into(cfg: Config, store: Store, old: dict, keep: dict) -> None:
    """Deletes the copy `old` (its file goes to the Drive trash); `keep` takes its place everywhere."""
    if old["taken"] and not keep["taken"]:
        _give_date(cfg, store, keep, old["taken"])
    store.add_merged(old["id"], keep["id"])  # first: if the run stops here, nothing given to the copy is lost
    try:
        (cfg.root / old["rel_path"]).unlink(missing_ok=True)
    except OSError:
        store.drop_merged(old["id"])
        raise
    store.delete_photo(old["id"])


def _size(cfg: Config, r: dict) -> int:
    try:
        return (cfg.root / r["rel_path"]).stat().st_size
    except OSError:
        return 0


def _quality(r: dict, size: int) -> tuple[int, int]:
    return ((r["w"] or 0) * (r["h"] or 0), size)


def delete_copies(cfg: Config, store: Store, groups: list[list[dict]], reader: Reader | None = None) -> Merged:
    reader, out, edited = reader or Reader(), Merged(), set(store.edit_rows())
    todo = []
    for n, g in enumerate(groups):
        sizes = {r["id"]: _size(cfg, r) for r in g}
        for r in sorted(g, key=lambda r: (r["id"] in edited, _quality(r, sizes[r["id"]])), reverse=True):
            todo.append((n, r, sizes[r["id"]]))
    kept: list[tuple[dict, object]] = []
    current = None
    for n, r, size in ui.track(todo, lambda t: t[1]["rel_path"], "photos and videos compared"):
        if n != current:
            current, kept = n, []
        path = cfg.root / r["rel_path"]
        try:
            if r["kind"] == "video":
                look, same = _film(reader, path, r["duration"]), same_film
            else:
                look, same = picture(reader.read(path)), same_picture
            if look is None:
                continue
            twin = None
            for k, klook in kept:
                if not _candidates(r, k):
                    continue
                if same(look, klook):
                    twin = k
                    break
                store.add_different(r["id"], k["id"])
            # An edited photo stays as it is: never deleted, never moved.
            if twin is None or r["id"] in edited or (twin["id"] in edited and r["taken"] and not twin["taken"]):
                kept.append((r, look))
                continue
            rel = r["rel_path"]
            merge_into(cfg, store, r, twin)
            out.paths.append(rel)
            out.freed += size
        except NotReady as e:
            out.errors.append(f"{r['rel_path']}: not compared ({e})")
        except OSError as e:
            out.errors.append(f"{r['rel_path']}: not deleted ({e})")
        except Exception as e:  # one bad file never stops the run: what was deleted must still be published
            store.db.rollback()
            out.errors.append(f"{r['rel_path']}: not compared ({e})")
    if out.paths:
        store.recount_clusters()
    return out


def filed_copy(cfg: Config, store: Store, path: Path, new: dict, reader: Reader) -> dict | None:
    """The photo or video of the library taken in the same second that shows the same as a new file."""
    rows = [r for r in store.taken_at(new["taken"], new["kind"]) if (cfg.root / r["rel_path"]).exists()]
    if not rows:
        return None
    if new["kind"] == "video":
        length = video_duration(path)
        look = _film(reader, path, length) if length else None
        for r in rows:
            have = video_duration(cfg.root / r["rel_path"])
            if look is not None and have and _same_shape(new, r) and abs(have - length) <= SAME_LENGTH \
                    and same_film(look, _film(reader, cfg.root / r["rel_path"], have)):
                return r
        return None
    look = picture(reader.read(path))
    if look is None:
        return None
    return next((r for r in rows if same_picture(look, picture(reader.read(cfg.root / r["rel_path"])))), None)


def better(cfg: Config, new: dict, size: int, have: dict) -> bool:
    return _quality(new, size) > _quality(have, _size(cfg, have))


def ask(n: int, read=input) -> bool:
    """The question at the end of a run. Enter keeps everything."""
    print(f"\nLikely copies in the library: {n} (same photo or video, saved more than once).")
    print("Each one is compared with the real file before it is deleted; the best version always stays.")
    print("Deleted copies stay in the Google Drive trash for 30 days. This can take a while the first time.")
    print("  1 = compare and delete the copies")
    print("  Enter = keep them")
    try:
        return read("Choice: ").strip() == "1"
    except EOFError:
        return False
