"""Target names and folders: root/YYYY/YYYY-MM-DD_HHMMSS[_N].ext"""
from __future__ import annotations

from datetime import datetime
import re
from pathlib import Path

_EXT_ALIASES = {".jpeg": ".jpg", ".jpe": ".jpg", ".heic": ".jpg", ".heif": ".jpg"}


def normalise_ext(ext: str) -> str:
    ext = ext.lower()
    if not ext.startswith("."):
        ext = "." + ext
    return _EXT_ALIASES.get(ext, ext)


def target_name(dt: datetime, ext: str, taken: set[str]) -> str:
    ext = normalise_ext(ext)
    used = {t.lower() for t in taken}
    stem = dt.strftime("%Y-%m-%d_%H%M%S")
    name = stem + ext
    n = 2
    while name.lower() in used:
        name = f"{stem}_{n}{ext}"
        n += 1
    return name


def target_dir(root: Path, dt: datetime) -> Path:
    return Path(root) / f"{dt.year:04d}"


FINAL_NAME = re.compile(r"^\d{4}-\d{2}-\d{2}_\d{6}(_\d+)?\.(jpg|png|mov|mp4)$")


def is_final_name(name: str) -> bool:
    return FINAL_NAME.match(name) is not None


def keeps_name(name: str, dt: datetime) -> bool:
    """A file already named for its own capture date keeps its name (no _2 churn)."""
    return is_final_name(name) and name.startswith(dt.strftime("%Y-%m-%d_%H%M%S"))
