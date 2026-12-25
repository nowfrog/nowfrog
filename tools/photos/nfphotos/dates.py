"""Capture date of photos and videos. Never invents a date: no metadata -> None."""
from __future__ import annotations

import re
import subprocess
from datetime import datetime, timezone
from functools import lru_cache
from pathlib import Path
from zoneinfo import ZoneInfo

from PIL import Image

LOCAL_TZ = ZoneInfo("Europe/Rome")
VIDEO_EXTS = {".mov", ".mp4", ".m4v", ".3gp", ".avi", ".mkv"}
# Camera RAW: converted to JPEG when filed (convert.raw_to_jpeg); Pillow reads their date from the TIFF header.
RAW_EXTS = {".nef", ".nrw", ".cr2", ".cr3", ".arw", ".dng", ".raf", ".orf", ".rw2", ".pef", ".srw"}
IMAGE_EXTS = RAW_EXTS | {".jpg", ".jpeg", ".png", ".heic", ".heif", ".gif", ".webp", ".tif", ".tiff", ".bmp"}
MEDIA_EXTS = VIDEO_EXTS | IMAGE_EXTS

_EXIF_IFD = 0x8769
_DATETIME_ORIGINAL = 0x9003
_DATETIME_DIGITIZED = 0x9004
_MIN_YEAR = 1971  # 1904/1970 epochs mean "unset" in containers


def is_video(path: Path) -> bool:
    return Path(path).suffix.lower() in VIDEO_EXTS


@lru_cache(maxsize=1)
def _heif_registered() -> bool:
    try:
        import pillow_heif

        pillow_heif.register_heif_opener()
        return True
    except ImportError:
        return False


def _parse_exif_dt(v) -> datetime | None:
    if not v:
        return None
    if isinstance(v, bytes):
        v = v.decode("ascii", "ignore")
    v = str(v).strip().strip("\x00")
    try:
        dt = datetime.strptime(v[:19], "%Y:%m:%d %H:%M:%S")
    except ValueError:
        return None
    return dt if dt.year >= _MIN_YEAR else None


_XMP_DATE = re.compile(rb"(?:photoshop:DateCreated|xmp:CreateDate|exif:DateTimeOriginal)(?:=\"|>)(\d{4}-\d\d-\d\dT\d\d:\d\d(?::\d\d)?)")


def _xmp_date(img: Image.Image) -> datetime | None:
    raw = img.info.get("xmp") or img.info.get("XML:com.adobe.xmp")
    if not raw:
        return None
    if isinstance(raw, str):
        raw = raw.encode("utf-8", "ignore")
    m = _XMP_DATE.search(raw)
    if not m:
        return None
    s = m.group(1).decode()
    try:
        dt = datetime.fromisoformat(s if len(s) > 16 else s + ":00")
    except ValueError:
        return None
    return dt if dt.year >= _MIN_YEAR else None


def image_date(path: Path) -> datetime | None:
    _heif_registered()
    try:
        with Image.open(path) as img:
            exif = img.getexif()
            sub = exif.get_ifd(_EXIF_IFD)
            for tag in (_DATETIME_ORIGINAL, _DATETIME_DIGITIZED):
                dt = _parse_exif_dt(sub.get(tag))
                if dt:
                    return dt
            return _xmp_date(img)
    except Exception:
        return None


def ffmpeg_exe() -> str:
    import imageio_ffmpeg

    return imageio_ffmpeg.get_ffmpeg_exe()


def probe(path: Path) -> str:
    """ffmpeg -i stderr (metadata dump). Empty string on failure."""
    try:
        r = subprocess.run([ffmpeg_exe(), "-hide_banner", "-i", str(path)], capture_output=True, timeout=60)
    except (OSError, subprocess.TimeoutExpired):
        return ""
    return r.stderr.decode("utf-8", "replace")


_APPLE = re.compile(r"com\.apple\.quicktime\.creationdate\s*:\s*(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)")
_CREATION = re.compile(r"creation_time\s*:\s*(\d{4}-\d\d-\d\dT\d\d:\d\d:\d\d)(?:\.\d+)?(Z|[+-]\d\d:?\d\d)?")
_DURATION = re.compile(r"Duration:\s*(\d+):(\d\d):(\d\d(?:\.\d+)?)")


def video_date(path: Path, info: str | None = None) -> datetime | None:
    info = probe(path) if info is None else info
    m = _APPLE.search(info)
    if m:
        # Local wall clock where it was shot: sorts with that place's photos (EXIF is local too).
        dt = datetime.fromisoformat(m.group(1))
        if dt.year >= _MIN_YEAR:
            return dt
    m = _CREATION.search(info)
    if not m:
        return None
    dt = datetime.fromisoformat(m.group(1))
    if dt.year < _MIN_YEAR:
        return None
    tz = m.group(2)
    if tz and tz != "Z":
        dt = datetime.fromisoformat(m.group(1) + tz)
    else:
        dt = dt.replace(tzinfo=timezone.utc)
    return dt.astimezone(LOCAL_TZ).replace(tzinfo=None)


def video_duration(path: Path, info: str | None = None) -> float | None:
    info = probe(path) if info is None else info
    m = _DURATION.search(info)
    if not m:
        return None
    h, mi, s = m.groups()
    return int(h) * 3600 + int(mi) * 60 + float(s)


# Dates written in file names by cameras, phones and screenshot tools. Only unambiguous
# full date + time forms; IMG_1234-style counters never match.
_NAME_PATTERNS = [
    # 2026-11-06 193503 · 2025-09-18_17-45-44 · 20190814_183205 · 2023-01-05 at 12.30.45
    re.compile(r"(?<!\d)(\d{4})-?(\d{2})-?(\d{2})(?:[ _T-]|\ at\ )(\d{2})[-.:]?(\d{2})[-.:]?(\d{2})"),
    # 170727183148 (YYMMDDhhmmss, the whole stem)
    re.compile(r"^(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})$"),
]


def filename_date(name: str) -> datetime | None:
    stem = Path(name).stem
    for i, pat in enumerate(_NAME_PATTERNS):
        m = pat.search(stem)
        if not m:
            continue
        y, mo, d, h, mi, s = (int(g) for g in m.groups())
        if i == 1:
            y += 2000
        try:
            dt = datetime(y, mo, d, h, mi, s)
        except ValueError:
            return None
        if dt.year < _MIN_YEAR or dt > datetime.now():
            return None
        return dt
    return None


def capture_date(path: Path) -> datetime | None:
    """Metadata first; the file name only when the file carries no date of its own."""
    path = Path(path)
    dt = video_date(path) if is_video(path) else image_date(path)
    return dt or filename_date(path.name)
