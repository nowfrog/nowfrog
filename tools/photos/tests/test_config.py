from datetime import date
from pathlib import Path

import pytest

from nfphotos.config import MARKER, ConfigError, ensure_marker, load_config, rename_root


def _toml(tmp_path: Path, body: str) -> Path:
    p = tmp_path / "config.toml"
    p.write_text(body, encoding="utf-8")
    return p


def _parent_cfg(tmp_path: Path) -> Path:
    parent = tmp_path / "Backups"
    parent.mkdir(exist_ok=True)
    return _toml(tmp_path, f'parent = "{parent.as_posix()}"\nstate_dir = "{(tmp_path / "st").as_posix()}"\n')


def test_explicit_root(tmp_path: Path):
    root = tmp_path / "Foto"
    cfg = load_config(_toml(tmp_path, f'root = "{root.as_posix()}"\n'))
    assert cfg.root == root
    assert cfg.nodate == root / "Senza data"
    assert cfg.r2_prefix == "photos/v1"
    assert not hasattr(cfg, "inbox")


def test_state_dir_override(tmp_path: Path):
    cfg = load_config(_toml(tmp_path, f'root = "{(tmp_path / "F").as_posix()}"\nstate_dir = "{(tmp_path / "st").as_posix()}"\n'))
    assert cfg.state_dir == tmp_path / "st"


def test_root_found_by_name_pattern(tmp_path: Path):
    toml = _parent_cfg(tmp_path)
    (tmp_path / "Backups" / "Photos Archive (12-12-26)").mkdir()
    (tmp_path / "Backups" / "Photos Archive old").mkdir()
    (tmp_path / "Backups" / "Altro").mkdir()
    assert load_config(toml).root == tmp_path / "Backups" / "Photos Archive (12-12-26)"


def test_root_found_by_marker_after_rename(tmp_path: Path):
    toml = _parent_cfg(tmp_path)
    root = tmp_path / "Backups" / "Photos Archive (12-12-26)"
    root.mkdir()
    ensure_marker(load_config(toml))
    assert (root / MARKER).exists()
    renamed = root.rename(tmp_path / "Backups" / "Archivio rinominato a mano")
    (tmp_path / "Backups" / "Photos Archive (01-01-20)").mkdir()  # decoy matching the pattern
    assert load_config(toml).root == renamed


def test_no_root_is_clear_error(tmp_path: Path):
    with pytest.raises(ConfigError, match="Photos Archive"):
        load_config(_parent_cfg(tmp_path))


def test_two_candidates_is_clear_error(tmp_path: Path):
    toml = _parent_cfg(tmp_path)
    (tmp_path / "Backups" / "Photos Archive (12-12-26)").mkdir()
    (tmp_path / "Backups" / "Photos Archive (13-12-26)").mkdir()
    with pytest.raises(ConfigError, match="2"):
        load_config(toml)


def test_rename_root_to_today(tmp_path: Path):
    toml = _parent_cfg(tmp_path)
    (tmp_path / "Backups" / "Photos Archive (12-12-26)").mkdir()
    new = rename_root(load_config(toml), date(2026, 12, 14))
    assert new == tmp_path / "Backups" / "Photos Archive (14-12-26)"
    assert new.is_dir() and not (tmp_path / "Backups" / "Photos Archive (12-12-26)").exists()


def test_rename_root_same_day_is_noop(tmp_path: Path):
    toml = _parent_cfg(tmp_path)
    root = tmp_path / "Backups" / "Photos Archive (14-12-26)"
    root.mkdir()
    assert rename_root(load_config(toml), date(2026, 12, 14)) == root


def test_rename_root_failure_warns(tmp_path: Path, monkeypatch, capsys):
    toml = _parent_cfg(tmp_path)
    root = tmp_path / "Backups" / "Photos Archive (12-12-26)"
    root.mkdir()
    cfg = load_config(toml)

    def locked(self, target):
        raise PermissionError("in use by Drive sync")

    monkeypatch.setattr(Path, "rename", locked)
    assert rename_root(cfg, date(2026, 12, 14)) == root
    assert "Attenzione" in capsys.readouterr().out
    assert root.is_dir()


def test_config_with_utf8_bom(tmp_path: Path):
    # PowerShell 5.1 `Set-Content -Encoding utf8` writes a BOM.
    p = tmp_path / "config.toml"
    p.write_bytes(b"\xef\xbb\xbf" + f'root = "{(tmp_path / "F").as_posix()}"\n'.encode())
    assert load_config(p).root == tmp_path / "F"


def test_upload_can_be_switched_off(tmp_path: Path):
    cfg = load_config(_toml(tmp_path, f'root = "{(tmp_path / "F").as_posix()}"\nupload = false\n'))
    assert cfg.upload is False
    assert load_config(_toml(tmp_path, f'root = "{(tmp_path / "F").as_posix()}"\n')).upload is True
