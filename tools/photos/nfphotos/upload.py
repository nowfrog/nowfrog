"""Upload the export to R2 with wrangler (the owner's existing login; no new credentials)."""
from __future__ import annotations

import shutil
import subprocess
import time
from pathlib import Path

from . import ui
from .config import Config
from .export import UPLOADED
from .vocab import VOCAB_F16, VOCAB_JSON, ledger_line

BUCKET = "nowfrog-backup"
WORKER_DIR = Path(__file__).resolve().parents[3] / "worker"
CONTENT_TYPES = {".json": "application/json", ".bin": "application/octet-stream", ".f16": "application/octet-stream"}


# A failed put is tried again after these pauses (seconds): Wi-Fi or a VPN dropping for a moment ("fetch failed")
# no longer stops the whole upload.
RETRY_WAITS = (5, 20)

# packs, embeddings, vocabulary, manifest last: the manifest only goes live once all it needs is there.
_ORDER = {"embeddings.f16": 1, VOCAB_F16: 2, VOCAB_JSON: 3, "manifest.json": 9}


def _rank(f: Path) -> tuple[int, str]:
    return (0 if f.parent.name == "packs" else _ORDER.get(f.name, 4), f.name)


class UploadError(RuntimeError):
    pass


def _what(f: Path) -> str:
    if f.parent.name == "packs":
        return f"thumbnails ({f.name})"
    return {"embeddings.f16": "search data", VOCAB_F16: "search words", VOCAB_JSON: "search words",
            "manifest.json": "photo list"}.get(f.name, f.name)


def _key(cfg: Config, f: Path) -> str:
    rel = f"packs/{f.name}" if f.parent.name == "packs" else f.name
    return f"{BUCKET}/{cfg.r2_prefix}/{rel}"


def upload(cfg: Config, changed: list[Path], runner=subprocess.run, worker_dir: Path | None = None,
           sleep=time.sleep) -> None:
    """Put files in order (packs, embeddings, vocab.f16, vocab.json, manifest last). Each file is tried up to three
    times (pauses in RETRY_WAITS); raises UploadError when a file still fails; packs and the vocabulary already uploaded are remembered in the ledger
    (pack name / `vocab:<hash>`) so the next run sends only the rest."""
    npx = shutil.which("npx") or "npx"
    cwd = Path(worker_dir) if worker_dir else WORKER_DIR
    order = sorted(changed, key=_rank)
    ledger = cfg.export_dir / UPLOADED
    for f in ui.track(order, _what, "files"):
        key = _key(cfg, f)
        cmd = [npx, "wrangler", "r2", "object", "put", key, "--file", str(f), "--remote",
               "--content-type", CONTENT_TYPES.get(f.suffix, "application/octet-stream")]
        r = runner(cmd, cwd=str(cwd), capture_output=True)
        for wait in RETRY_WAITS:
            if r.returncode == 0:
                break
            ui.note(f"upload of {f.name} failed, trying again in {wait} s")
            sleep(wait)
            r = runner(cmd, cwd=str(cwd), capture_output=True)
        if r.returncode != 0:
            err = (r.stderr or b"")[-400:]
            text = err.decode("utf-8", "replace") if isinstance(err, bytes) else err
            raise UploadError(f"upload of {f.name} failed after {len(RETRY_WAITS) + 1} tries: {text}")
        line = f.name if f.parent.name == "packs" else ledger_line(f) if f.name == VOCAB_JSON else None
        if line:
            with ledger.open("a", encoding="utf-8") as fh:
                fh.write(line + "\n")
