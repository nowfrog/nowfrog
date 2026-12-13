from pathlib import Path

import pytest

from nfphotos.config import MARKER, ConfigError, ensure_marker, load_config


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


def test_root_found_by_fixed_name(tmp_path: Path):
    toml = _parent_cfg(tmp_path)
    (tmp_path / "Backups" / "Photos Archive").mkdir()
    (tmp_path / "Backups" / "Photos Archive old").mkdir()
    (tmp_path / "Backups" / "Altro").mkdir()
    assert load_config(toml).root == tmp_path / "Backups" / "Photos Archive"


def test_root_found_by_old_dated_name(tmp_path: Path):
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
    (tmp_path / "Backups" / "Photos Archive (01-01-20)").mkdir()  # decoys matching the names
    (tmp_path / "Backups" / "Photos Archive").mkdir()
    assert load_config(toml).root == renamed


def test_no_root_is_clear_error(tmp_path: Path):
    with pytest.raises(ConfigError, match="Photos Archive"):
        load_config(_parent_cfg(tmp_path))


def test_two_candidates_is_clear_error(tmp_path: Path):
    toml = _parent_cfg(tmp_path)
    (tmp_path / "Backups" / "Photos Archive (12-12-26)").mkdir()
    (tmp_path / "Backups" / "Photos Archive").mkdir()
    with pytest.raises(ConfigError, match="2"):
        load_config(toml)
