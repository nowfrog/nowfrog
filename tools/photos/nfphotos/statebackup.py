"""Copy of the PC state inside the library (<root>/.nowfrog/), so a new PC picks up where this one left off.

Backed up: index.db (SQLite backup API: a consistent snapshot even while open), config.toml and
export/uploaded.txt (what is already on R2). Not the venv, models or packs: they are rebuilt or already on R2.
`backup.json` records the time of the last change, the photo count and each file's sha256, so an unchanged
file is never copied to Drive again.

Standard library only: the installer imports this with the system Python, before the venv exists.
"""
from __future__ import annotations

import hashlib
import json
import os
import re
import shutil
import sqlite3
from dataclasses import dataclass
from datetime import datetime
from pathlib import Path
from typing import Callable

from . import ui

BACKUP_DIR = ".nowfrog"
META = "backup.json"
DB = "index.db"
# Order matters: the database before the upload ledger (a ledger newer than its database could mark a
# rebuilt pack as already uploaded).
FILES = (DB, "config.toml", "export/uploaded.txt")
LEDGER = "export/uploaded.txt"
MACHINE_KEYS = ("parent", "root", "state_dir")
OLD_LOCAL = "index.db.prima-del-ripristino"
TOLERANCE_S = 60


def atomic_copy(src: Path, dst: Path, _copy: Callable[[Path, Path], object] = shutil.copyfile) -> None:
    """Copy to `<dst>.tmp`, then replace `dst` in one step. On failure the old `dst` is untouched."""
    dst = Path(dst)
    dst.parent.mkdir(parents=True, exist_ok=True)
    tmp = dst.with_name(dst.name + ".tmp")
    try:
        _copy(Path(src), tmp)
        os.replace(tmp, dst)
    finally:
        if tmp.exists():
            tmp.unlink()


def _write_atomic(path: Path, text: str) -> None:
    tmp = path.with_name(path.name + ".tmp")
    try:
        tmp.write_text(text, encoding="utf-8")
        os.replace(tmp, path)
    finally:
        if tmp.exists():
            tmp.unlink()


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with Path(path).open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def snapshot_db(db: Path, dst: Path) -> None:
    """Consistent copy of a (possibly open) SQLite database."""
    dst = Path(dst)
    if dst.exists():
        dst.unlink()
    src = sqlite3.connect(f"file:{Path(db).as_posix()}?mode=ro", uri=True)
    try:
        out = sqlite3.connect(str(dst))
        try:
            src.backup(out)
        finally:
            out.close()
    finally:
        src.close()


def photo_count(db: Path) -> int | None:
    try:
        c = sqlite3.connect(f"file:{Path(db).as_posix()}?mode=ro", uri=True)
        try:
            return c.execute("SELECT count(*) FROM photos").fetchone()[0]
        finally:
            c.close()
    except sqlite3.Error:
        return None


def read_meta(backup_dir: Path) -> dict:
    try:
        meta = json.loads((Path(backup_dir) / META).read_text(encoding="utf-8"))
        return meta if isinstance(meta, dict) else {}
    except (OSError, ValueError):
        return {}


def backup_state(state_dir: Path, root: Path, now: datetime | None = None,
                 copy: Callable[[Path, Path], None] = atomic_copy) -> list[str]:
    """Copy the state that cannot be rebuilt to <root>/.nowfrog/. Returns the files written (unchanged ones
    are skipped). Raises OSError/sqlite3.Error; the previous backup stays intact on failure."""
    state_dir, root = Path(state_dir), Path(root)
    if not root.is_dir():
        raise OSError(f"cartella della libreria non trovata: {root}")
    dest = root / BACKUP_DIR
    dest.mkdir(exist_ok=True)
    old = read_meta(dest).get("files") or {}
    snap = state_dir / "backup-index.db.tmp"
    try:
        sources: dict[str, Path] = {}
        photos = None
        if (state_dir / DB).is_file():
            snapshot_db(state_dir / DB, snap)
            sources[DB] = snap
            photos = photo_count(snap)
        for rel in FILES[1:]:
            if (state_dir / rel).is_file():
                sources[rel] = state_dir / rel
        hashes: dict[str, str] = {}
        written: list[str] = []
        for rel, src in sources.items():
            h = sha256(src)
            target = dest / rel
            if old.get(rel) == h and target.is_file() and target.stat().st_size == src.stat().st_size:
                hashes[rel] = h
                continue
            copy(src, target)
            hashes[rel] = h
            written.append(rel)
        if written or hashes != old:
            meta = {"version": 1, "time": (now or datetime.now()).isoformat(timespec="seconds"),
                    "photos": photos, "files": hashes}
            _write_atomic(dest / META, json.dumps(meta, indent=1))
        return written
    finally:
        if snap.exists():
            snap.unlink()


def backup_after_run(state_dir: Path, root: Path) -> bool:
    """backup_state for the end of `process`: never raises, a failure only warns."""
    try:
        written = backup_state(state_dir, root)
    except Exception as e:  # the photos are already filed and published: never fail the run for this
        print(f"Attenzione: copia di sicurezza dello stato non riuscita ({e}). Riprovo al prossimo giro.",
              flush=True)
        return False
    if written:
        ui.done(f"salvata in {Path(root).name}\\{BACKUP_DIR}")
    else:
        ui.done("già aggiornata")
    return True


# --- restore -------------------------------------------------------------------------------------

@dataclass
class RestorePlan:
    action: str  # none | restore | keep | ask
    backup_time: datetime | None = None
    backup_photos: int | None = None
    local_time: datetime | None = None
    local_photos: int | None = None


def _backup_time(backup_dir: Path) -> datetime | None:
    t = read_meta(backup_dir).get("time")
    try:
        return datetime.fromisoformat(t) if t else None
    except ValueError:
        return None


def plan_restore(state_dir: Path, backup_dir: Path) -> RestorePlan:
    """What to do with a backup: nothing (none), take it (restore: no local index.db), keep the local one
    (keep: it is as new or newer) or ask (the backup is newer than an existing local index.db)."""
    state_dir, backup_dir = Path(state_dir), Path(backup_dir)
    bdb, ldb = backup_dir / DB, state_dir / DB
    if not bdb.is_file():
        return RestorePlan("none")
    meta = read_meta(backup_dir)
    btime = _backup_time(backup_dir) or datetime.fromtimestamp(bdb.stat().st_mtime)
    bphotos = meta.get("photos")
    if not ldb.is_file():
        return RestorePlan("restore", btime, bphotos)
    ltime = datetime.fromtimestamp(ldb.stat().st_mtime)
    lphotos = photo_count(ldb)
    action = "ask" if (btime - ltime).total_seconds() > TOLERANCE_S else "keep"
    return RestorePlan(action, btime, bphotos, ltime, lphotos)


def _fmt(t: datetime | None, n: int | None) -> str:
    when = f"{t:%d-%m-%Y %H:%M}" if t else "data sconosciuta"
    return f"{when}, {n if n is not None else '?'} foto"


def _quick_check(db: Path) -> bool:
    try:
        c = sqlite3.connect(f"file:{Path(db).as_posix()}?mode=ro", uri=True)
        try:
            ok = c.execute("PRAGMA quick_check").fetchone()[0] == "ok"
            c.execute("SELECT count(*) FROM photos").fetchone()
            return ok
        finally:
            c.close()
    except sqlite3.Error:
        return False


def _drop_unpublished_thumbs(db: Path, export_dir: Path) -> int:
    """Thumbs pointing at a pack that is neither on R2 (uploaded.txt) nor here would never be uploaded:
    forget them so the next export rebuilds those thumbnails. Returns the rows dropped."""
    ledger = export_dir / "uploaded.txt"
    done = set(ledger.read_text(encoding="utf-8").split()) if ledger.is_file() else set()
    local = {p.name for p in (export_dir / "packs").glob("p*.bin")} if (export_dir / "packs").is_dir() else set()
    c = sqlite3.connect(str(db))
    try:
        packs = [r[0] for r in c.execute("SELECT DISTINCT pack FROM thumbs")]
        lost = [p for p in packs if p not in done and p not in local]
        n = 0
        for p in lost:
            n += c.execute("DELETE FROM thumbs WHERE pack=?", (p,)).rowcount
        c.commit()
        return n
    finally:
        c.close()


_TABLE = re.compile(r"^\s*\[")


def _key_re(key: str) -> re.Pattern:
    return re.compile(rf"^\s*{re.escape(key)}\s*=")


def _toml_str(value: str) -> str:
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def _top_lines(text: str) -> tuple[list[str], list[str]]:
    lines = text.splitlines()
    for i, ln in enumerate(lines):
        if _TABLE.match(ln):
            return lines[:i], lines[i:]
    return lines, []


def set_key(text: str, key: str, value: str) -> str:
    """Set a top-level string key in config.toml text (line-based: comments and other keys are kept)."""
    top, rest = _top_lines(text)
    line = f"{key} = {_toml_str(value)}"
    pat = _key_re(key)
    for i, ln in enumerate(top):
        if pat.match(ln):
            top[i] = line
            break
    else:
        top.insert(0, line)
    return "\n".join(top + rest) + "\n"


def merge_config(local: str | None, backup: str) -> str:
    """The backup's settings, except the machine keys (parent, root, state_dir) kept from this PC."""
    btop, brest = _top_lines(backup)
    ltop, _ = _top_lines(local or "")
    machine = [ln for ln in ltop if any(_key_re(k).match(ln) for k in MACHINE_KEYS)]
    kept = [ln for ln in btop if not any(_key_re(k).match(ln) for k in MACHINE_KEYS)]
    return "\n".join(machine + kept + brest) + "\n"


def restore_state(state_dir: Path, backup_dir: Path, ask: Callable[[str], bool],
                  say: Callable[[str], None] = print) -> str:
    """Restore index.db, uploaded.txt and config.toml from a backup when plan_restore says so (asking first
    when a local index.db would be replaced). Returns none | kept | restored | failed."""
    state_dir, backup_dir = Path(state_dir), Path(backup_dir)
    plan = plan_restore(state_dir, backup_dir)
    if plan.action == "none":
        say("Nessuna copia di sicurezza nella libreria: si parte da zero (le foto verranno indicizzate).")
        return "none"
    if plan.action == "keep":
        say(f"Indice locale già presente e aggiornato ({_fmt(plan.local_time, plan.local_photos)}): "
            "lo tengo.")
        return "kept"
    if plan.action == "ask":
        q = (f"La copia nella libreria è più recente dell'indice su questo PC.\n"
             f"  Copia nella libreria: {_fmt(plan.backup_time, plan.backup_photos)}\n"
             f"  Indice su questo PC:  {_fmt(plan.local_time, plan.local_photos)}\n"
             "Sostituisco l'indice di questo PC con la copia? (quello attuale resta come "
             f"'{OLD_LOCAL}')")
        if not ask(q):
            say("Tengo l'indice di questo PC.")
            return "kept"
    state_dir.mkdir(parents=True, exist_ok=True)
    tmp = state_dir / "ripristino-index.db.tmp"
    try:
        shutil.copyfile(backup_dir / DB, tmp)
        if not _quick_check(tmp):
            say(f"La copia {backup_dir / DB} non è leggibile (file danneggiato o non ancora scaricato da Drive). "
                "Non ripristino nulla.")
            return "failed"
        ldb = state_dir / DB
        if ldb.exists():
            os.replace(ldb, state_dir / OLD_LOCAL)
        export_dir = state_dir / "export"
        bledger = backup_dir / LEDGER
        if bledger.is_file():
            atomic_copy(bledger, state_dir / LEDGER)
        dropped = _drop_unpublished_thumbs(tmp, export_dir)
        os.replace(tmp, ldb)
    finally:
        if tmp.exists():
            tmp.unlink()
    bcfg = backup_dir / "config.toml"
    if bcfg.is_file():
        lcfg = state_dir / "config.toml"
        local = lcfg.read_text(encoding="utf-8-sig") if lcfg.is_file() else None
        _write_atomic(lcfg, merge_config(local, bcfg.read_text(encoding="utf-8-sig")))
    say(f"Ripristinato l'indice dalla libreria ({_fmt(plan.backup_time, plan.backup_photos)}).")
    if dropped:
        say(f"{dropped} miniature mai arrivate su R2 verranno rifatte alla prossima elaborazione.")
    return "restored"
