"""Ingest: files dropped loose in the root -> root/YYYY/<date name> (or root/Senza data/).

Per file: hash -> duplicate check -> (HEIC) convert to a hidden temp JPEG in the root ->
journal row -> move -> photos row committed -> delete HEIC and Live MOV.
A run interrupted anywhere is resumed by the next run: the journal says which moves
completed, temp JPEGs are discarded, and no source is deleted before its result is filed.
"""
from __future__ import annotations

import hashlib
import os
import re
import shutil
from dataclasses import dataclass, field
from pathlib import Path

from PIL import Image

from .config import Config
from .convert import heic_to_jpeg, live_pairs
from .dates import MEDIA_EXTS, _heif_registered, capture_date, is_video, probe
from .naming import keeps_name, target_dir, target_name
from .store import Store

TMP_MARK = ".nfphotos-tmp"
HEIC_EXTS = {".heic", ".heif"}


@dataclass
class Summary:
    processed: int = 0
    converted: int = 0
    duplicates: int = 0
    no_date: int = 0
    live: int = 0
    errors: list[str] = field(default_factory=list)
    renames: list[tuple[str, str]] = field(default_factory=list)

    def text(self) -> str:
        lines = [
            f"Elaborati: {self.processed}",
            f"HEIC convertiti in JPEG: {self.converted}",
            f"Doppioni eliminati: {self.duplicates}",
            f"Senza data: {self.no_date}",
            f"Video Live eliminati: {self.live}",
            f"Errori: {len(self.errors)}",
        ]
        lines += [f"  - {e}" for e in self.errors]
        return "\n".join(lines)


def sha256(path: Path) -> str:
    with open(path, "rb") as f:
        return hashlib.file_digest(f, "sha256").hexdigest()


def _is_candidate(p: Path) -> bool:
    return (p.is_file() and p.suffix.lower() in MEDIA_EXTS and not p.name.startswith(".")
            and TMP_MARK not in p.name)


def collect(cfg: Config, paths: list[Path]) -> list[Path]:
    out: list[Path] = []
    if not paths:
        out = [p for p in cfg.root.iterdir() if _is_candidate(p)]
    else:
        for p in map(Path, paths):
            if p.is_dir():
                out += [f for f in p.rglob("*") if _is_candidate(f)
                        and not any(part.startswith((".", "_")) for part in f.relative_to(p).parts[:-1])]
            elif _is_candidate(p):
                out.append(p)
    return sorted(set(out), key=lambda p: str(p).lower())


def _move(src: Path, dst: Path) -> None:
    """Move without ever overwriting; falls back to copy+verify+delete across drives."""
    dst.parent.mkdir(parents=True, exist_ok=True)
    if dst.exists():
        raise FileExistsError(dst)
    try:
        os.rename(src, dst)
        return
    except OSError:
        if dst.exists():
            raise
    shutil.copy2(src, dst)
    if dst.stat().st_size != src.stat().st_size:
        dst.unlink()
        raise OSError(f"copia incompleta: {src} -> {dst}")
    src.unlink()


_VSIZE = re.compile(r"Stream #.*Video:.*?(\d{2,5})x(\d{2,5})")
_ROT = re.compile(r"(?:rotate\s*:\s*|rotation of )(-?\d+(?:\.\d+)?)")


def media_size(path: Path) -> tuple[int, int]:
    """Displayed size (orientation/rotation applied)."""
    if is_video(path):
        info = probe(path)
        m = _VSIZE.search(info)
        if not m:
            return (0, 0)
        w, h = int(m.group(1)), int(m.group(2))
        r = _ROT.search(info)
        if r and round(abs(float(r.group(1)))) % 180 == 90:
            w, h = h, w
        return (w, h)
    _heif_registered()
    with Image.open(path) as im:
        w, h = im.size
        if im.getexif().get(0x0112) in (5, 6, 7, 8):
            w, h = h, w
    return (w, h)


def _unique(name: str, taken: set[str]) -> str:
    used = {t.lower() for t in taken}
    stem, ext = os.path.splitext(name)
    out, n = name, 2
    while out.lower() in used:
        out = f"{stem}_{n}{ext}"
        n += 1
    return out


def _listdir(d: Path) -> set[str]:
    return set(os.listdir(d)) if d.is_dir() else set()


def recover(cfg: Config, store: Store) -> None:
    """Finish moves a previous run completed but did not record; discard the others."""
    for p in store.pending():
        target = cfg.root / p["rel_path"]
        if target.exists() and sha256(target)[:16] == p["id"]:
            store.add_photo(p)
            src = Path(p["src"])
            if p["converted"] and src.exists():
                src.unlink()
            if p["live"] and Path(p["live"]).exists():
                Path(p["live"]).unlink()
        else:
            store.drop_pending(p["src"])
    for t in cfg.root.glob(f".*{TMP_MARK}*"):
        t.unlink(missing_ok=True)


def ingest(cfg: Config, paths: list[Path], dry_run: bool) -> Summary:
    if dry_run:
        store = Store(cfg.db_path, readonly=True) if cfg.db_path.exists() else Store(":memory:")
    else:
        store = Store(cfg.db_path)
    try:
        if not dry_run:
            recover(cfg, store)
        return _run(cfg, store, collect(cfg, paths), dry_run)
    finally:
        store.close()


def _run(cfg: Config, store: Store, files: list[Path], dry: bool) -> Summary:
    s = Summary()
    pairs = live_pairs(files)
    movs = set(pairs.values())
    seen: set[str] = set()  # content hashes filed in this run
    planned: dict[Path, set[str]] = {}

    def taken(d: Path) -> set[str]:
        return _listdir(d) | planned.setdefault(d, set())

    for f in files:
        if f in movs:
            continue
        mov = pairs.get(f)
        tmp: Path | None = None
        try:
            sha = sha256(f)
            row = store.find(sha)
            if sha in seen or (row and (cfg.root / row["rel_path"]).exists()):
                s.duplicates += 1
                if not dry:
                    f.unlink()
                if mov:
                    s.live += 1
                    if not dry:
                        mov.unlink()
                continue
            if row and not dry:
                store.delete_photo(row["id"])  # its library file is gone: this copy replaces it
            dt = capture_date(f)
            heic = f.suffix.lower() in HEIC_EXTS
            if dt is None:
                dest = cfg.nodate
                name = _unique(f.name, taken(dest))
                final, converted = f, False
            else:
                dest = target_dir(cfg.root, dt)
                ext = ".jpg" if heic else f.suffix
                t = taken(dest)
                name = f.name if keeps_name(f.name, dt) and f.name.lower() not in {x.lower() for x in t} \
                    else target_name(dt, ext, t)
                converted = heic
                final = f
                if heic and not dry:
                    tmp = cfg.root / f".{f.stem}{TMP_MARK}.jpg"
                    heic_to_jpeg(f, tmp)
                    final = tmp
            rel = f"{dest.relative_to(cfg.root).as_posix()}/{name}"
            w, h = media_size(final)
            planned.setdefault(dest, set()).add(name)
            seen.add(sha)
            s.renames.append((f.name, rel))
            if not dry:
                row = {
                    "src": str(f), "rel_path": rel, "src_hash": sha, "id": sha256(final)[:16],
                    "taken": dt.isoformat(timespec="seconds") if dt else None,
                    "kind": "video" if is_video(f) else "photo", "w": w, "h": h,
                    "converted": int(converted), "live": str(mov) if mov else None,
                }
                store.add_pending(row)
                _move(final, dest / name)
                tmp = None
                store.add_photo(row)
                if converted:
                    f.unlink()
                if mov:
                    mov.unlink()
            if dt is None:
                s.no_date += 1
            else:
                s.processed += 1
                s.converted += int(converted)
            if mov:
                s.live += 1
        except Exception as e:  # one bad file never stops the run
            s.errors.append(f"{f.name}: {e}")
            if tmp is not None:
                tmp.unlink(missing_ok=True)
    return s
