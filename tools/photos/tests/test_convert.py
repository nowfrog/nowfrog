from datetime import datetime
from pathlib import Path

import pytest
from PIL import Image, ImageOps

from fixtures import make_heic, make_jpeg, make_video

from nfphotos.convert import ConvertError, heic_to_jpeg, live_pairs, read_gps
from nfphotos.dates import capture_date

DT = datetime(2019, 8, 14, 18, 32, 5)
GPS = (37.85, 15.28)


def _shown(p: Path):
    with Image.open(p) as im:
        return ImageOps.exif_transpose(im).size


def test_heic_to_jpeg_keeps_size_date_gps(tmp_path: Path):
    src = make_heic(tmp_path / "IMG_1.HEIC", DT, gps=GPS, size=(80, 60))
    dst = tmp_path / "out.jpg"
    heic_to_jpeg(src, dst)
    with Image.open(dst) as im:
        im.load()
        assert im.format == "JPEG"
        assert im.size == (80, 60)
    assert capture_date(dst) == capture_date(src) == DT
    lat, lon = read_gps(dst)
    assert lat == pytest.approx(GPS[0], abs=1e-3) and lon == pytest.approx(GPS[1], abs=1e-3)
    assert src.exists()


def test_heic_to_jpeg_rotated_source_displays_the_same(tmp_path: Path):
    src = make_heic(tmp_path / "IMG_2.HEIC", DT, orientation=6, size=(80, 60))
    dst = tmp_path / "out.jpg"
    heic_to_jpeg(src, dst)
    assert _shown(dst) == _shown(src) == (60, 80)


def test_heic_to_jpeg_failure_raises_and_keeps_source(tmp_path: Path):
    src = tmp_path / "IMG_3.HEIC"
    src.write_bytes(b"broken heic")
    with pytest.raises(ConvertError):
        heic_to_jpeg(src, tmp_path / "out.jpg")
    assert src.exists()
    assert not (tmp_path / "out.jpg").exists()


def test_heic_to_jpeg_rejects_date_mismatch(tmp_path: Path, monkeypatch):
    src = make_heic(tmp_path / "IMG_4.HEIC", DT)
    import nfphotos.convert as conv

    real = conv.capture_date
    monkeypatch.setattr(conv, "capture_date", lambda p: None if Path(p).suffix == ".jpg" else real(p))
    with pytest.raises(ConvertError):
        heic_to_jpeg(src, tmp_path / "out.jpg")
    assert src.exists() and not (tmp_path / "out.jpg").exists()


def test_live_pairs_short_mov_only(tmp_path: Path):
    s1 = make_heic(tmp_path / "IMG_1.HEIC", DT)
    m1 = make_video(tmp_path / "IMG_1.MOV", "2019-08-14T16:32:05Z", duration=2.8)
    s2 = make_heic(tmp_path / "IMG_2.HEIC", DT)
    m2 = make_video(tmp_path / "IMG_2.MOV", "2019-08-14T16:32:05Z", duration=12)
    s3 = make_jpeg(tmp_path / "IMG_3.JPG", DT)
    m3 = make_video(tmp_path / "IMG_3.mov", "2019-08-14T16:32:05Z", duration=1.5)
    lone = make_video(tmp_path / "IMG_9.MOV", "2019-08-14T16:32:05Z", duration=2)
    pairs = live_pairs([s1, m1, s2, m2, s3, m3, lone])
    assert pairs == {s1: m1, s3: m3}


@pytest.fixture
def fake_raw(monkeypatch):
    import nfphotos.convert as conv
    from fixtures import FakeRaw

    FakeRaw.thumb = "full"
    monkeypatch.setattr(conv, "_imread", FakeRaw)
    return FakeRaw


def test_raw_uses_the_cameras_own_jpeg_and_keeps_date_gps_camera(tmp_path: Path, fake_raw):
    from fixtures import make_raw
    from nfphotos.camera import read_camera
    from nfphotos.convert import raw_to_jpeg
    from nfphotos.dates import capture_date

    src = make_raw(tmp_path / "DSC_0001.NEF", DT, gps=(38.19, 15.55), size=(60, 40))
    raw_to_jpeg(src, tmp_path / "out.jpg")
    with Image.open(tmp_path / "out.jpg") as im:
        assert im.format == "JPEG" and im.size == (60, 40)
        assert im.getpixel((2, 2))[2] > 150, "the camera's colours"
    assert capture_date(tmp_path / "out.jpg") == DT
    lat, lon = read_gps(tmp_path / "out.jpg")
    assert abs(lat - 38.19) < 1e-3 and abs(lon - 15.55) < 1e-3
    assert read_camera(open(tmp_path / "out.jpg", "rb"), "photo")[0] == "NIKON D3300"
    assert src.exists()


@pytest.mark.parametrize("thumb", ["small", None])
def test_raw_without_a_full_size_jpeg_is_developed(tmp_path: Path, fake_raw, thumb):
    from fixtures import make_raw
    from nfphotos.convert import raw_to_jpeg

    fake_raw.thumb = thumb
    src = make_raw(tmp_path / "DSC_0002.NEF", DT, size=(60, 40))
    raw_to_jpeg(src, tmp_path / "out.jpg")
    with Image.open(tmp_path / "out.jpg") as im:
        assert im.size == (60, 40)


def test_raw_that_does_not_open_raises_and_keeps_source(tmp_path: Path):
    from nfphotos.convert import raw_to_jpeg

    src = tmp_path / "broken.NEF"
    src.write_bytes(b"not a raw file")
    with pytest.raises(ConvertError):
        raw_to_jpeg(src, tmp_path / "out.jpg")
    assert src.exists() and not (tmp_path / "out.jpg").exists()
