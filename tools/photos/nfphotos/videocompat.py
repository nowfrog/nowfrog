"""Videos the iPhone cannot play -> H.264/AAC MP4 (verified), like HEIC -> JPEG for photos.

The app plays originals with AVFoundation. It opens only QuickTime/MPEG-4 containers (.mov .mp4 .m4v .3gp .3g2) and
decodes H.264 (8-bit 4:2:0), HEVC (`hvc1`; 4:2:0 8/10-bit), ProRes and MPEG-4 Part 2 Simple Profile, with AAC, ALAC,
MP3, AC-3/E-AC-3, LPCM, APAC. Anything else (AVI/MKV/WMV, DivX/Xvid, MJPEG, H.264 10-bit or 4:2:2, HEVC `hev1`,
AMR/ADPCM audio, …) shows the crossed-out play button.

`config.toml` `convert_videos = true` turns the conversion on at ingest (off by default: the owner decides). A video
that needs it is re-encoded where needed (the video stream copied when it plays already, the audio re-encoded only
when it does not), written with its capture date and place, verified, and only then filed instead of the original,
which is then deleted, exactly as a converted HEIC.
"""
from __future__ import annotations

import re
import subprocess
from dataclasses import dataclass, field
from datetime import datetime, timezone
from pathlib import Path

from .dates import LOCAL_TZ, capture_date, ffmpeg_exe, probe, video_duration

PLAYABLE_EXTS = {".mov", ".mp4", ".m4v", ".3gp", ".3g2"}
_OK_AUDIO = {"aac", "alac", "mp3", "ac3", "eac3", "apple_apac", "pcm_s16le", "pcm_s16be", "pcm_s24le", "pcm_s24be",
             "pcm_s32le", "pcm_s32be", "pcm_f32le", "pcm_f32be", "pcm_u8", "pcm_mulaw", "pcm_alaw"}
_MP4_AUDIO = {"aac", "alac", "mp3", "ac3", "eac3"}
_OK_PIX_8BIT_420 = {"yuv420p", "yuvj420p", "nv12"}
_OK_PIX_HEVC = _OK_PIX_8BIT_420 | {"yuv420p10le", "p010le"}

_VIDEO = re.compile(r"Stream #\d+:\d+[^:]*: Video: (\w+)(?: \((?![\w ]{4} / 0x)([^)]*)\))?(?: \(([\w ]{4}) / 0x[0-9A-Fa-f]+\))?,? ?([^\n]*)")
_AUDIO = re.compile(r"Stream #\d+:\d+[^:]*: Audio: (\w+)")
_PIX = re.compile(r"\b(yuvj?4\d\dp\w*|nv12|p010le|gray\w*|rgb\w+|bgr\w+|pal8)\b")
_ISO6709 = re.compile(r"(?:location(?:\.ISO6709)?|location-eng)\s*:\s*([+-]\d+(?:\.\d+)?)([+-]\d+(?:\.\d+)?)")


@dataclass
class VideoInfo:
    vcodec: str | None = None
    profile: str | None = None
    tag: str | None = None
    pix_fmt: str | None = None
    acodec: str | None = None


@dataclass
class Verdict:
    playable: bool
    copy_video: bool = True
    copy_audio: bool = True
    reasons: list[str] = field(default_factory=list)

    @property
    def kind(self) -> str:
        """A short label for counts: ok / container / audio / video."""
        if self.playable:
            return "ok"
        if not self.copy_video:
            return "video"
        if not self.copy_audio:
            return "audio"
        return "container"


class VideoConvertError(RuntimeError):
    pass


def parse(info: str) -> VideoInfo:
    out = VideoInfo()
    v = _VIDEO.search(info)
    if v:
        out.vcodec, out.profile, out.tag = v.group(1), v.group(2), v.group(3)
        p = _PIX.search(v.group(4) or "")
        out.pix_fmt = p.group(1) if p else None
    a = _AUDIO.search(info)
    if a:
        out.acodec = a.group(1)
    return out


def verdict(ext: str, info: str) -> Verdict:
    """Whether AVFoundation on the iPhone plays this file; if not, which streams must be re-encoded."""
    i = parse(info)
    reasons: list[str] = []
    copy_video = copy_audio = True
    ext = ext.lower()
    if ext not in PLAYABLE_EXTS:
        reasons.append(f"contenitore {ext}")
    if i.vcodec is None:
        reasons.append("nessuna traccia video")
    elif i.vcodec == "h264":
        if i.pix_fmt not in _OK_PIX_8BIT_420:
            copy_video = False
            reasons.append(f"H.264 {i.pix_fmt or '?'}")
    elif i.vcodec == "hevc":
        if i.pix_fmt not in _OK_PIX_HEVC:
            copy_video = False
            reasons.append(f"HEVC {i.pix_fmt or '?'}")
        elif i.tag and i.tag != "hvc1":
            reasons.append(f"HEVC {i.tag}")  # re-tagged as hvc1, no re-encode
    elif i.vcodec == "prores":
        pass
    elif i.vcodec == "mpeg4" and (i.profile or "").startswith("Simple Profile") and i.tag in (None, "mp4v"):
        pass
    else:
        copy_video = False
        reasons.append(f"video {i.vcodec}" + (f" {i.profile}" if i.profile else "") + (f" ({i.tag})" if i.tag else ""))
    if i.acodec is not None and i.acodec not in _OK_AUDIO:
        copy_audio = False
        reasons.append(f"audio {i.acodec}")
    return Verdict(playable=not reasons, copy_video=copy_video, copy_audio=copy_audio, reasons=reasons)


def needs_conversion(path: Path, info: str | None = None) -> Verdict:
    info = probe(path) if info is None else info
    return verdict(Path(path).suffix, info)


def _gps(info: str) -> tuple[float, float] | None:
    m = _ISO6709.search(info)
    if not m:
        return None
    lat, lon = float(m.group(1)), float(m.group(2))
    return None if lat == 0 and lon == 0 else (lat, lon)


def to_iphone_mp4(src: Path, dst: Path, v: Verdict | None = None) -> None:
    """Write dst as an MP4 the iPhone plays, with src's capture date and place. Never touches src.

    Raises VideoConvertError (and removes dst) unless dst plays on the iPhone, lasts as long as src (±0.5 s or 1 %),
    and has src's capture date and place.
    """
    src, dst = Path(src), Path(dst)
    info = probe(src)
    v = v or verdict(src.suffix, info)
    dt = capture_date(src)
    gps = _gps(info)
    vi = parse(info)
    meta: list[str] = []
    if dt is not None:
        local = dt.replace(tzinfo=LOCAL_TZ)
        utc = local.astimezone(timezone.utc)
        meta += ["-metadata", f"creation_time={utc:%Y-%m-%dT%H:%M:%S}.000000Z",
                 "-metadata", f"com.apple.quicktime.creationdate={local:%Y-%m-%dT%H:%M:%S%z}"]
    if gps is not None:
        iso = f"{gps[0]:+08.4f}{gps[1]:+09.4f}/"
        meta += ["-metadata", f"location={iso}", "-metadata", f"com.apple.quicktime.location.ISO6709={iso}"]
    if v.copy_video:
        vargs = ["-c:v", "copy"] + (["-tag:v", "hvc1"] if vi.vcodec == "hevc" else [])
    else:
        # Visually lossless for home videos; even dimensions, 8-bit 4:2:0 (what every iPhone decodes in hardware).
        vargs = ["-c:v", "libx264", "-preset", "medium", "-crf", "18", "-pix_fmt", "yuv420p",
                 "-vf", "scale=trunc(iw/2)*2:trunc(ih/2)*2", "-tag:v", "avc1"]
    # MP4 carries these as they are; anything else (LPCM from a .mov or .avi, APAC) becomes AAC.
    copy_audio = v.copy_audio and (vi.acodec is None or vi.acodec in _MP4_AUDIO)
    aargs = ["-c:a", "copy"] if copy_audio else ["-c:a", "aac", "-b:a", "192k"]
    cmd = [ffmpeg_exe(), "-v", "error", "-y", "-i", str(src), "-map", "0:v:0", "-map", "0:a:0?", *vargs, *aargs,
           "-map_metadata", "0", "-movflags", "+faststart+use_metadata_tags", *meta, "-f", "mp4", str(dst)]
    try:
        r = subprocess.run(cmd, capture_output=True, timeout=6 * 3600)
    except (OSError, subprocess.TimeoutExpired) as e:
        dst.unlink(missing_ok=True)
        raise VideoConvertError(f"{src.name}: conversione fallita ({e})") from e
    if r.returncode != 0 or not dst.is_file():
        dst.unlink(missing_ok=True)
        last = (r.stderr.decode("utf-8", "replace").strip().splitlines() or [""])[-1]
        raise VideoConvertError(f"{src.name}: conversione fallita ({last})")
    out = probe(dst)
    problems = []
    ov = verdict(".mp4", out)
    if not ov.playable:
        problems.append("non riproducibile: " + ", ".join(ov.reasons))
    a, b = video_duration(src, info), video_duration(dst, out)
    if a is None or b is None or abs(a - b) > max(0.5, a * 0.01):
        problems.append(f"durata {a} -> {b}")
    if capture_date(dst) != dt:
        problems.append("data diversa")
    g2 = _gps(out)
    if gps is not None and (g2 is None or abs(g2[0] - gps[0]) > 1e-3 or abs(g2[1] - gps[1]) > 1e-3):
        problems.append("luogo perso")
    if problems:
        dst.unlink(missing_ok=True)
        raise VideoConvertError(f"{src.name}: verifica MP4 fallita ({'; '.join(problems)})")
