"""Photos that come back from the Google Drive trash.

A photo deleted in the app leaves the index at the next run (prune.py), but its row, its edit state and the untouched
copy of an edited original are kept for 30 days, as long as Drive keeps the file. Restored (Recently Deleted in the
app, or Drive's own trash) the file reappears in its folder: here it is recognised by its content and gets its old id
back, so the favorites and albums the phone keeps under that id still fit. A file that turns up in the library and was
never known (deleted before this existed, or restored by hand) is taken in as it is. Both are then indexed again.

After 30 days nothing is kept, and the thumbnails of deleted photos are blanked in the packs (wipe_thumbs): same file,
same offsets, so what the phone has cached stays valid.
"""
from __future__ import annotations

from datetime import datetime, timedelta
from pathlib import Path

from .config import Config
from .dates import capture_date, is_video
from .driveread import Reader
from .store import Store

KEEP_DAYS = 30


def expire(store: Store, now: datetime | None = None) -> None:
    store.drop_gone_before((now or datetime.now()) - timedelta(days=KEEP_DAYS))


def take_back(cfg: Config, store: Store, reader: Reader | None = None, dry_run: bool = False) -> int:
    """Files of the year folders (and the undated one) the index does not know become photos again. Returns how many."""
    from .ingest import _is_candidate, _listdir, media_size

    reader = reader or Reader()
    known = {r["rel_path"] for r in store.all_photos()} | {p["rel_path"] for p in store.pending()}
    gone = store.gone()
    ids = {h: g for g in gone for h in store.file_ids(g["id"])}  # an edited original has another hash than its id
    n = 0
    for d in sorted(cfg.root.iterdir()):
        if not d.is_dir() or not (d == cfg.nodate or (len(d.name) == 4 and d.name.isdigit())):
            continue
        for name in sorted(_listdir(d)):
            rel, f = f"{d.name}/{name}", d / name
            if rel in known or not _is_candidate(f):
                continue
            if dry_run:
                n += 1
                continue
            try:
                sha = reader.sha256(f)
                old = ids.get(sha[:16])
                if store.photo(old["id"] if old else sha[:16]) or (old is None and store.known(sha)):
                    continue  # a second file of a photo that is there
                if old:
                    row = {**old, "rel_path": rel}
                    if store.known(row["src_hash"] or ""):
                        row["src_hash"] = None  # the same file was added again meanwhile
                else:
                    dt = None if d == cfg.nodate else capture_date(f)
                    w, h = media_size(f)
                    row = {"id": sha[:16], "src_hash": sha, "rel_path": rel, "kind": "video" if is_video(f) else "photo",
                           "taken": dt.isoformat(timespec="seconds") if dt else None, "w": w, "h": h}
                store.add_photo(row)
                if old:
                    store.drop_gone(old["id"])
                n += 1
            except Exception:  # not delivered by Drive yet, or not a picture: next run
                store.db.rollback()
    return n


def wipe_thumbs(cfg: Config, store: Store, uploaded: Path) -> list[str]:
    """Blanks in the packs every byte no photo uses, except the thumbnails of photos still in the trash. The changed
    packs leave the ledger, so they are uploaded again. Returns their names."""
    used: dict[str, list[tuple[int, int]]] = {}
    for pack, off, size in store.thumb_ranges():
        used.setdefault(pack, []).append((off, size))
    changed = []
    for f in sorted((cfg.export_dir / "packs").glob("p*.bin")):
        data = bytearray(f.read_bytes())
        at, holes = 0, []
        for off, size in sorted(used.get(f.name, [])):
            if off > at:
                holes.append((at, off))
            at = max(at, off + size)
        if at < len(data):
            holes.append((at, len(data)))
        dirty = [(a, b) for a, b in holes if any(data[a:b])]
        if not dirty:
            continue
        for a, b in dirty:
            data[a:b] = bytes(b - a)
        from .export import _write_atomic

        # Out of the ledger first: if the run stops in between, the pack is only uploaded once more.
        if uploaded.exists():
            lines = uploaded.read_text(encoding="utf-8").splitlines()
            _write_atomic(uploaded, "".join(x + "\n" for x in lines if x != f.name).encode("utf-8"))
        _write_atomic(f, bytes(data))
        changed.append(f.name)
    return changed
