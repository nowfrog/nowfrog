"""Camera device of a photo or video, for the app's Camera filter: "<Make> <Model>" plus the lens.

Photos: EXIF Make (0x010F) / Model (0x0110) and LensModel (0xA434, Exif IFD). Videos: the QuickTime
com.apple.quicktime.make / .model tags in ffmpeg's metadata dump (Android videos usually have none).
Read at export time and remembered in index.db (cameras table), so already-indexed photos are filled
in once without running the ML index again.
"""
from __future__ import annotations

import re
from pathlib import Path

from PIL import Image

from .dates import _heif_registered, probe

_MAKE = 0x010F
_MODEL = 0x0110
_EXIF_IFD = 0x8769
_LENS_MODEL = 0xA434
_MAX = 80


def _clean(v) -> str:
    if isinstance(v, bytes):
        v = v.decode("utf-8", "replace")
    if not isinstance(v, str):
        return ""
    return " ".join(v.replace("\x00", " ").split())[:_MAX]


def camera_name(make, model) -> str | None:
    """"Apple" + "iPhone 15 Pro" → "Apple iPhone 15 Pro"; a model that already starts with the make
    ("Canon" + "Canon EOS 5D") or with its first word ("NIKON CORPORATION" + "NIKON D750") stays as is."""
    mk, md = _clean(make), _clean(model)
    if not md:
        return mk or None
    if not mk:
        return md
    first = mk.split()[0]
    low = md.lower()
    if low.startswith(mk.lower()) or low.startswith(first.lower() + " "):
        return md
    return f"{mk} {md}"


_QT_MAKE = re.compile(r"com\.apple\.quicktime\.make\s*:\s*(.+)")
_QT_MODEL = re.compile(r"com\.apple\.quicktime\.model\s*:\s*(.+)")


def video_camera(info: str) -> str | None:
    mk, md = _QT_MAKE.search(info), _QT_MODEL.search(info)
    return camera_name(mk.group(1) if mk else None, md.group(1) if md else None)


def read_camera(path: Path, kind: str) -> tuple[str | None, str | None]:
    """(camera, lens); (None, None) when the file has none or cannot be read."""
    if kind == "video":
        return video_camera(probe(path)), None
    try:
        _heif_registered()
        with Image.open(path) as im:
            exif = im.getexif()
            cam = camera_name(exif.get(_MAKE), exif.get(_MODEL))
            lens = _clean(exif.get_ifd(_EXIF_IFD).get(_LENS_MODEL)) or None
            return cam, lens
    except Exception:
        return None, None
