"""Configuration: where the library lives and the folders derived from it.

config.toml lives in %LOCALAPPDATA%\\nowfrog-photos\\. The library root is the folder
`<name_prefix>` ("Photos Archive") in `parent`. Its name never changes (a PC mirror of Drive copies
by relative path, so a rename would recopy the whole archive); each run that changed something
writes `Ultimo aggiornamento.txt` in it instead. It is found by the marker file `.nowfrog-photos`
inside it, falling back to the single folder named `<name_prefix>` or, from before the fixed name,
`<name_prefix> (DD-MM-YY)`. An explicit `root` key overrides the lookup.
New files are dropped loose into the root; they are renamed and moved into root/YYYY/
(or root/Senza data/ when they have no capture date).
"""
from __future__ import annotations

import os
import re
import tomllib
from dataclasses import dataclass
from datetime import date
from pathlib import Path

DEFAULT_PARENT = Path(r"G:\Il mio Drive\5 - Backups")
DEFAULT_PREFIX = "Photos Archive"
MARKER = ".nowfrog-photos"
LAST_UPDATE = "Ultimo aggiornamento.txt"


class ConfigError(RuntimeError):
    pass


def default_state_dir() -> Path:
    base = os.environ.get("LOCALAPPDATA") or str(Path.home() / "AppData" / "Local")
    return Path(base) / "nowfrog-photos"


def default_config_path() -> Path:
    return default_state_dir() / "config.toml"


@dataclass(frozen=True)
class Config:
    root: Path  # new files are dropped loose here; library is root/YYYY/ and root/Senza data/
    nodate: Path
    state_dir: Path
    r2_prefix: str = "photos/v1"
    name_prefix: str = DEFAULT_PREFIX
    upload: bool = True  # config.toml `upload = false`: index and export locally, publish nothing
    # config.toml `convert_videos = true`: videos the iPhone can't play are filed as H.264/AAC MP4 (videocompat.py)
    convert_videos: bool = False
    # config.toml `atlas_dir`: where Atlas keeps its boundaries (downloads and built packs); default state_dir/atlas
    boundaries_dir: Path | None = None
    # config.toml `atlas_countries = ["JPN", ...]`: countries whose units are built for marking by hand without photos
    atlas_countries: tuple[str, ...] = ()

    @property
    def atlas_dir(self) -> Path:
        return self.boundaries_dir or self.state_dir / "atlas"

    @property
    def db_path(self) -> Path:
        return self.state_dir / "index.db"

    @property
    def models_dir(self) -> Path:
        return self.state_dir / "models"

    @property
    def export_dir(self) -> Path:
        return self.state_dir / "export"


def make_config(root: Path, state_dir: Path | None = None, r2_prefix: str = "photos/v1",
                name_prefix: str = DEFAULT_PREFIX, upload: bool = True, convert_videos: bool = False,
                atlas_dir: Path | None = None, atlas_countries=()) -> Config:
    return Config(
        root=Path(root),
        nodate=Path(root) / "Senza data",
        state_dir=Path(state_dir) if state_dir else default_state_dir(),
        r2_prefix=r2_prefix,
        name_prefix=name_prefix,
        upload=upload,
        convert_videos=convert_videos,
        boundaries_dir=Path(atlas_dir) if atlas_dir else None,
        atlas_countries=_iso3_list(atlas_countries),
    )


def _iso3_list(values) -> tuple[str, ...]:
    """ISO 3166-1 alpha-3 codes, upper case; anything else is ignored."""
    import re

    if isinstance(values, str):
        values = [values]
    return tuple(dict.fromkeys(v.strip().upper() for v in values or ()
                               if isinstance(v, str) and re.fullmatch(r"[A-Za-z]{3}", v.strip())))


def find_root(parent: Path, prefix: str) -> Path:
    parent = Path(parent)
    if not parent.is_dir():
        raise ConfigError(f"Folder not found: {parent} (check 'parent' in config.toml)")
    dirs = [d for d in parent.iterdir() if d.is_dir()]
    marked = [d for d in dirs if (d / MARKER).is_file()]
    if len(marked) == 1:
        return marked[0]
    if len(marked) > 1:
        raise ConfigError(f"{len(marked)} folders in {parent} have the marker {MARKER}: "
                          + ", ".join(d.name for d in marked) + ". Keep only one.")
    pat = re.compile(rf"^{re.escape(prefix)}( \(\d{{2}}-\d{{2}}-\d{{2}}\))?$")
    named = [d for d in dirs if pat.match(d.name)]
    if len(named) == 1:
        return named[0]
    if not named:
        raise ConfigError(f"No folder '{prefix}' in {parent}.")
    raise ConfigError(f"{len(named)} folders '{prefix}' in {parent}: "
                      + ", ".join(d.name for d in named) + ". Keep only one, or add the marker "
                      + f"{MARKER} to the right one.")


def read_settings(path: Path | None = None) -> dict:
    path = Path(path) if path else default_config_path()
    if path.is_file():
        return tomllib.loads(path.read_text(encoding="utf-8-sig"))
    return {}


def load_state_dir(path: Path | None = None) -> Path:
    """State folder only (no library lookup): for commands that never touch photos."""
    data = read_settings(path)
    return Path(data["state_dir"]) if data.get("state_dir") else default_state_dir()


def load_export_config(path: Path | None = None) -> Config:
    """Config for commands that only export/upload (state folder, R2 prefix, upload switch):
    the library root is not looked up, so it need not exist. Never use its `root`."""
    data = read_settings(path)
    return make_config(
        root=Path(data.get("root") or data.get("parent", DEFAULT_PARENT)),
        state_dir=Path(data["state_dir"]) if data.get("state_dir") else None,
        r2_prefix=data.get("r2_prefix", "photos/v1"),
        name_prefix=data.get("name_prefix", DEFAULT_PREFIX),
        upload=bool(data.get("upload", True)),
        atlas_dir=data.get("atlas_dir"),
        atlas_countries=data.get("atlas_countries", ()),
    )


def load_config(path: Path | None = None) -> Config:
    data = read_settings(path)
    prefix = data.get("name_prefix", DEFAULT_PREFIX)
    if data.get("root"):
        root = Path(data["root"])
    else:
        root = find_root(Path(data.get("parent", DEFAULT_PARENT)), prefix)
    return make_config(
        root=root,
        state_dir=Path(data["state_dir"]) if data.get("state_dir") else None,
        r2_prefix=data.get("r2_prefix", "photos/v1"),
        name_prefix=prefix,
        upload=bool(data.get("upload", True)),
        convert_videos=bool(data.get("convert_videos", False)),
        atlas_dir=data.get("atlas_dir"),
        atlas_countries=data.get("atlas_countries", ()),
    )


def ensure_marker(cfg: Config) -> None:
    m = cfg.root / MARKER
    if not m.exists():
        m.write_text("nowfrog Photos library root (do not delete)\n", encoding="utf-8")


def write_last_update(cfg: Config, summary: str, today: date | None = None) -> Path | None:
    """Overwrite `Ultimo aggiornamento.txt` in the root: the date (DD-MM-YYYY) and the run's counts.
    Never raises: a locked file only warns."""
    f = cfg.root / LAST_UPDATE
    text = f"Last update: {(today or date.today()):%d-%m-%Y}\n\n{summary.rstrip()}\n"
    try:
        f.write_text(text, encoding="utf-8")
    except OSError as e:
        print(f"Warning: could not write '{LAST_UPDATE}' ({e}).", flush=True)
        return None
    return f
