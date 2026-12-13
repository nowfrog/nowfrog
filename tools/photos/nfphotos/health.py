"""Health checks before a real `process` run, version/login parsing shared with the installer, crash log.

Standard library only: the installer (setup_wizard) imports this with the system Python, before the venv exists.
"""
from __future__ import annotations

import importlib.util
import os
import re
import shutil
import subprocess
import sys
import traceback
from dataclasses import dataclass, field
from datetime import datetime
from pathlib import Path
from typing import Callable

from .models import FACE_MODELS

INSTALLER = "Installa nowfrog foto.cmd"
HINT = (f"Fai doppio clic su '{INSTALLER}' (nella cartella tools\\photos del progetto nowfrog): "
        "controlla e sistema tutto da solo, passo per passo.")
WORKER_DIR = Path(__file__).resolve().parents[3] / "worker"
# import name -> pip package, for the message
PACKAGES = {"PIL": "Pillow", "pillow_heif": "pillow-heif", "numpy": "numpy", "torch": "torch",
            "open_clip": "open_clip_torch", "cv2": "opencv-python", "onnxruntime": "onnxruntime",
            "rapidocr": "rapidocr", "reverse_geocoder": "reverse_geocoder"}
LOG = "errori.log"
LOG_MAX = 1_000_000
_ANSI = re.compile(r"\x1b\[[0-9;]*[A-Za-z]")


def parse_version(text: str) -> tuple[int, ...] | None:
    """'Python 3.12.4' -> (3, 12, 4); 'v20.11.1' -> (20, 11, 1); anything else -> None."""
    m = re.search(r"(?<![\d.])v?(\d+)\.(\d+)(?:\.(\d+))?", text or "")
    if not m:
        return None
    return tuple(int(g) for g in m.groups() if g is not None)


def version_at_least(text: str, minimum: tuple[int, ...]) -> bool:
    v = parse_version(text)
    return v is not None and v[:len(minimum)] >= minimum


@dataclass
class WhoAmI:
    logged_in: bool | None  # None: could not tell (offline, wrangler error)
    email: str | None = None
    accounts: list[tuple[str, str]] = field(default_factory=list)  # (name, id)


def parse_whoami(text: str) -> WhoAmI:
    text = _ANSI.sub("", text or "")
    if re.search(r"not authenticated|not logged in", text, re.I):
        return WhoAmI(False)
    if not re.search(r"You are logged in", text, re.I):
        return WhoAmI(None)
    m = re.search(r"associated with the email\s+(\S+@\S+?)\.?(?:\s|$)", text)
    accounts = [(n.strip(), i) for n, i in re.findall(r"[│|]\s*([^│|\n]+?)\s*[│|]\s*([0-9a-f]{32})\s*[│|]", text)]
    return WhoAmI(True, m.group(1) if m else None, accounts)


def configured_account_id(worker_dir: Path) -> str | None:
    """account_id from worker/wrangler.jsonc|json|toml, when the repo pins one."""
    for name in ("wrangler.jsonc", "wrangler.json", "wrangler.toml"):
        f = Path(worker_dir) / name
        if f.is_file():
            text = "\n".join(ln for ln in f.read_text(encoding="utf-8").splitlines()
                             if not ln.lstrip().startswith(("//", "#")))
            m = re.search(r"""["']?\baccount_id["']?\s*[:=]\s*["']([0-9a-f]{32})["']""", text)
            if m:
                return m.group(1)
    return None


def account_ok(w: WhoAmI, account_id: str | None) -> bool:
    if not w.logged_in:
        return False
    return account_id is None or any(i == account_id for _, i in w.accounts)


def wrangler_env() -> dict:
    return {**os.environ, "WRANGLER_HIDE_BANNER": "true", "FORCE_COLOR": "0", "NO_COLOR": "1"}


def whoami(runner=subprocess.run, npx: str = "npx", worker_dir: Path | None = None) -> tuple[WhoAmI, str]:
    r = runner([npx, "wrangler", "whoami"], cwd=str(worker_dir or WORKER_DIR), capture_output=True, text=True,
               encoding="utf-8", errors="replace", timeout=120, env=wrangler_env(), stdin=subprocess.DEVNULL)
    out = f"{r.stdout or ''}\n{r.stderr or ''}"
    return parse_whoami(out), out


def wrangler_installed(worker_dir: Path) -> bool:
    return (Path(worker_dir) / "node_modules" / "wrangler" / "package.json").is_file()


def preflight(cfg, runner=subprocess.run, which=shutil.which, find_spec=importlib.util.find_spec,
              worker_dir: Path | None = None, say: Callable[[str], None] = print) -> list[str]:
    """Problems that stop a real run (Italian, each with the fix). Warnings that do not stop it are `say`d."""
    worker_dir = Path(worker_dir) if worker_dir else WORKER_DIR
    probs: list[str] = []
    missing = [pip for mod, pip in PACKAGES.items() if find_spec(mod) is None]
    if missing:
        probs.append("Mancano dei pacchetti Python nell'ambiente di nowfrog foto: " + ", ".join(missing) + ".")
    if any(not (cfg.models_dir / n).is_file() for n in FACE_MODELS):
        probs.append(f"Mancano i modelli per i volti in {cfg.models_dir}.")
    if cfg.upload:
        npx = which("npx")
        if not npx:
            probs.append("Node.js non è installato (serve per pubblicare le foto su Cloudflare R2).")
        elif not wrangler_installed(worker_dir):
            probs.append(f"Manca wrangler in {worker_dir} (serve per pubblicare le foto su R2).")
        else:
            try:
                w, out = whoami(runner, npx, worker_dir)
            except Exception as e:  # offline, timeout: the upload will report its own error
                w, out = WhoAmI(None), str(e)
            if w.logged_in is False:
                probs.append("Non sei collegato a Cloudflare (wrangler), quindi le foto non si possono pubblicare.")
            elif w.logged_in is None:
                tail = " ".join(_ANSI.sub("", out).split())[-200:]
                say(f"Attenzione: non riesco a verificare il collegamento a Cloudflare ({tail}). "
                    "Proseguo: se la pubblicazione non riesce, lo vedrai nel riepilogo.")
            elif not account_ok(w, configured_account_id(worker_dir)):
                probs.append(f"Wrangler è collegato a un altro account Cloudflare ({w.email}).")
    return probs


def problems_text(probs: list[str]) -> str:
    lines = ["", "✗ nowfrog foto non può partire:"] + [f"  - {p}" for p in probs]
    lines += ["", HINT, "Non ho toccato nessuna foto."]
    return "\n".join(lines)


def report_crash(state_dir: Path, argv: list[str] | None, now: datetime | None = None) -> Path | None:
    """Append the current exception's traceback to state_dir/errori.log (rotated past LOG_MAX).
    Returns the log path, or None when even that fails."""
    try:
        state_dir = Path(state_dir)
        state_dir.mkdir(parents=True, exist_ok=True)
        log = state_dir / LOG
        if log.is_file() and log.stat().st_size > LOG_MAX:
            os.replace(log, state_dir / (LOG + ".1"))
        with log.open("a", encoding="utf-8") as f:
            f.write(f"=== {(now or datetime.now()):%Y-%m-%d %H:%M:%S}  nfphotos {' '.join(argv or [])}\n")
            f.write(f"Python {sys.version.split()[0]}  {sys.executable}\n")
            f.write(traceback.format_exc())
            f.write("\n")
        return log
    except Exception:
        return None


def log_line(state_dir: Path, text: str, now: datetime | None = None) -> None:
    """Append one line to state_dir/errori.log (never raises)."""
    try:
        state_dir = Path(state_dir)
        state_dir.mkdir(parents=True, exist_ok=True)
        with (state_dir / LOG).open("a", encoding="utf-8") as f:
            f.write(f"{(now or datetime.now()):%Y-%m-%d %H:%M:%S}  {text}\n")
    except Exception:
        pass


def crash(state_dir: Path, argv: list[str] | None, setup: bool = False) -> int:
    """Friendly message for an unexpected exception (the traceback goes to the log). Exit code 1."""
    exc = sys.exc_info()[1]
    log = report_crash(state_dir, argv)
    print("", flush=True)
    print(f"✗ Si è verificato un errore imprevisto: {type(exc).__name__}: {exc}", flush=True)
    if log:
        print(f"  I dettagli tecnici sono in {log}", flush=True)
    else:
        print("  (non riesco nemmeno a scrivere il file di log)", flush=True)
        traceback.print_exc()
    if setup:
        print(f"  Rilancia '{INSTALLER}': i passi già fatti vengono saltati.", flush=True)
    else:
        print("  Le foto già sistemate restano al loro posto: puoi rilanciare 'Elabora foto' quando vuoi.", flush=True)
        print(f"  Se l'errore si ripete: {HINT}", flush=True)
    return 1
