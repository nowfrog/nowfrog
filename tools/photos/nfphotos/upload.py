"""Upload the export to R2 with wrangler (the owner's existing login; no new credentials)."""
from __future__ import annotations

import shutil
import subprocess
from pathlib import Path

from .config import Config
from .export import UPLOADED

BUCKET = "nowfrog-backup"
WORKER_DIR = Path(__file__).resolve().parents[3] / "worker"
CONTENT_TYPES = {".json": "application/json", ".bin": "application/octet-stream", ".f16": "application/octet-stream"}


class UploadError(RuntimeError):
    pass


def _key(cfg: Config, f: Path) -> str:
    rel = f"packs/{f.name}" if f.parent.name == "packs" else f.name
    return f"{BUCKET}/{cfg.r2_prefix}/{rel}"


def upload(cfg: Config, changed: list[Path], runner=subprocess.run, worker_dir: Path | None = None) -> None:
    """Put files in order (packs, embeddings, manifest last). Raises UploadError on the first failure;
    packs already uploaded are remembered so the next run sends only the rest."""
    npx = shutil.which("npx") or "npx"
    cwd = Path(worker_dir) if worker_dir else WORKER_DIR
    order = sorted(changed, key=lambda f: (f.name == "manifest.json", f.parent.name != "packs", f.name))
    ledger = cfg.export_dir / UPLOADED
    for f in order:
        key = _key(cfg, f)
        cmd = [npx, "wrangler", "r2", "object", "put", key, "--file", str(f), "--remote",
               "--content-type", CONTENT_TYPES.get(f.suffix, "application/octet-stream")]
        print(f"Carico {f.name}…", flush=True)
        r = runner(cmd, cwd=str(cwd), capture_output=True)
        if r.returncode != 0:
            err = (r.stderr or b"")[-400:]
            raise UploadError(f"caricamento di {f.name} fallito: {err.decode('utf-8', 'replace') if isinstance(err, bytes) else err}")
        if f.parent.name == "packs":
            with ledger.open("a", encoding="utf-8") as fh:
                fh.write(f.name + "\n")
