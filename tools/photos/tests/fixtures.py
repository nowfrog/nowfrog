"""Generated test media (no real photos ever live in the repo)."""
from __future__ import annotations

import subprocess
from datetime import datetime
from pathlib import Path

from PIL import Image

EXIF_IFD = 0x8769
GPS_IFD = 0x8825
DATETIME_ORIGINAL = 0x9003
ORIENTATION = 0x0112
MAKE = 0x010F
MODEL = 0x0110
LENS_MODEL = 0xA434


def _deg(v: float) -> tuple[float, float, float]:
    v = abs(v)
    d = int(v)
    m = int((v - d) * 60)
    s = round(((v - d) * 60 - m) * 60, 4)
    return (float(d), float(m), s)


def make_exif(dt: datetime | None = None, gps: tuple[float, float] | None = None, orientation: int | None = None,
              camera: tuple[str, str] | None = None, lens: str | None = None) -> Image.Exif:
    exif = Image.Exif()
    if camera:
        exif[MAKE], exif[MODEL] = camera
    if lens:
        exif.get_ifd(EXIF_IFD)[LENS_MODEL] = lens
    if orientation:
        exif[ORIENTATION] = orientation
    if dt:
        exif.get_ifd(EXIF_IFD)[DATETIME_ORIGINAL] = dt.strftime("%Y:%m:%d %H:%M:%S")
    if gps:
        lat, lon = gps
        g = exif.get_ifd(GPS_IFD)
        g[1] = "N" if lat >= 0 else "S"
        g[2] = _deg(lat)
        g[3] = "E" if lon >= 0 else "W"
        g[4] = _deg(lon)
    return exif


def _image(size, color, text=None):
    img = Image.new("RGB", size, color)
    return img


def make_jpeg(path: Path, dt: datetime | None = None, gps=None, orientation=None, size=(64, 48), color=(200, 30, 30),
              camera: tuple[str, str] | None = None, lens: str | None = None) -> Path:
    img = _image(size, color)
    kw = {}
    if dt or gps or orientation or camera or lens:
        kw["exif"] = make_exif(dt, gps, orientation, camera, lens).tobytes()
    img.save(path, "JPEG", quality=90, **kw)
    return path


def make_png(path: Path, size=(64, 48), color=(30, 200, 30)) -> Path:
    _image(size, color).save(path, "PNG")
    return path


def make_heic(path: Path, dt: datetime | None = None, gps=None, orientation=None, size=(64, 48), color=(30, 30, 200)) -> Path:
    import pillow_heif

    pillow_heif.register_heif_opener()
    img = _image(size, color)
    kw = {}
    if dt or gps or orientation:
        kw["exif"] = make_exif(dt, gps, orientation).tobytes()
    img.save(path, format="HEIF", quality=90, **kw)
    return path


def make_video(path: Path, creation_time: str | None = None, duration: float = 1.5, apple_date: str | None = None, size=(64, 48),
               camera: tuple[str, str] | None = None) -> Path:
    import imageio_ffmpeg

    cmd = [imageio_ffmpeg.get_ffmpeg_exe(), "-y", "-loglevel", "error", "-f", "lavfi",
           "-i", f"color=c=blue:s={size[0]}x{size[1]}:d={duration}:r=10", "-c:v", "mpeg4"]
    if creation_time:
        cmd += ["-metadata", f"creation_time={creation_time}"]
    if apple_date or camera:
        cmd += ["-movflags", "use_metadata_tags"]
    if apple_date:
        cmd += ["-metadata", f"com.apple.quicktime.creationdate={apple_date}"]
    if camera:
        cmd += ["-metadata", f"com.apple.quicktime.make={camera[0]}", "-metadata", f"com.apple.quicktime.model={camera[1]}"]
    cmd.append(str(path))
    subprocess.run(cmd, check=True, capture_output=True)
    return path


def fake_embed_texts(texts: list[str]):
    """Deterministic stand-in for the CLIP text encoder: one fixed random vector per text,
    deliberately not normalised (the exporter must normalise)."""
    import hashlib

    import numpy as np

    rows = [np.random.default_rng(int(hashlib.sha256(t.encode("utf-8")).hexdigest()[:8], 16)).standard_normal(512)
            for t in texts]
    return np.stack(rows).astype(np.float32) * 3.0 if rows else np.zeros((0, 512), np.float32)


class FakeRaw:
    """What rawpy.imread gives, for a TIFF standing in for a camera RAW (real RAW files can't be made here).
    thumb: "full" (the camera's JPEG at full size), "small" (a quarter-size preview) or None."""
    thumb = "full"

    def __init__(self, path):
        from types import SimpleNamespace

        with Image.open(path) as im:
            self.im = im.convert("RGB")
        self.sizes = SimpleNamespace(width=self.im.width, height=self.im.height, flip=0)

    def __enter__(self):
        return self

    def __exit__(self, *a):
        return False

    def extract_thumb(self):
        import io
        from types import SimpleNamespace

        import rawpy

        if FakeRaw.thumb is None:
            raise rawpy.LibRawNoThumbnailError()
        im = self.im if FakeRaw.thumb == "full" else self.im.resize((max(1, self.im.width // 4), max(1, self.im.height // 4)))
        buf = io.BytesIO()
        im.save(buf, "JPEG", quality=95)
        return SimpleNamespace(format=rawpy.ThumbFormat.JPEG, data=buf.getvalue())

    def postprocess(self, **kw):
        import numpy as np

        return np.asarray(self.im.transpose(Image.Transpose.FLIP_LEFT_RIGHT))  # "developed": visibly different


def make_raw(path: Path, dt: datetime | None = None, gps=None, size=(64, 48), color=(120, 60, 200),
             camera=("NIKON CORPORATION", "NIKON D3300")) -> Path:
    """A RAW file as Pillow sees one (a TIFF with the camera's EXIF); FakeRaw develops it."""
    Image.new("RGB", size, color).save(path, "TIFF", exif=make_exif(dt, gps, None, camera).tobytes())
    return path
