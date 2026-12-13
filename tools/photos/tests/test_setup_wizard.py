"""Installer steps with scripted answers and fake commands: nothing real is installed or run."""
import subprocess
import tomllib
from datetime import datetime
from pathlib import Path

import pytest

from nfphotos import setup_wizard as wz
from nfphotos import statebackup
from nfphotos.config import MARKER
from nfphotos.store import Store

ACC = "0123456789abcdef0123456789abcdef"
LOGGED = f"You are logged in with an OAuth Token, associated with the email me@example.com.\n│ Mine │ {ACC} │\n"
NOT_LOGGED = "You are not authenticated. Please run `wrangler login`."


class FakeIO(wz.IO):
    def __init__(self, answers=(), tools=None, handler=None):
        self.answers = list(answers)
        self.out: list[str] = []
        self.cmds: list[list[str]] = []
        self.tools = dict(tools or {})
        self.handler = handler or (lambda cmd, kw: (0, ""))
        self.refreshed = 0

    def say(self, text=""):
        self.out.append(text)

    def ask(self, prompt):
        self.out.append(prompt)
        if not self.answers:
            raise AssertionError(f"unexpected question: {prompt}")
        return self.answers.pop(0)

    def run(self, cmd, **kw):
        cmd = [str(c) for c in cmd]
        self.cmds.append(cmd)
        rc, out = self.handler(cmd, kw)
        return subprocess.CompletedProcess(cmd, rc, out, "")

    def which(self, name):
        return self.tools.get(name)

    def refresh_path(self):
        self.refreshed += 1

    @property
    def text(self):
        return "\n".join(self.out)


def _ctx(tmp_path, io, **kw) -> wz.Ctx:
    here = tmp_path / "repo" / "tools" / "photos"
    here.mkdir(parents=True, exist_ok=True)
    (here / wz.LAUNCHER).write_text("@echo off\r\nrem launcher\r\n")
    worker = tmp_path / "repo" / "worker"
    worker.mkdir(exist_ok=True)
    st = tmp_path / "st"
    st.mkdir(exist_ok=True)
    return wz.Ctx(io=io, here=here, state=st, config=st / "config.toml", worker=worker, python="sys-python", **kw)


def _library(tmp_path) -> Path:
    root = tmp_path / "Drive" / "5 - Backups" / "Photos Archive"
    root.mkdir(parents=True)
    (root / MARKER).write_text("x")
    return root


def test_parse_yes():
    assert wz.parse_yes("", True) is True and wz.parse_yes("", False) is False
    assert wz.parse_yes(" Sì ", False) is True and wz.parse_yes("s", False) is True
    assert wz.parse_yes("N", True) is False and wz.parse_yes("forse", True) is None


def test_ask_yes_reasks_on_nonsense():
    io = FakeIO(["boh", "n"])
    assert wz.ask_yes(io, "Installo?") is False
    assert any("Rispondi" in o for o in io.out)


# --- Node.js ----------------------------------------------------------------------------------

def test_node_present_is_skipped(tmp_path):
    io = FakeIO(tools={"node": "node", "npx": "npx", "npm": "npm"}, handler=lambda c, k: (0, "v22.11.0\n"))
    assert wz.step_node(_ctx(tmp_path, io))
    assert "✓ Node.js v22.11.0" in io.text and not any(c[0] == "winget" for c in io.cmds)


def test_node_missing_installed_with_winget(tmp_path):
    io = FakeIO(["s"], tools={"winget": "winget"}, handler=lambda c, k: (0, "v22.11.0"))

    def handler(cmd, kw):
        if cmd[0] == "winget":
            io.tools.update(node="node", npx="npx", npm="npm")
        return 0, "v22.11.0"

    io.handler = handler
    assert wz.step_node(_ctx(tmp_path, io))
    assert io.cmds[0][:5] == ["winget", "install", "-e", "--id", "OpenJS.NodeJS.LTS"]
    assert io.refreshed >= 1


def test_node_too_old_without_winget_gives_link_and_can_quit(tmp_path):
    io = FakeIO(["esci"], tools={"node": "node", "npx": "npx", "npm": "npm"}, handler=lambda c, k: (0, "v18.19.0"))
    assert not wz.step_node(_ctx(tmp_path, io))
    assert "troppo vecchio" in io.text and wz.NODE_URL in io.text


def test_node_declined_winget_then_retry_after_manual_install(tmp_path):
    io = FakeIO(["n", ""], tools={"winget": "winget"}, handler=lambda c, k: (0, "v24.1.0"))
    orig_retry = wz.retry

    def ask(prompt):
        io.out.append(prompt)
        a = io.answers.pop(0)
        if "riprovare" in prompt:
            io.tools.update(node="node", npx="npx", npm="npm")
        return a

    io.ask = ask
    assert wz.step_node(_ctx(tmp_path, io))
    assert not any(c[0] == "winget" for c in io.cmds) and wz.retry is orig_retry


# --- library ------------------------------------------------------------------------------------

def test_resolve_library_from_parent_or_root(tmp_path):
    root = _library(tmp_path)
    assert wz.resolve_library(root.parent, "Photos Archive") == (root.parent, root)
    assert wz.resolve_library(Path(f'"{root}"'), "Photos Archive") == (root.parent, root)
    with pytest.raises(wz.ConfigError):
        wz.resolve_library(tmp_path / "nope", "Photos Archive")


def test_library_found_from_config_and_saved(tmp_path):
    root = _library(tmp_path)
    io = FakeIO()
    ctx = _ctx(tmp_path, io)
    ctx.config.write_text(f'parent = "{root.parent.as_posix()}"\nupload = false\n', encoding="utf-8")
    assert wz.step_library(ctx) and ctx.root == root
    assert tomllib.loads(ctx.config.read_text(encoding="utf-8")) == {"parent": root.parent.as_posix(),
                                                                       "upload": False}


def test_library_missing_drive_then_user_types_path(tmp_path, monkeypatch):
    monkeypatch.setattr(wz, "DEFAULT_PARENT", tmp_path / "G" / "Il mio Drive" / "5 - Backups")
    root = _library(tmp_path)
    io = FakeIO([str(root)])  # the user types the library folder itself
    ctx = _ctx(tmp_path, io)
    assert wz.step_library(ctx) and ctx.root == root
    assert "Google Drive per desktop" in io.text
    cfg = tomllib.loads(ctx.config.read_text(encoding="utf-8"))
    assert cfg == {"parent": root.parent.as_posix(), "name_prefix": "Photos Archive"}


def test_library_not_found_can_quit(tmp_path, monkeypatch):
    monkeypatch.setattr(wz, "DEFAULT_PARENT", tmp_path)
    io = FakeIO(["esci"])
    assert not wz.step_library(_ctx(tmp_path, io))
    assert "Nessuna cartella" in io.text


# --- Cloudflare ---------------------------------------------------------------------------------

def _wrangler(worker: Path):
    (worker / "node_modules" / "wrangler").mkdir(parents=True, exist_ok=True)
    (worker / "node_modules" / "wrangler" / "package.json").write_text("{}")


def test_cloudflare_skipped_when_upload_off(tmp_path):
    io = FakeIO()
    ctx = _ctx(tmp_path, io)
    ctx.config.write_text("upload = false\n")
    assert wz.step_cloudflare(ctx) and io.cmds == []


def test_cloudflare_installs_deps_then_logs_in(tmp_path):
    state = {"logged": False}
    io = FakeIO(["s"], tools={"npm": "npm", "npx": "npx"})
    ctx = _ctx(tmp_path, io)

    def handler(cmd, kw):
        if cmd[:2] == ["npm", "ci"]:
            assert kw["cwd"] == str(ctx.worker)
            _wrangler(ctx.worker)
        if cmd[1:] == ["wrangler", "login"]:
            state["logged"] = True
        if cmd[1:] == ["wrangler", "whoami"]:
            return 0, LOGGED if state["logged"] else NOT_LOGGED
        return 0, ""

    io.handler = handler
    assert wz.step_cloudflare(ctx)
    assert [c[1:] for c in io.cmds if c[0] == "npx"] == [["wrangler", "whoami"], ["wrangler", "login"],
                                                         ["wrangler", "whoami"]]
    assert "me@example.com" in io.text


def test_cloudflare_already_logged_in_asks_nothing(tmp_path):
    io = FakeIO(tools={"npx": "npx"}, handler=lambda c, k: (0, LOGGED))
    ctx = _ctx(tmp_path, io)
    _wrangler(ctx.worker)
    assert wz.step_cloudflare(ctx)
    assert io.cmds == [["npx", "wrangler", "whoami"]]


def test_cloudflare_wrong_account_offers_relogin(tmp_path):
    io = FakeIO(["n", "esci"], tools={"npx": "npx"}, handler=lambda c, k: (0, LOGGED))
    ctx = _ctx(tmp_path, io)
    _wrangler(ctx.worker)
    (ctx.worker / "wrangler.jsonc").write_text('{ "account_id": "' + "f" * 32 + '" }')
    assert not wz.step_cloudflare(ctx)
    assert "f" * 32 in io.text


def test_cloudflare_offline_can_retry(tmp_path):
    calls = iter([(1, "fetch failed"), (0, LOGGED)])
    io = FakeIO([""], tools={"npx": "npx"}, handler=lambda c, k: next(calls))
    ctx = _ctx(tmp_path, io)
    _wrangler(ctx.worker)
    assert wz.step_cloudflare(ctx)
    assert "internet" in io.text


# --- venv ---------------------------------------------------------------------------------------

def _venv_handler(ctx, torch_ok=True, fail=None):
    def handler(cmd, kw):
        if fail and fail(cmd):
            return 1, ""
        if cmd[1:3] == ["-m", "venv"]:
            ctx.venv_py.parent.mkdir(parents=True, exist_ok=True)
            ctx.venv_py.write_text("")
        if cmd[1:] == ["--version"]:
            return 0, "Python 3.12.8"
        if cmd[1:] == ["-c", "import torch"]:
            return (0 if torch_ok else 1), ""
        return 0, ""
    return handler


def test_venv_fresh_install(tmp_path):
    io = FakeIO()
    ctx = _ctx(tmp_path, io)
    io.handler = _venv_handler(ctx, torch_ok=False)
    assert wz.step_venv(ctx)
    flat = [" ".join(c) for c in io.cmds]
    assert flat[0] == f"sys-python -m venv --clear {ctx.venv}"
    assert any("--index-url " + wz.TORCH_INDEX in c for c in flat)
    assert any(c.endswith(f"-e {ctx.here}[ml,dev]") for c in flat)
    assert flat[-1].endswith("models --all")


def test_venv_present_skips_creation_and_torch(tmp_path):
    io = FakeIO()
    ctx = _ctx(tmp_path, io)
    ctx.venv_py.parent.mkdir(parents=True)
    ctx.venv_py.write_text("")
    io.handler = _venv_handler(ctx)
    assert wz.step_venv(ctx)
    flat = [" ".join(c) for c in io.cmds]
    assert not any("-m venv" in c for c in flat) and not any("--index-url" in c for c in flat)
    assert any("-e " in c for c in flat) and "già presente" in io.text and "torch già installato" in io.text


def test_venv_pip_failure_is_reported(tmp_path):
    io = FakeIO()
    ctx = _ctx(tmp_path, io)
    io.handler = _venv_handler(ctx, fail=lambda c: "-e" in c)
    assert not wz.step_venv(ctx)
    assert "✗ Installazione delle librerie non riuscita" in io.text


# --- restore and final ---------------------------------------------------------------------------

def _backup_in(root: Path, tmp_path: Path) -> None:
    old = tmp_path / "oldpc"
    with Store(old / "index.db") as s:
        s.db.execute("INSERT INTO photos(id, src_hash, rel_path, kind) VALUES('a','h','2020/a.jpg','photo')")
        s.db.commit()
    statebackup.backup_state(old, root, now=datetime(2026, 12, 13, 9, 0))


def test_restore_step_restores_on_new_pc(tmp_path):
    root = _library(tmp_path)
    _backup_in(root, tmp_path)
    io = FakeIO()
    ctx = _ctx(tmp_path, io, root=root)
    assert wz.step_restore(ctx)
    assert (ctx.state / "index.db").is_file() and "✓ Stato ripristinato" in io.text


def test_restore_step_asks_before_replacing_and_default_is_no(tmp_path):
    import os

    root = _library(tmp_path)
    _backup_in(root, tmp_path)
    io = FakeIO([""])
    ctx = _ctx(tmp_path, io, root=root)
    with Store(ctx.state / "index.db"):
        pass
    os.utime(ctx.state / "index.db", (datetime(2026, 12, 1).timestamp(),) * 2)
    assert wz.step_restore(ctx)
    assert "[s/N]" in io.text and "✓ Indice di questo PC tenuto" in io.text


def test_restore_step_without_backup(tmp_path):
    io = FakeIO()
    assert wz.step_restore(_ctx(tmp_path, io, root=_library(tmp_path)))
    assert "Nessuno stato" in io.text


def test_final_step_dry_run_and_launcher_copy(tmp_path):
    root = _library(tmp_path)
    io = FakeIO(["s"])
    ctx = _ctx(tmp_path, io, root=root)
    assert wz.step_final(ctx)
    dry = io.cmds[0]
    assert dry[-2:] == ["process", "--dry-run"] and dry[0] == str(ctx.venv_py)
    assert (root / wz.LAUNCHER).read_bytes() == (ctx.here / wz.LAUNCHER).read_bytes()
    io2 = FakeIO()  # already up to date: no question
    ctx.io = io2
    assert wz.step_final(ctx) and "già nella libreria" in io2.text


def test_final_step_dry_run_failure(tmp_path):
    io = FakeIO(handler=lambda c, k: (2, ""))
    assert not wz.step_final(_ctx(tmp_path, io, root=_library(tmp_path)))


def test_whole_wizard_happy_path(tmp_path, monkeypatch):
    root = _library(tmp_path)
    io = FakeIO(["s"], tools={"node": "node", "npx": "npx", "npm": "npm"})
    ctx = _ctx(tmp_path, io)
    ctx.config.write_text(f'parent = "{root.parent.as_posix()}"\n', encoding="utf-8")
    _wrangler(ctx.worker)
    venv = _venv_handler(ctx)

    def handler(cmd, kw):
        if cmd[0] == "node":
            return 0, "v22.0.0"
        if cmd[0] == "npx":
            return 0, LOGGED
        return venv(cmd, kw)

    io.handler = handler
    assert wz.run_wizard(ctx) == 0
    assert "Tutto pronto: fai doppio clic su 'Elabora foto.cmd'" in io.text
    assert io.text.count("✗") == 0


def test_whole_wizard_stops_at_a_failed_step(tmp_path, monkeypatch):
    monkeypatch.setattr(wz, "DEFAULT_PARENT", tmp_path / "missing")
    io = FakeIO(["esci"], tools={"node": "node", "npx": "npx", "npm": "npm"}, handler=lambda c, k: (0, "v22.0.0"))
    assert wz.run_wizard(_ctx(tmp_path, io)) == 1
    assert "interrotta al passo 3" in io.text
