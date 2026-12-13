from pathlib import Path

import nfphotos.models as models
from nfphotos.cli import main


def test_models_command_needs_no_library(tmp_path: Path, monkeypatch):
    toml = tmp_path / "config.toml"
    toml.write_text(f'parent = "{(tmp_path / "missing").as_posix()}"\nstate_dir = "{(tmp_path / "st").as_posix()}"\n')
    got = []
    monkeypatch.setattr(models, "ensure_models", lambda d, **k: got.append(Path(d)) or {})
    assert main(["--config", str(toml), "models"]) == 0
    assert got == [tmp_path / "st" / "models"]


def test_missing_library_is_clear_message_not_traceback(tmp_path: Path, capsys):
    toml = tmp_path / "config.toml"
    toml.write_text(f'parent = "{(tmp_path / "missing").as_posix()}"\nstate_dir = "{(tmp_path / "st").as_posix()}"\n')
    assert main(["--config", str(toml), "process", "--dry-run"]) == 2
    assert "Cartella non trovata" in capsys.readouterr().out


from datetime import date, datetime

import pytest

from fixtures import make_jpeg

from nfphotos.cli import run_process
from nfphotos.config import LAST_UPDATE, MARKER, make_config


@pytest.fixture
def lib(tmp_path: Path):
    root = tmp_path / "Backups" / "Photos Archive"
    root.mkdir(parents=True)
    return make_config(root, state_dir=tmp_path / "st")


def test_process_keeps_the_root_name_and_writes_marker_and_last_update(lib):
    make_jpeg(lib.root / "a.jpg", datetime(2019, 8, 14, 18, 32, 5))
    summary, root = run_process(lib, [], dry_run=False, today=date(2026, 12, 14), publish=False)
    assert summary.processed == 1
    assert root == lib.root and root.name == "Photos Archive"
    assert (root / MARKER).is_file()
    assert (root / "2019" / "2019-08-14_183205.jpg").is_file()
    text = (root / LAST_UPDATE).read_text(encoding="utf-8")
    assert text.startswith("Ultimo aggiornamento: 14-12-2026\n")
    assert "Elaborati: 1" in text and "Senza data: 0" in text


def test_last_update_is_overwritten_by_the_next_run_that_changes_something(lib):
    make_jpeg(lib.root / "a.jpg", datetime(2019, 8, 14, 18, 32, 5))
    run_process(lib, [], dry_run=False, today=date(2026, 12, 14), publish=False)
    make_jpeg(lib.root / "b.jpg", datetime(2020, 1, 1, 10, 0, 0), color=(1, 2, 3))
    run_process(lib, [], dry_run=False, today=date(2026, 12, 20), publish=False)
    text = (lib.root / LAST_UPDATE).read_text(encoding="utf-8")
    assert text.startswith("Ultimo aggiornamento: 20-12-2026\n") and "14-12-2026" not in text


def test_dry_run_writes_nothing(lib):
    make_jpeg(lib.root / "a.jpg", datetime(2019, 8, 14, 18, 32, 5))
    summary, root = run_process(lib, [], dry_run=True, today=date(2026, 12, 14), publish=False)
    assert summary.processed == 1
    assert root == lib.root and lib.root.is_dir()
    assert not (lib.root / MARKER).exists()
    assert not (lib.root / LAST_UPDATE).exists()


def test_nothing_changed_no_last_update(lib):
    summary, root = run_process(lib, [], dry_run=False, today=date(2026, 12, 14), publish=False)
    assert summary.processed == 0
    assert root == lib.root and lib.root.is_dir()
    assert not (lib.root / LAST_UPDATE).exists()


def test_process_indexes_new_photos(lib):
    from test_index_ml import FakeModels
    from nfphotos.store import Store

    make_jpeg(lib.root / "a.jpg", datetime(2019, 8, 14, 18, 32, 5))
    summary, root = run_process(lib, [], dry_run=False, today=date(2026, 12, 12), models=FakeModels(), upload=False)
    with Store(lib.db_path) as s:
        assert [p["indexed"] for p in s.all_photos()] == [1]


class _R:
    def __init__(self, rc):
        self.returncode, self.stdout, self.stderr = rc, b"", b"no network"


def test_process_exports_and_uploads_manifest_last(lib):
    from test_index_ml import FakeModels

    make_jpeg(lib.root / "a.jpg", datetime(2019, 8, 14, 18, 32, 5))
    calls = []
    summary, root = run_process(lib, [], dry_run=False, today=date(2026, 12, 14), models=FakeModels(),
                                runner=lambda cmd, **kw: calls.append(cmd) or _R(0))
    names = [Path(c[c.index("--file") + 1]).name for c in calls]
    assert names == ["p0001.bin", "embeddings.f16", "vocab.f16", "vocab.json", "manifest.json"]
    assert summary.errors == [] and root.name == "Photos Archive"
    assert summary.labelled == 1 and summary.colored == 1
    text = summary.text()
    assert "Etichette calcolate: 1" in text and "Colori: 1" in text


def test_upload_failure_is_reported_and_last_update_still_written(lib):
    from test_index_ml import FakeModels

    make_jpeg(lib.root / "a.jpg", datetime(2019, 8, 14, 18, 32, 5))
    summary, root = run_process(lib, [], dry_run=False, today=date(2026, 12, 14), models=FakeModels(),
                                runner=lambda cmd, **kw: _R(1))
    assert any("caricamento" in e for e in summary.errors)
    assert root.name == "Photos Archive"
    assert "Errori: 1" in (root / LAST_UPDATE).read_text(encoding="utf-8")
