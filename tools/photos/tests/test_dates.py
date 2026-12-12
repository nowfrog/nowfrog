from datetime import datetime
from pathlib import Path

from fixtures import make_heic, make_jpeg, make_png, make_video

from nfphotos.dates import capture_date, video_duration

DT = datetime(2019, 8, 14, 18, 32, 5)


def test_jpeg_datetime_original(tmp_path: Path):
    assert capture_date(make_jpeg(tmp_path / "a.jpg", DT)) == DT


def test_heic_datetime_original(tmp_path: Path):
    assert capture_date(make_heic(tmp_path / "a.HEIC", DT)) == DT


def test_jpeg_without_exif_is_none_even_with_mtime(tmp_path: Path):
    p = make_jpeg(tmp_path / "a.jpg")
    assert p.stat().st_mtime > 0
    assert capture_date(p) is None


def test_png_without_date_is_none(tmp_path: Path):
    assert capture_date(make_png(tmp_path / "a.png")) is None


def test_mp4_creation_time_utc_becomes_rome_local(tmp_path: Path):
    p = make_video(tmp_path / "v.mp4", creation_time="2026-07-01T10:00:00Z")
    assert capture_date(p) == datetime(2026, 7, 1, 12, 0, 0)


def test_mov_winter_time_offset(tmp_path: Path):
    p = make_video(tmp_path / "v.MOV", creation_time="2026-01-15T10:00:00Z")
    assert capture_date(p) == datetime(2026, 1, 15, 11, 0, 0)


def test_apple_creationdate_keeps_local_wall_clock(tmp_path: Path):
    p = make_video(tmp_path / "v.MOV", creation_time="2026-07-01T10:00:00Z", apple_date="2026-07-01T05:00:00-0500")
    assert capture_date(p) == datetime(2026, 7, 1, 5, 0, 0)


def test_video_without_creation_time_is_none(tmp_path: Path):
    assert capture_date(make_video(tmp_path / "v.mp4")) is None


def test_video_duration(tmp_path: Path):
    d = video_duration(make_video(tmp_path / "v.mov", duration=2.8))
    assert d is not None and abs(d - 2.8) < 0.15


def test_unreadable_file_is_none(tmp_path: Path):
    p = tmp_path / "junk.jpg"
    p.write_bytes(b"not an image")
    assert capture_date(p) is None
