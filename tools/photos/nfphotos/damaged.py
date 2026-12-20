"""Damaged photos (read in full, but cut short or broken): which have an intact copy, and deleting them.

The library is a Drive folder: a file deleted here goes to the Google Drive trash, where it stays 30 days.
A damaged photo is usually an interrupted copy, filed as `name_2.jpg` next to the whole `name.jpg`.
Every file is read again just before it is deleted: one that opens now, or that Drive does not deliver, stays.
"""
from __future__ import annotations

import io
import re
from dataclasses import dataclass, field

from PIL import Image, ImageChops, ImageFile, ImageStat

from . import ui
from .config import Config
from .dates import probe
from .driveread import NotReady, Reader, readable
from .store import Store

COPIES, ALL = "copies", "all"
_NAME = re.compile(r"(.+?)(?:_\d{1,2})?(\.\w+)$")
_SAME = 1.5  # mean difference per channel (0-255) under which the readable part is the same picture


@dataclass
class Deleted:
    paths: list[str] = field(default_factory=list)
    errors: list[str] = field(default_factory=list)


def _whole(data: bytes) -> Image.Image | None:
    try:
        with Image.open(io.BytesIO(data)) as im:
            im.load()
            return im.convert("RGB")
    except (OSError, SyntaxError, ValueError):
        return None


def _partial(data: bytes) -> Image.Image | None:
    before = ImageFile.LOAD_TRUNCATED_IMAGES
    ImageFile.LOAD_TRUNCATED_IMAGES = True
    try:
        return _whole(data)
    finally:
        ImageFile.LOAD_TRUNCATED_IMAGES = before


def _same_top(whole: Image.Image, cut: Image.Image) -> bool:
    if whole.size != cut.size:
        return False
    box = (0, 0, whole.width, max(1, whole.height // 50))
    return max(ImageStat.Stat(ImageChops.difference(whole.crop(box), cut.crop(box))).mean) < _SAME


def intact_copy(cfg: Config, store: Store, row: dict, reader: Reader | None = None) -> str | None:
    """The library path of the same photo, whole (same name but for `_N`, same size, same picture), or None."""
    reader = reader or Reader()
    m = _NAME.match(row["rel_path"])
    if row["kind"] != "photo" or not m:
        return None
    same_name = [r["rel_path"] for r in store.all_photos()
                 if r["id"] != row["id"] and r["indexed"] == 1 and r["kind"] == "photo"
                 and (n := _NAME.match(r["rel_path"])) and n.groups() == m.groups()]
    if not same_name:
        return None
    try:
        cut = _partial(reader.read(cfg.root / row["rel_path"]))
        for rel in same_name if cut else ():
            whole = _whole(reader.read(cfg.root / rel))
            if whole and _same_top(whole, cut):
                return rel
    except NotReady:
        pass
    return None


def with_copies(cfg: Config, store: Store) -> dict[str, str | None]:
    """Every damaged file of the library, with its intact copy."""
    reader = Reader()
    rows = ui.track(store.damaged_rows(), lambda r: r["rel_path"], "foto rovinate controllate")
    return {r["rel_path"]: intact_copy(cfg, store, r, reader) for r in rows}


def _still_damaged(cfg: Config, row: dict, reader: Reader) -> bool:
    path = cfg.root / row["rel_path"]
    if row["kind"] == "photo":
        return _whole(reader.read(path)) is None
    reader.sha256(path)  # NotReady when Drive does not deliver it
    return not readable(probe(path))


def delete_damaged(cfg: Config, store: Store, which: str) -> Deleted:
    """COPIES: only those with an intact copy. ALL: every damaged file. Files and index rows go together."""
    reader, out = Reader(), Deleted()
    for row in ui.track(store.damaged_rows(), lambda r: r["rel_path"], "foto rovinate riviste"):
        rel = row["rel_path"]
        try:
            if not _still_damaged(cfg, row, reader):
                continue
            if which != ALL and intact_copy(cfg, store, row, reader) is None:
                continue
            (cfg.root / rel).unlink()
        except OSError as e:
            out.errors.append(f"{rel}: non eliminata ({e})")
            continue
        store.delete_photo(row["id"])
        out.paths.append(rel)
    return out


def ask(copies: dict[str, str | None], read=input) -> str | None:
    """The question at the end of a run: COPIES, ALL or None (keep them, also on Enter)."""
    total, safe = len(copies), sum(1 for c in copies.values() if c)
    print(f"\nFoto rovinate: {total}. Con la copia intera nell'archivio: {safe}.")
    for rel in [p for p, c in copies.items() if not c][:20]:
        print(f"  senza copia intera: {rel}")
    print("Vuoi eliminarle? Restano 30 giorni nel cestino di Google Drive.")
    if safe:
        print("  1 = elimina solo quelle che hanno la copia intera")
    print("  2 = eliminale tutte")
    print("  Invio = tienile")
    try:
        answer = read("Scelta: ").strip()
    except EOFError:
        return None
    return {"1": COPIES if safe else None, "2": ALL}.get(answer)
