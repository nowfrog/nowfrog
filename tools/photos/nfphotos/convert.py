"""HEIC -> JPEG (verified) and iPhone Live Photo pairing."""
from __future__ import annotations

from pathlib import Path

from PIL import Image

from .dates import _heif_registered, capture_date, video_duration

JPEG_QUALITY = 92
LIVE_MAX_SECONDS = 3.5
LIVE_MAX_DATE_GAP = 10  # seconds between still and MOV capture dates, when both are known
STILL_EXTS = {".heic", ".heif", ".jpg", ".jpeg"}
_GPS_IFD = 0x8825


class ConvertError(RuntimeError):
    pass


def heic_to_jpeg(src: Path, dst: Path) -> None:
    """Write dst as JPEG q92 with the source's EXIF (date, GPS) and ICC profile.

    pillow-heif already applies the HEIF rotation to the pixels and reports orientation 1,
    so the JPEG displays like the source. Raises ConvertError (and removes dst) unless dst
    decodes, has the source's size and the same capture date. Never touches src.
    """
    src, dst = Path(src), Path(dst)
    _heif_registered()
    try:
        with Image.open(src) as im:
            im.load()
            size = im.size
            exif = im.getexif()
            icc = im.info.get("icc_profile")
            rgb = im.convert("RGB")
        kw = {"quality": JPEG_QUALITY, "exif": exif.tobytes()}
        if icc:
            kw["icc_profile"] = icc
        rgb.save(dst, "JPEG", **kw)
    except Exception as e:
        dst.unlink(missing_ok=True)
        raise ConvertError(f"{src.name}: conversione fallita ({e})") from e
    try:
        with Image.open(dst) as out:
            out.load()
            ok_size = out.size == size
        src_dt = capture_date(src)
        ok_date = capture_date(dst) == src_dt
    except Exception as e:
        ok_size = ok_date = False
        src_dt = e
    if not (ok_size and ok_date):
        dst.unlink(missing_ok=True)
        raise ConvertError(f"{src.name}: verifica JPEG fallita (dimensioni ok={ok_size}, data ok={ok_date})")


def read_gps(path: Path) -> tuple[float, float] | None:
    _heif_registered()
    try:
        with Image.open(path) as im:
            g = im.getexif().get_ifd(_GPS_IFD)
    except Exception:
        return None
    try:
        def dec(v, ref):
            d, m, s = (float(x) for x in v)
            x = d + m / 60 + s / 3600
            return -x if ref in ("S", "W") else x

        lat, lon = dec(g[2], g.get(1, "N")), dec(g[4], g.get(3, "E"))
    except (KeyError, TypeError, ValueError, ZeroDivisionError):
        return None
    if lat == 0 and lon == 0:
        return None
    return lat, lon


def live_pairs(files: list[Path]) -> dict[Path, Path]:
    """Still (HEIC/JPG) -> its Live Photo MOV (same folder and stem, <= 3.5 s).

    When both capture dates are known they must agree within LIVE_MAX_DATE_GAP: iPhone
    IMG_xxxx numbers wrap at 9999, so a same-named short MOV from another year is not a pair.
    """
    stills: dict[tuple[Path, str], Path] = {}
    movs: dict[tuple[Path, str], Path] = {}
    for f in map(Path, files):
        key = (f.parent, f.stem.lower())
        ext = f.suffix.lower()
        if ext in STILL_EXTS:
            stills.setdefault(key, f)
        elif ext == ".mov":
            movs[key] = f
    out = {}
    for key, mov in movs.items():
        still = stills.get(key)
        if still is None:
            continue
        d = video_duration(mov)
        if d is None or d > LIVE_MAX_SECONDS:
            continue
        a, b = capture_date(still), capture_date(mov)
        if a and b and abs((a - b).total_seconds()) > LIVE_MAX_DATE_GAP:
            continue
        out[still] = mov
    return out
