"""Guided installer for a new PC (steps 2-7; step 1, Python itself, is done by setup.ps1).

Run by the system Python before the venv exists: `python -m nfphotos.setup_wizard` from tools/photos
(`Installa nowfrog foto.cmd` does it). Standard library only. Every step is idempotent: what is already in
place is checked and skipped. All console I/O and commands go through `IO`, so tests inject prompts and runners.
"""
from __future__ import annotations

import os
import shutil
import subprocess
import sys
from dataclasses import dataclass, field
from pathlib import Path

from . import health
from .config import (DEFAULT_PARENT, DEFAULT_PREFIX, MARKER, ConfigError, default_config_path, find_root,
                     load_state_dir, read_settings)
from .statebackup import BACKUP_DIR, atomic_copy, restore_state, set_key

PY_MIN = (3, 12)
NODE_MIN = (20,)
TOTAL = 7
LAUNCHER = "Elabora foto.cmd"
TORCH_INDEX = "https://download.pytorch.org/whl/cpu"
DRIVE_URL = "https://www.google.com/drive/download/"
NODE_URL = "https://nodejs.org/it/download"
OK, KO = "✓", "✗"


class IO:
    """Real console and processes. Tests replace it."""

    def say(self, text: str = "") -> None:
        print(text, flush=True)

    def ask(self, prompt: str) -> str:
        try:
            return input(prompt)
        except EOFError:
            return "esci"

    def run(self, cmd, **kw):
        return subprocess.run([str(c) for c in cmd], **kw)

    def which(self, name: str) -> str | None:
        return shutil.which(name)

    def refresh_path(self) -> None:
        """Re-read PATH from the registry after a winget install, so this window sees the new programs."""
        try:
            import winreg

            parts = []
            for hive, key in ((winreg.HKEY_LOCAL_MACHINE,
                               r"SYSTEM\CurrentControlSet\Control\Session Manager\Environment"),
                              (winreg.HKEY_CURRENT_USER, "Environment")):
                try:
                    with winreg.OpenKey(hive, key) as k:
                        parts.append(os.path.expandvars(winreg.QueryValueEx(k, "Path")[0]))
                except OSError:
                    pass
            if parts:
                os.environ["PATH"] = ";".join(parts + [os.environ.get("PATH", "")])
        except ImportError:
            pass
        node = Path(os.environ.get("ProgramFiles", r"C:\Program Files")) / "nodejs"
        if node.is_dir() and str(node) not in os.environ.get("PATH", ""):
            os.environ["PATH"] = f"{node};{os.environ.get('PATH', '')}"


@dataclass
class Ctx:
    io: IO
    here: Path  # tools/photos
    state: Path
    config: Path
    worker: Path
    python: str = sys.executable
    root: Path | None = None
    results: list[tuple[str, bool]] = field(default_factory=list)

    @property
    def venv(self) -> Path:
        return self.state / "venv"

    @property
    def venv_py(self) -> Path:
        return self.venv / "Scripts" / "python.exe"


# --- console helpers ---------------------------------------------------------------------------

def ok(io: IO, msg: str) -> None:
    io.say(f"  {OK} {msg}")


def ko(io: IO, msg: str) -> None:
    io.say(f"  {KO} {msg}")


def header(io: IO, n: int, title: str) -> None:
    io.say("")
    io.say(f"── Passo {n} di {TOTAL}: {title} " + "─" * max(3, 50 - len(title)))


def parse_yes(answer: str, default: bool) -> bool | None:
    a = answer.strip().lower()
    if not a:
        return default
    if a in ("s", "si", "sì", "y", "yes", "ok"):
        return True
    if a in ("n", "no"):
        return False
    return None


def ask_yes(io: IO, question: str, default: bool = True) -> bool:
    suffix = " [S/n] " if default else " [s/N] "
    for _ in range(3):
        got = parse_yes(io.ask(question + suffix), default)
        if got is not None:
            return got
        io.say("  Rispondi s (sì) oppure n (no).")
    return default


def retry(io: IO) -> bool:
    """True to try the step again, False to stop the installer."""
    a = io.ask("  Premi Invio per riprovare, oppure scrivi 'esci' per uscire: ").strip().lower()
    return a not in ("esci", "exit", "q")


def _utf8_env() -> dict:
    return {**os.environ, "PYTHONUTF8": "1", "PYTHONIOENCODING": "utf-8"}


def _captured(io: IO, cmd, **kw):
    try:
        return io.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace",
                      stdin=subprocess.DEVNULL, **kw)
    except OSError as e:
        return subprocess.CompletedProcess(cmd, 1, "", str(e))


def _shown(io: IO, cmd, **kw) -> int:
    """Run with the output on the console (progress bars, browser login). Returns the exit code."""
    try:
        return io.run(cmd, **kw).returncode
    except OSError as e:
        ko(io, f"non riesco ad avviare {cmd[0]}: {e}")
        return 1


# --- step 1 (re-check): Python -----------------------------------------------------------------

def step_python(ctx: Ctx) -> bool:
    v = f"{sys.version_info.major}.{sys.version_info.minor}.{sys.version_info.micro}"
    if health.version_at_least(v, PY_MIN):
        ok(ctx.io, f"Python {v} ({ctx.python})")
        return True
    ko(ctx.io, f"Python {v} è troppo vecchio: serve {PY_MIN[0]}.{PY_MIN[1]} o più recente. "
               f"Rilancia '{health.INSTALLER}'.")
    return False


# --- step 2: Node.js ---------------------------------------------------------------------------

def node_version(io: IO) -> str | None:
    node = io.which("node")
    if not node:
        return None
    r = _captured(io, [node, "--version"])
    return (r.stdout or "").strip() if r.returncode == 0 else None


def winget_install(io: IO, package: str) -> bool:
    if not io.which("winget"):
        return False
    rc = _shown(io, ["winget", "install", "-e", "--id", package,
                     "--accept-package-agreements", "--accept-source-agreements"])
    io.refresh_path()
    return rc == 0


def step_node(ctx: Ctx) -> bool:
    io = ctx.io
    while True:
        v = node_version(io)
        if v and health.version_at_least(v, NODE_MIN) and io.which("npx") and io.which("npm"):
            ok(io, f"Node.js {v}")
            return True
        if v and not health.version_at_least(v, NODE_MIN):
            ko(io, f"Node.js {v} è troppo vecchio: serve la versione {NODE_MIN[0]} o più recente (LTS).")
        else:
            ko(io, "Node.js non trovato (serve per pubblicare le foto su Cloudflare R2).")
        if io.which("winget") and ask_yes(io, "  Lo installo ora con winget (OpenJS.NodeJS.LTS)?"):
            if winget_install(io, "OpenJS.NodeJS.LTS"):
                continue
            ko(io, "winget non è riuscito a installare Node.js.")
        io.say(f"  Scarica la versione LTS da {NODE_URL}, installala con le opzioni predefinite e torna qui.")
        if not retry(io):
            return False
        io.refresh_path()


# --- step 3: Google Drive and the library -----------------------------------------------------

def resolve_library(path: Path, prefix: str) -> tuple[Path, Path]:
    """(parent, root) from either the parent folder or the library folder itself. Raises ConfigError."""
    p = Path(str(path).strip().strip('"'))
    if (p / MARKER).is_file():
        return p.parent, p
    return p, find_root(p, prefix)


def save_parent(config: Path, parent: Path, prefix: str) -> None:
    pv = Path(parent).as_posix()
    if not config.is_file():
        config.parent.mkdir(parents=True, exist_ok=True)
        text = set_key(set_key("", "name_prefix", prefix), "parent", pv)
        config.write_text(text, encoding="utf-8")
        return
    if read_settings(config).get("parent") != pv:
        config.write_text(set_key(config.read_text(encoding="utf-8-sig"), "parent", pv), encoding="utf-8")


def step_library(ctx: Ctx) -> bool:
    io = ctx.io
    settings = read_settings(ctx.config)
    prefix = settings.get("name_prefix", DEFAULT_PREFIX)
    if settings.get("root"):
        root = Path(settings["root"])
        if root.is_dir():
            ok(io, f"Libreria (fissata in config.toml): {root}")
            ctx.root = root
            return True
        ko(io, f"config.toml indica root = {root}, ma la cartella non esiste. Correggi o togli 'root' in {ctx.config}.")
        return False
    parent = Path(settings.get("parent") or DEFAULT_PARENT)
    while True:
        if not parent.is_dir():
            ko(io, f"Non trovo la cartella {parent}")
            io.say("  La libreria di foto sta su Google Drive. Se su questo PC non c'è ancora:")
            io.say(f"   1. installa Google Drive per desktop da {DRIVE_URL}")
            io.say("   2. accedi con il tuo account Google e aspetta che compaia l'unità (di solito G:\\Il mio Drive)")
            io.say(f"   3. controlla che esista '{DEFAULT_PARENT}'")
            io.say("  Se Drive usa un'altra lettera o cartella, scrivi qui il percorso della cartella che contiene")
            io.say(f"  '{prefix}' (oppure di '{prefix}' stessa).")
        else:
            try:
                parent, root = resolve_library(parent, prefix)
            except ConfigError as e:
                ko(io, str(e))
                io.say(f"  Se Drive sta ancora sincronizzando, aspetta qualche minuto. Altrimenti scrivi il percorso giusto.")
            else:
                save_parent(ctx.config, parent, prefix)
                ok(io, f"Libreria trovata: {root}")
                ctx.root = root
                return True
        a = io.ask("  Premi Invio per riprovare, scrivi un percorso, oppure 'esci': ").strip().strip('"')
        if a.lower() in ("esci", "exit", "q"):
            return False
        if a:
            parent = Path(a)


# --- step 4: Cloudflare (wrangler) -------------------------------------------------------------

def _accounts_text(w: health.WhoAmI) -> str:
    return ", ".join(f"{n} ({i[:6]}…)" for n, i in w.accounts) or "nessun account elencato"


def step_cloudflare(ctx: Ctx) -> bool:
    io = ctx.io
    if read_settings(ctx.config).get("upload", True) is False:
        ok(io, "Pubblicazione su R2 disattivata in config.toml (upload = false): Cloudflare non serve.")
        return True
    while not health.wrangler_installed(ctx.worker):
        io.say(f"  Installo gli strumenti di Cloudflare (wrangler) in {ctx.worker}…")
        npm = io.which("npm") or "npm"
        if _shown(io, [npm, "ci", "--no-audit", "--no-fund"], cwd=str(ctx.worker)) == 0 \
                and health.wrangler_installed(ctx.worker):
            break
        ko(io, "Installazione di wrangler non riuscita (serve internet).")
        if not retry(io):
            return False
    ok(io, "wrangler installato")
    npx = io.which("npx") or "npx"
    want = health.configured_account_id(ctx.worker)
    env = health.wrangler_env()
    while True:
        try:
            w, out = health.whoami(io.run, npx, ctx.worker)
        except Exception as e:
            w, out = health.WhoAmI(None), str(e)
        if health.account_ok(w, want):
            ok(io, f"Collegato a Cloudflare come {w.email or '?'} — {_accounts_text(w)}")
            return True
        if w.logged_in is True:
            ko(io, f"Wrangler è collegato a {w.email or '?'} ({_accounts_text(w)}), ma il progetto usa l'account {want}.")
            if ask_yes(io, "  Scollego questo account e accedo con quello giusto?"):
                _shown(io, [npx, "wrangler", "logout"], cwd=str(ctx.worker), env=env)
                _login(ctx, npx, env)
                continue
        elif w.logged_in is False:
            ko(io, "Non sei collegato a Cloudflare.")
            io.say("  Si aprirà il browser: accedi con l'account Cloudflare di nowfrog e premi 'Allow'.")
            if ask_yes(io, "  Apro ora il login di Cloudflare?"):
                _login(ctx, npx, env)
                continue
        else:
            tail = " ".join(out.split())[-200:]
            ko(io, f"Non riesco a verificare il collegamento a Cloudflare (sei connesso a internet?) {tail}")
        if not retry(io):
            return False


def _login(ctx: Ctx, npx: str, env: dict) -> None:
    if _shown(ctx.io, [npx, "wrangler", "login"], cwd=str(ctx.worker), env=env) != 0:
        ko(ctx.io, "Login non completato.")


# --- step 5: venv, packages, models ------------------------------------------------------------

def _venv_ok(ctx: Ctx) -> bool:
    if not ctx.venv_py.is_file():
        return False
    r = _captured(ctx.io, [ctx.venv_py, "--version"])
    return r.returncode == 0 and health.version_at_least(r.stdout or r.stderr or "", PY_MIN)


def step_venv(ctx: Ctx) -> bool:
    io = ctx.io
    vpy = ctx.venv_py
    if _venv_ok(ctx):
        ok(io, f"Ambiente Python già presente ({ctx.venv})")
    else:
        if ctx.venv.exists():
            io.say(f"  L'ambiente in {ctx.venv} non funziona: lo ricreo.")
        io.say(f"  Creo l'ambiente Python in {ctx.venv}…")
        ctx.state.mkdir(parents=True, exist_ok=True)
        if _shown(io, [ctx.python, "-m", "venv", "--clear", ctx.venv]) != 0 or not vpy.is_file():
            ko(io, "Creazione dell'ambiente Python non riuscita.")
            return False
        _shown(io, [vpy, "-m", "pip", "install", "--upgrade", "pip"])
        ok(io, "Ambiente Python creato")
    if _captured(io, [vpy, "-c", "import torch"]).returncode == 0:
        ok(io, "torch già installato")
    else:
        io.say("  Installo torch (versione per CPU, qualche centinaio di MB)…")
        if _shown(io, [vpy, "-m", "pip", "install", "--no-cache-dir", "torch", "--index-url", TORCH_INDEX]) != 0:
            ko(io, "Installazione di torch non riuscita (serve internet).")
            return False
        ok(io, "torch installato")
    io.say("  Installo o aggiorno nowfrog foto e le sue librerie (se è già tutto a posto è veloce)…")
    if _shown(io, [vpy, "-m", "pip", "install", "--no-cache-dir", "-e", f"{ctx.here}[ml,dev]"]) != 0:
        ko(io, "Installazione delle librerie non riuscita (serve internet).")
        return False
    ok(io, "Librerie installate")
    io.say("  Scarico i modelli (volti, concetti, testo nelle foto); se ci sono già, li verifico soltanto…")
    if _shown(io, [vpy, "-m", "nfphotos", "--config", ctx.config, "models", "--all"],
              cwd=str(ctx.state), env=_utf8_env()) != 0:
        ko(io, "Download dei modelli non riuscito (serve internet).")
        return False
    ok(io, "Modelli pronti")
    return True


# --- step 6: restore from the library ----------------------------------------------------------

def step_restore(ctx: Ctx) -> bool:
    io = ctx.io
    bdir = ctx.root / BACKUP_DIR
    res = restore_state(ctx.state, bdir, ask=lambda q: ask_yes(io, "  " + q.replace("\n", "\n  "), default=False),
                        say=lambda s: io.say("  " + s))
    if res == "failed":
        ko(io, f"Ripristino non riuscito. In Drive, clic destro su '{BACKUP_DIR}' nella libreria → "
               "'Rendi disponibile offline', aspetta che sia scaricata e riprova.")
        return False
    ok(io, {"none": "Nessuno stato da ripristinare", "kept": "Indice di questo PC tenuto",
            "restored": "Stato ripristinato dalla libreria"}[res])
    return True


# --- step 7: dry run and launcher --------------------------------------------------------------

def step_final(ctx: Ctx) -> bool:
    io = ctx.io
    io.say("  Prova generale (non cambia niente):")
    rc = _shown(io, [ctx.venv_py, "-m", "nfphotos", "--config", ctx.config, "process", "--dry-run"],
                cwd=str(ctx.state), env=_utf8_env())
    if rc != 0:
        ko(io, "La prova generale ha segnalato un problema (vedi sopra).")
        return False
    ok(io, "Prova generale riuscita")
    src, dst = ctx.here / LAUNCHER, ctx.root / LAUNCHER
    if src.is_file():
        same = dst.is_file() and dst.read_bytes() == src.read_bytes()
        if same:
            ok(io, f"'{LAUNCHER}' è già nella libreria ed è aggiornato")
        else:
            what = "aggiorno" if dst.exists() else "copio"
            if ask_yes(io, f"  Ne {what} una copia nella cartella della libreria ({ctx.root.name}), "
                           "così la trovi insieme alle foto?"):
                atomic_copy(src, dst)
                ok(io, f"'{LAUNCHER}' copiato in {ctx.root}")
    return True


STEPS = [
    (2, "Node.js", step_node),
    (3, "Google Drive e libreria", step_library),
    (4, "Cloudflare", step_cloudflare),
    (5, "Ambiente Python e modelli", step_venv),
    (6, "Ripristino dello stato", step_restore),
    (7, "Prova generale", step_final),
]


def run_wizard(ctx: Ctx) -> int:
    io = ctx.io
    io.say("Installazione di nowfrog foto. Ogni passo controlla cosa c'è già e salta quello che è a posto.")
    header(io, 1, "Python")
    if not step_python(ctx):
        return 1
    ctx.results.append(("Python", True))
    for n, title, fn in STEPS:
        header(io, n, title)
        while True:
            done = fn(ctx)
            if done or fn in (step_node, step_library, step_cloudflare) or not retry(io):
                break
        ctx.results.append((title, done))
        if not done:
            io.say("")
            io.say(f"{KO} Installazione interrotta al passo {n} ({title}). Rilancia '{health.INSTALLER}' "
                   "quando hai sistemato: i passi già fatti vengono saltati.")
            return 1
    io.say("")
    for title, done in ctx.results:
        io.say(f"  {OK if done else KO} {title}")
    io.say("")
    io.say(f"Tutto pronto: fai doppio clic su '{LAUNCHER}' (nella cartella {ctx.root}).")
    return 0


def default_ctx(io: IO | None = None) -> Ctx:
    here = Path(__file__).resolve().parents[1]
    state = load_state_dir()
    # The base interpreter, never a venv's (the wizard may recreate the nowfrog venv it would be running from).
    python = getattr(sys, "_base_executable", None) or sys.executable
    return Ctx(io=io or IO(), here=here, state=state, config=default_config_path(),
               worker=here.parents[1] / "worker", python=python)


def main() -> int:
    for s in (sys.stdout, sys.stderr):
        try:
            s.reconfigure(encoding="utf-8", errors="replace")
        except (AttributeError, ValueError):
            pass
    ctx = default_ctx()
    try:
        return run_wizard(ctx)
    except KeyboardInterrupt:
        print("\nInterrotto.", flush=True)
        return 130
    except Exception:
        return health.crash(ctx.state, ["setup"], setup=True)


if __name__ == "__main__":
    raise SystemExit(main())
