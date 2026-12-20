"""Ingest: files dropped loose in the root -> root/YYYY/<date name> (or root/Senza data/).

Per file: hash -> duplicate check -> (HEIC) convert to a hidden temp JPEG in the root (a video the iPhone
can't play, with `convert_videos` on: to a hidden temp MP4) ->
journal row -> move -> photos row committed -> delete HEIC and Live MOV.
A run interrupted anywhere is resumed by the next run: the journal says which moves
completed, temp JPEGs are discarded, and no source is deleted before its result is filed.
"""
from __future__ import annotations

import os
import re
import shutil
from dataclasses import dataclass, field
from pathlib import Path

from PIL import Image

from . import ui
from .config import Config
from .convert import heic_to_jpeg, live_pairs
from .dates import MEDIA_EXTS, _heif_registered, capture_date, is_video, probe
from .driveread import Reader
from .naming import keeps_name, target_dir, target_name
from .store import Store
from .videocompat import needs_conversion, to_iphone_mp4

TMP_MARK = ".nfphotos-tmp"
HEIC_EXTS = {".heic", ".heif"}
LISTED = 50  # names listed per section of the summary


@dataclass
class Summary:
    processed: int = 0
    converted: int = 0
    duplicates: int = 0
    no_date: int = 0
    live: int = 0
    removed: int = 0  # photos deleted in the app (file gone from the library), dropped from the index
    edited: int = 0  # photos edited (or reverted) in the app whose file or thumbnail changed
    errors: list[str] = field(default_factory=list)
    renames: list[tuple[str, str]] = field(default_factory=list)
    exported: bool = False  # set by the export: the label counts below are meaningful
    labelled: int = 0  # photos with at least one tag
    colored: int = 0  # photos with dominant colours
    waiting: list[str] = field(default_factory=list)  # in the library, not delivered by Drive yet: next run
    damaged: list[str] = field(default_factory=list)  # read in full, but they do not open
    deleted: list[str] = field(default_factory=list)  # damaged ones deleted at the user's request

    def screen(self, seconds: float) -> str:
        """The end of a run on the console: only what happened."""
        from .ui import duration

        rows = [("Foto e video nuovi nelle cartelle", self.processed), ("Senza data (cartella \"Senza data\")", self.no_date),
                ("HEIC convertite in JPEG", self.converted), ("Doppioni eliminati", self.duplicates),
                ("Video Live eliminati", self.live), ("Modifiche fatte nell'app applicate", self.edited),
                ("Tolte dall'indice (cancellate nell'app)", self.removed),
                ("Foto rovinate eliminate (cestino di Drive)", len(self.deleted))]
        rows = [(t, n) for t, n in rows if n]
        out = ["", "=" * 60, f"  FINITO in {duration(seconds)}" + (f", con errori: {len(self.errors)}" if self.errors else ""),
               "=" * 60]
        out += [f"  {t:<44}{n:>6}" for t, n in rows] or ["  Niente di nuovo: era già tutto a posto."]
        if self.errors:
            out += ["", f"Errori: {len(self.errors)}", *(f"  - {e}" for e in self.errors)]
        lists = self._lists()
        return "\n".join(out + ([""] if lists else []) + lists)

    def text(self) -> str:
        lines = [
            f"Elaborati: {self.processed}",
            f"HEIC convertiti in JPEG: {self.converted}",
            f"Doppioni eliminati: {self.duplicates}",
            f"Senza data: {self.no_date}",
            f"Video Live eliminati: {self.live}",
            f"Foto rimosse: {self.removed}",
            f"Modifiche applicate: {self.edited}",
            f"Errori: {len(self.errors)}",
        ]
        if self.exported:
            lines[-1:-1] = [f"Etichette calcolate: {self.labelled}", f"Colori: {self.colored}"]
        lines += [f"  - {e}" for e in self.errors]
        lines += self._lists()
        if self.deleted:
            lines.append(f"Foto rovinate eliminate (nel cestino di Drive): {len(self.deleted)}")
        return "\n".join(lines)

    def _lists(self) -> list[str]:
        """Files that still need something."""
        lines: list[str] = []
        for title, paths in (("Da riprovare (Drive non le ha scaricate)", self.waiting), ("Foto rovinate", self.damaged)):
            if paths:
                lines += [f"{title}: {len(paths)}", *(f"  - {p}" for p in paths[:LISTED])]
                if len(paths) > LISTED:
                    lines.append(f"  … e altre {len(paths) - LISTED}")
        if self.waiting:
            lines.append("Rilancia lo script quando Drive è sincronizzato: riprova solo quelle.")
        return lines


_reader = Reader()


def sha256(path: Path) -> str:
    """Hash of the whole file; NotReady when Drive delivers only a part of it."""
    return _reader.sha256(path)


def _is_candidate(p: Path) -> bool:
    return (p.is_file() and p.suffix.lower() in MEDIA_EXTS and not p.name.startswith(".")
            and TMP_MARK not in p.name)


def _norm(p: Path) -> str:
    return os.path.normcase(os.path.abspath(p))


def _in_library(cfg: Config, p: Path) -> bool:
    """A subfolder of the root (YYYY/, Senza data/, …) or anything inside one: already in the
    library, never a source. Files lying directly in the root are not."""
    root, q = _norm(cfg.root), _norm(p)
    if not q.startswith(root + os.sep):
        return False
    return os.sep in q[len(root) + 1:] or Path(p).is_dir()


def collect(cfg: Config, paths: list[Path]) -> list[Path]:
    """Default: media files directly in the root. Dropped paths: those files/folders, except
    the root's subfolders (dropping the root itself means the default scan)."""
    paths = [Path(p) for p in paths]
    out: list[Path] = []
    if not paths or any(_norm(p) == _norm(cfg.root) for p in paths):
        out = [p for p in cfg.root.iterdir() if _is_candidate(p)]
    for p in paths:
        if _norm(p) == _norm(cfg.root) or _in_library(cfg, p):
            continue
        if p.is_dir():
            out += [f for f in p.rglob("*") if _is_candidate(f) and not _in_library(cfg, f)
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
    # Across drives: copy to a hidden temp next to the target, check, then rename into place,
    # so an interrupted copy never leaves a truncated photo under its final name.
    tmp = dst.with_name(f".{dst.name}{TMP_MARK}")
    shutil.copy2(src, tmp)
    if tmp.stat().st_size != src.stat().st_size:
        tmp.unlink()
        raise OSError(f"copia incompleta: {src} -> {dst}")
    os.rename(tmp, dst)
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


def recover(cfg: Config, store: Store) -> list[str]:
    """Finish moves a previous run completed but did not record; discard the others.
    Returns errors (one bad journal row never blocks the run)."""
    errors = []
    for p in store.pending():
        try:
            target = cfg.root / p["rel_path"]
            if target.exists() and sha256(target)[:16] == p["id"]:
                if store.find(p["src_hash"]) is None:
                    store.add_photo(p)
                else:
                    store.drop_pending(p["src"])
                src = Path(p["src"])
                if p["converted"] and src.exists():
                    src.unlink()
                if p["live"] and Path(p["live"]).exists():
                    Path(p["live"]).unlink()
            else:
                store.drop_pending(p["src"])
        except Exception as e:
            errors.append(f"{Path(p['src']).name}: ripresa non riuscita ({e})")
    for t in [*cfg.root.glob(f".*{TMP_MARK}*"), *cfg.root.glob(f"*/.*{TMP_MARK}*")]:
        try:
            t.unlink(missing_ok=True)
        except OSError as e:
            errors.append(f"{t.name}: {e}")
    return errors


def ingest(cfg: Config, paths: list[Path], dry_run: bool) -> Summary:
    if dry_run:
        store = Store(cfg.db_path, readonly=True) if cfg.db_path.exists() else Store(":memory:")
    else:
        store = Store(cfg.db_path)
    try:
        errors = recover(cfg, store) if not dry_run else []
        s = _run(cfg, store, collect(cfg, paths), dry_run)
        s.errors[:0] = errors
        return s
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

    for f in ui.track(files, lambda f: f.name, "file"):
        if f in movs:
            continue
        mov = pairs.get(f)
        tmp: Path | None = None
        try:
            sha = sha256(f)
            row = store.find(sha)
            lib = cfg.root / row["rel_path"] if row else None
            if lib is not None and lib.exists() and _norm(lib) == _norm(f):
                continue  # the library file itself
            # An edit in the app may have rewritten the library file (new date, place, rotation): still the same photo.
            same = lib is not None and lib.exists() and sha256(lib)[:16] in store.file_ids(row["id"])
            if (dry and sha in seen) or same:
                s.duplicates += 1
                if not dry:
                    f.unlink()
                if mov:
                    s.live += 1
                    if not dry:
                        mov.unlink()
                continue
            if row and not dry:
                # Its library file is gone (or now holds another photo): this copy replaces it.
                store.delete_photo(row["id"])
            dt = capture_date(f)
            heic = f.suffix.lower() in HEIC_EXTS
            vconv = None
            if cfg.convert_videos and is_video(f):
                v = needs_conversion(f)
                vconv = None if v.playable else v
            if dt is None:
                dest = cfg.nodate
                name = _unique(f.name if vconv is None else f.stem + ".mp4", taken(dest))
                final, converted = f, vconv is not None
            else:
                dest = target_dir(cfg.root, dt)
                ext = ".jpg" if heic else ".mp4" if vconv else f.suffix
                t = taken(dest)
                own = f.name if vconv is None else f.stem + ".mp4"
                name = own if keeps_name(own, dt) and own.lower() not in {x.lower() for x in t} \
                    else target_name(dt, ext, t)
                converted = heic or vconv is not None
                final = f
                if heic and not dry:
                    tmp = cfg.root / f".{f.stem}{TMP_MARK}.jpg"
                    heic_to_jpeg(f, tmp)
                    final = tmp
            if vconv is not None and not dry:
                # Verified before anything moves; the original is deleted only after the MP4 is filed.
                tmp = cfg.root / f".{f.stem}{TMP_MARK}.mp4"
                to_iphone_mp4(f, tmp, vconv)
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
