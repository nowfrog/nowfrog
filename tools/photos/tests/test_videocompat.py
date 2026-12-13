"""Videos the iPhone can't play: which they are, and the verified MP4 that replaces them (off unless configured)."""
import subprocess
from datetime import datetime
from pathlib import Path

import pytest

from fixtures import make_video

import nfphotos.videocompat as vc
from nfphotos.config import make_config
from nfphotos.dates import capture_date, ffmpeg_exe, probe
from nfphotos.ingest import ingest
from nfphotos.store import Store

DT = datetime(2019, 8, 14, 18, 32, 5)

# Stream lines as ffmpeg prints them (formats seen in real libraries; no file names).
IPHONE_HEVC = """Input #0, mov,mp4,m4a,3gp,3g2,mj2, from 'x.mov':
  Stream #0:0[0x1](und): Video: hevc (Main 10) (hvc1 / 0x31637668), yuv420p10le(tv, bt2020nc/bt2020/arib-std-b67), 1920x1080, 7425 kb/s, 30 fps (default)
  Stream #0:1[0x2](und): Audio: aac (LC) (mp4a / 0x6134706D), 44100 Hz, stereo, fltp, 159 kb/s (default)
  Stream #0:2[0x3](und): Data: none (mebx / 0x7862656D), 0 kb/s (default)"""
CAMERA_H264_PCM = """  Stream #0:0[0x1](eng): Video: h264 (High) (avc1 / 0x31637661), yuvj420p(pc, bt709, progressive), 1920x1080, 20000 kb/s, 50 fps
  Stream #0:1[0x2](eng): Audio: pcm_s16le (sowt / 0x74776F73), 48000 Hz, stereo, s16, 1536 kb/s"""
SAMSUNG_360 = """  Stream #0:0[0x1](eng): Video: hevc (Main) (hvc1 / 0x31637668), yuv420p(tv, progressive), 2560x1280, 10 fps"""
FIXTURE_MPEG4 = """  Stream #0:0[0x1](und): Video: mpeg4 (Simple Profile) (mp4v / 0x7634706D), yuv420p, 64x48 [SAR 1:1 DAR 4:3], 10 fps"""
APAC = """  Stream #0:0[0x1](und): Video: hevc (Main 10) (hvc1 / 0x31637668), yuv420p10le(tv, bt2020nc/bt2020/arib-std-b67), 3840x2160
  Stream #0:1[0x2](und): Audio: apple_apac (apac / 0x63617061), 48000 Hz, 4.0, s32 (default)"""
AVI_MJPEG = """Input #0, avi, from 'x.avi':
  Stream #0:0: Video: mjpeg (Baseline) (MJPG / 0x47504A4D), yuvj422p(pc, bt470bg/unknown/unknown), 640x480, 30 fps
  Stream #0:1: Audio: pcm_u8 ([1][0][0][0] / 0x0001), 8000 Hz, mono, u8, 64 kb/s"""
AVI_XVID = """  Stream #0:0: Video: mpeg4 (Advanced Simple Profile) (XVID / 0x44495658), yuv420p, 640x480, 25 fps
  Stream #0:1: Audio: mp3 (U[0][0][0] / 0x0055), 44100 Hz, stereo, fltp, 128 kb/s"""
WMV = """  Stream #0:0: Video: wmv2 (WMV2 / 0x32564D57), yuv420p, 320x240, 25 fps
  Stream #0:1: Audio: wmav2 (a[1][0][0] / 0x0161), 44100 Hz, stereo, fltp, 64 kb/s"""
OLD_3GP = """  Stream #0:0[0x1](eng): Video: h263 (s263 / 0x33363273), yuv420p, 176x144, 15 fps
  Stream #0:1[0x2](eng): Audio: amr_nb (samr / 0x726D6173), 8000 Hz, mono, flt, 12 kb/s"""
H264_422_10 = """  Stream #0:0[0x1](und): Video: h264 (High 4:2:2) (avc1 / 0x31637661), yuv422p10le(tv, bt709), 3840x2160, 25 fps"""
HEV1 = """  Stream #0:0[0x1](und): Video: hevc (Main) (hev1 / 0x31766568), yuv420p(tv), 1920x1080, 30 fps"""
ADPCM = """  Stream #0:0[0x1](eng): Video: h264 (Main) (avc1 / 0x31637661), yuv420p(tv), 640x480, 30 fps
  Stream #0:1[0x2](eng): Audio: adpcm_ima_qt (ima4 / 0x34616D69), 22050 Hz, mono, s16p, 88 kb/s"""


@pytest.mark.parametrize("ext,info", [(".mov", IPHONE_HEVC), (".mov", CAMERA_H264_PCM), (".mp4", SAMSUNG_360),
                                      (".mp4", FIXTURE_MPEG4), (".MOV", APAC), (".3gp", FIXTURE_MPEG4)])
def test_formats_the_iphone_plays(ext, info):
    v = vc.verdict(ext, info)
    assert v.playable and v.kind == "ok" and v.reasons == []


@pytest.mark.parametrize("ext,info,kind,copy_video,copy_audio", [
    (".avi", AVI_MJPEG, "video", False, True),
    (".avi", AVI_XVID, "video", False, True),
    (".wmv", WMV, "video", False, False),
    (".3gp", OLD_3GP, "video", False, False),
    (".mov", H264_422_10, "video", False, True),
    (".mp4", HEV1, "container", True, True),
    (".mov", ADPCM, "audio", True, False),
    (".mkv", CAMERA_H264_PCM, "container", True, True),
])
def test_formats_the_iphone_cannot_play(ext, info, kind, copy_video, copy_audio):
    v = vc.verdict(ext, info)
    assert not v.playable
    assert (v.kind, v.copy_video, v.copy_audio) == (kind, copy_video, copy_audio)
    assert v.reasons


def test_parse_reads_codec_profile_tag_and_pixels():
    i = vc.parse(IPHONE_HEVC)
    assert (i.vcodec, i.profile, i.tag, i.pix_fmt, i.acodec) == ("hevc", "Main 10", "hvc1", "yuv420p10le", "aac")
    i = vc.parse("  Stream #0:0: Video: h264 (avc1 / 0x31637661), yuv420p, 64x48")
    assert (i.vcodec, i.profile, i.tag) == ("h264", None, "avc1")


def _clip(path: Path, video: list[str], audio: list[str] | None, meta: list[str] = (), size="64x48") -> Path:
    cmd = [ffmpeg_exe(), "-y", "-v", "error", "-f", "lavfi", "-i", f"testsrc=d=1.5:s={size}:r=10"]
    if audio is not None:
        cmd += ["-f", "lavfi", "-i", "sine=f=440:d=1.5", *audio]
    cmd += [*video, *meta, "-shortest", str(path)]
    subprocess.run(cmd, check=True, capture_output=True)
    return path


_META = ["-metadata", "creation_time=2019-08-14T16:32:05.000000Z", "-metadata", "location=+45.4642+009.1900/"]


def test_mjpeg_with_pcm_becomes_h264_aac_mp4_with_date_and_place(tmp_path):
    src = _clip(tmp_path / "old.mkv", ["-c:v", "mjpeg", "-pix_fmt", "yuvj422p"], ["-c:a", "pcm_s16le"], _META)
    before = src.read_bytes()
    v = vc.needs_conversion(src)
    assert v.kind == "video"
    dst = tmp_path / "out.mp4"
    vc.to_iphone_mp4(src, dst, v)
    out = probe(dst)
    i = vc.parse(out)
    assert (i.vcodec, i.acodec) == ("h264", "aac") and i.pix_fmt in ("yuv420p", "yuvj420p")
    assert vc.verdict(".mp4", out).playable
    assert capture_date(dst) == capture_date(src) == DT
    assert vc._gps(out) == pytest.approx((45.4642, 9.19), abs=1e-3)
    assert src.read_bytes() == before, "the original is never touched"


def test_hev1_is_only_retagged(tmp_path):
    src = _clip(tmp_path / "a.mp4", ["-c:v", "libx265", "-pix_fmt", "yuv420p", "-x265-params", "log-level=error", "-tag:v", "hev1"], None, _META)
    v = vc.needs_conversion(src)
    assert (v.playable, v.copy_video) == (False, True)
    dst = tmp_path / "b.mp4"
    vc.to_iphone_mp4(src, dst, v)
    i = vc.parse(probe(dst))
    assert (i.vcodec, i.tag) == ("hevc", "hvc1")
    md5 = lambda f: subprocess.run([ffmpeg_exe(), "-v", "error", "-i", str(f), "-map", "0:v", "-c", "copy", "-f", "md5", "-"],
                                   capture_output=True, check=True).stdout
    assert md5(src) == md5(dst), "the video stream is copied, not re-encoded"


def test_a_failed_verification_leaves_nothing(tmp_path, monkeypatch):
    src = _clip(tmp_path / "old.mkv", ["-c:v", "mjpeg"], None, _META)
    real = vc.video_duration
    monkeypatch.setattr(vc, "video_duration", lambda p, info=None: real(p, info) + (5 if Path(p).name == "out.mp4" else 0))
    with pytest.raises(vc.VideoConvertError, match="durata"):
        vc.to_iphone_mp4(src, tmp_path / "out.mp4")
    assert not (tmp_path / "out.mp4").exists()
    assert src.exists()


@pytest.fixture
def cfg(tmp_path: Path):
    def make(convert: bool):
        c = make_config(tmp_path / "Photos Archive", state_dir=tmp_path / "state", convert_videos=convert)
        c.root.mkdir(parents=True, exist_ok=True)
        return c
    return make


def _tree(root: Path) -> set[str]:
    return {p.relative_to(root).as_posix() for p in root.rglob("*") if p.is_file()}


def test_off_by_default_an_unplayable_video_is_filed_as_it_is(cfg):
    c = cfg(False)
    assert make_config(c.root).convert_videos is False
    _clip(c.root / "old.mkv", ["-c:v", "mjpeg"], ["-c:a", "pcm_s16le"], _META)
    s = ingest(c, [], dry_run=False)
    assert (s.processed, s.converted, s.errors) == (1, 0, [])
    assert _tree(c.root) == {"2019/2019-08-14_183205.mkv"}


def test_on_an_unplayable_video_is_filed_as_mp4_and_the_original_removed(cfg):
    c = cfg(True)
    _clip(c.root / "old.mkv", ["-c:v", "mjpeg"], ["-c:a", "pcm_s16le"], _META)
    make_video(c.root / "clip.mov", creation_time="2020-01-02T10:00:00Z")
    s = ingest(c, [], dry_run=False)
    assert (s.processed, s.converted, s.errors) == (2, 1, [])
    assert _tree(c.root) == {"2019/2019-08-14_183205.mp4", "2020/2020-01-02_110000.mov"}
    with Store(c.db_path) as st:
        r = {x["rel_path"]: x for x in st.all_photos()}
    assert r["2019/2019-08-14_183205.mp4"]["kind"] == "video"
    assert vc.verdict(".mp4", probe(c.root / "2019/2019-08-14_183205.mp4")).playable


def test_on_a_dry_run_converts_nothing(cfg):
    c = cfg(True)
    _clip(c.root / "old.mkv", ["-c:v", "mjpeg"], None, _META)
    s = ingest(c, [], dry_run=True)
    assert s.errors == []
    assert _tree(c.root) == {"old.mkv"}
