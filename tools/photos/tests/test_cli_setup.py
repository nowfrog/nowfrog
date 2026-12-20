"""cli.main around a run: health checks before, state backup after, friendly crashes."""
from pathlib import Path

import pytest

import nfphotos.cli as cli
import nfphotos.health as health
import nfphotos.models as models
import nfphotos.statebackup as statebackup
from nfphotos.ingest import Summary


@pytest.fixture
def toml(tmp_path: Path) -> Path:
    root = tmp_path / "Backups" / "Photos Archive"
    root.mkdir(parents=True)
    (root / ".nowfrog-photos").write_text("x")
    t = tmp_path / "config.toml"
    t.write_text(f'parent = "{(tmp_path / "Backups").as_posix()}"\nstate_dir = "{(tmp_path / "st").as_posix()}"\n')
    return t


@pytest.fixture
def fake_run(monkeypatch):
    calls = []

    def run(cfg, paths, dry_run, **kw):
        calls.append(dry_run)
        return Summary(), cfg.root

    monkeypatch.setattr(cli, "run_process", run)
    return calls


def test_real_run_checks_health_then_backs_up(toml, tmp_path, monkeypatch, fake_run):
    monkeypatch.setattr(health, "preflight", lambda cfg, **kw: [])
    backups = []
    monkeypatch.setattr(statebackup, "backup_after_run", lambda st, root: backups.append((st, root)) or True)
    assert cli.main(["--config", str(toml), "process"]) == 0
    assert fake_run == [False]
    assert backups == [(tmp_path / "st", tmp_path / "Backups" / "Photos Archive")]


def test_failed_health_check_stops_before_touching_anything(toml, monkeypatch, fake_run, capsys):
    monkeypatch.setattr(health, "preflight", lambda cfg, **kw: ["Non sei collegato a Cloudflare."])
    monkeypatch.setattr(statebackup, "backup_after_run", lambda *a: pytest.fail("no backup"))
    assert cli.main(["--config", str(toml), "process"]) == 3
    out = capsys.readouterr().out
    assert fake_run == [] and "Cloudflare" in out and health.INSTALLER in out


def test_dry_run_neither_checks_nor_backs_up(toml, monkeypatch, fake_run):
    monkeypatch.setattr(health, "preflight", lambda *a, **k: pytest.fail("no preflight on a dry run"))
    monkeypatch.setattr(statebackup, "backup_after_run", lambda *a: pytest.fail("no backup on a dry run"))
    assert cli.main(["--config", str(toml), "process", "--dry-run"]) == 0
    assert fake_run == [True]


def test_unexpected_exception_is_friendly_and_logged(toml, tmp_path, monkeypatch, capsys):
    monkeypatch.setattr(health, "preflight", lambda cfg, **kw: [])

    def boom(*a, **k):
        raise ZeroDivisionError("division by zero")

    monkeypatch.setattr(cli, "run_process", boom)
    assert cli.main(["--config", str(toml), "process"]) == 1
    out = capsys.readouterr()
    assert "unexpected went wrong" in out.out and "Traceback" not in out.out + out.err
    log = (tmp_path / "st" / "errori.log").read_text(encoding="utf-8")
    assert "Traceback" in log and "ZeroDivisionError" in log


def test_ctrl_c_is_quiet(toml, monkeypatch, capsys):
    monkeypatch.setattr(health, "preflight", lambda cfg, **kw: [])

    def stop(*a, **k):
        raise KeyboardInterrupt

    monkeypatch.setattr(cli, "run_process", stop)
    assert cli.main(["--config", str(toml), "process"]) == 130
    assert "Stopped" in capsys.readouterr().out


def test_missing_library_suggests_the_installer(tmp_path, capsys):
    t = tmp_path / "config.toml"
    t.write_text(f'parent = "{(tmp_path / "missing").as_posix()}"\nstate_dir = "{(tmp_path / "st").as_posix()}"\n')
    assert cli.main(["--config", str(t), "process"]) == 2
    out = capsys.readouterr().out
    assert "Folder not found" in out and health.INSTALLER in out


def test_models_all_prefetches_ml_weights(tmp_path, monkeypatch):
    t = tmp_path / "config.toml"
    t.write_text(f'state_dir = "{(tmp_path / "st").as_posix()}"\n')
    got = []
    monkeypatch.setattr(models, "ensure_models", lambda d, **k: got.append(("faces", Path(d))) or {})
    monkeypatch.setattr(models, "prefetch_ml", lambda d: got.append(("ml", Path(d))))
    assert cli.main(["--config", str(t), "models", "--all"]) == 0
    assert got == [("faces", tmp_path / "st" / "models"), ("ml", tmp_path / "st" / "models")]


def test_models_without_all_skips_ml_weights(tmp_path, monkeypatch):
    t = tmp_path / "config.toml"
    t.write_text(f'state_dir = "{(tmp_path / "st").as_posix()}"\n')
    monkeypatch.setattr(models, "ensure_models", lambda d, **k: {})
    monkeypatch.setattr(models, "prefetch_ml", lambda d: pytest.fail("not without --all"))
    assert cli.main(["--config", str(t), "models"]) == 0


def test_fetch_progress_line():
    assert models.progress_line(5 * 2**20, 10 * 2**20) == "  5.0 / 10.0 MB (50%)"
    assert models.progress_line(3 * 2**20, 0) == "  3.0 MB"


def test_broken_environment_import_error_is_friendly(tmp_path, monkeypatch, capsys):
    import sys

    import nfphotos.__main__ as entry

    monkeypatch.setenv("LOCALAPPDATA", str(tmp_path))
    monkeypatch.setitem(sys.modules, "nfphotos.cli", None)  # import fails like a missing package would
    assert entry._run() == 1
    assert "unexpected went wrong" in capsys.readouterr().out
    assert "ModuleNotFoundError" in (tmp_path / "nowfrog-photos" / "errori.log").read_text(encoding="utf-8")
