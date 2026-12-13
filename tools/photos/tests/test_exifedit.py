import io
import struct
from datetime import datetime
from pathlib import Path

import numpy as np
import pytest
from PIL import Image, ImageOps

from fixtures import EXIF_IFD, GPS_IFD, MAKE, MODEL, LENS_MODEL, make_exif, make_jpeg, make_png

from nfphotos.convert import read_gps
from nfphotos.dates import image_date
from nfphotos.exifedit import (APP1_MAX, ExifError, Tiff, compose_orientation, edited_tiff, jpeg_segments,
                               orientation_of, pixel_chunks, read_tiff, scan_data, with_metadata, xmp_with_date)

DT = datetime(2019, 8, 14, 18, 32, 5)
NEW = datetime(2021, 5, 6, 7, 8, 9)


def _pattern() -> Image.Image:
    """3x2, every pixel different: any wrong rotation or mirror shows."""
    a = np.arange(18, dtype=np.uint8).reshape(2, 3, 3) * 13
    return Image.fromarray(a, "RGB")


@pytest.mark.parametrize("orientation", range(1, 9))
@pytest.mark.parametrize("rotate", [0, 90, 180, 270])
def test_compose_orientation_turns_the_displayed_photo_clockwise(orientation, rotate):
    def shown(o):
        im = _pattern()
        ex = Image.Exif()
        ex[0x0112] = o
        im.info["exif"] = ex.tobytes()
        im.getexif()[0x0112] = o
        return np.asarray(ImageOps.exif_transpose(im))

    want = np.asarray(Image.fromarray(shown(orientation)).rotate(-rotate, expand=True))  # PIL rotates counter-clockwise
    assert np.array_equal(shown(compose_orientation(orientation, rotate)), want)


def _strip_app1(data: bytes) -> bytes:
    return b"".join(data[s:e] for m, s, e in jpeg_segments(data) if m != 0xE1)


def test_jpeg_date_gps_orientation_written_and_nothing_else_changes(tmp_path: Path):
    src = tmp_path / "a.jpg"
    img = Image.new("RGB", (64, 48), (200, 30, 30))
    exif = make_exif(DT, gps=(37.85, 15.28), camera=("Apple", "iPhone 15 Pro"), lens="Main 24mm")
    exif[0x013B] = "Andrea"  # Artist: a tag the editor knows nothing about
    img.save(src, "JPEG", quality=90, exif=exif.tobytes(), icc_profile=b"\x00" * 200)
    data = src.read_bytes()
    out = with_metadata(data, NEW, (45.4642, 9.19), 6)
    dst = tmp_path / "b.jpg"
    dst.write_bytes(out)
    assert scan_data(out) == scan_data(data)
    assert _strip_app1(out) == _strip_app1(data), "only the Exif segment may change"
    assert image_date(dst) == NEW
    lat, lon = read_gps(dst)
    assert abs(lat - 45.4642) < 1e-5 and abs(lon - 9.19) < 1e-5
    assert orientation_of(out) == 6
    with Image.open(dst) as im:
        ex = im.getexif()
        assert ex[MAKE] == "Apple" and ex[MODEL] == "iPhone 15 Pro" and ex[0x013B] == "Andrea"
        assert ex.get_ifd(EXIF_IFD)[LENS_MODEL] == "Main 24mm"
        assert ex.get_ifd(EXIF_IFD)[0x9004] == "2021:05:06 07:08:09"
        assert im.info.get("icc_profile") == b"\x00" * 200
        im.load()


def test_untouched_fields_stay(tmp_path: Path):
    data = make_jpeg(tmp_path / "a.jpg", DT, gps=(37.85, 15.28), orientation=8).read_bytes()
    out = with_metadata(data, date=NEW)
    (tmp_path / "b.jpg").write_bytes(out)
    assert image_date(tmp_path / "b.jpg") == NEW
    assert orientation_of(out) == 8
    lat, lon = read_gps(tmp_path / "b.jpg")
    assert abs(lat - 37.85) < 1e-4 and abs(lon - 15.28) < 1e-4


def test_jpeg_without_exif_gets_one(tmp_path: Path):
    data = make_jpeg(tmp_path / "a.jpg").read_bytes()
    assert read_tiff(data) is None
    out = with_metadata(data, NEW, (-33.86, -151.2))
    (tmp_path / "b.jpg").write_bytes(out)
    assert image_date(tmp_path / "b.jpg") == NEW
    lat, lon = read_gps(tmp_path / "b.jpg")
    assert abs(lat + 33.86) < 1e-5 and abs(lon + 151.2) < 1e-5
    assert scan_data(out) == scan_data(data)


def test_xmp_dates_follow(tmp_path: Path):
    data = make_jpeg(tmp_path / "a.jpg", DT).read_bytes()
    xmp = (b'<x:xmpmeta><rdf:Description xmp:CreateDate="2019-08-14T18:32:05+02:00">'
           b"<photoshop:DateCreated>2019-08-14T18:32:05.120</photoshop:DateCreated></rdf:Description></x:xmpmeta>")
    payload = b"http://ns.adobe.com/xap/1.0/\x00" + xmp
    seg = b"\xff\xe1" + struct.pack(">H", len(payload) + 2) + payload
    data = data[:2] + seg + data[2:]
    out = with_metadata(data, date=NEW)
    assert b'xmp:CreateDate="2021-05-06T07:08:09+02:00"' in out
    assert b"<photoshop:DateCreated>2021-05-06T07:08:09</photoshop:DateCreated>" in out
    assert b"2019-08-14" not in out.split(b"http://ns.adobe.com/xap/1.0/")[1]
    assert scan_data(out) == scan_data(data)
    assert xmp_with_date(b"no dates here", NEW) == b"no dates here"


def test_png_exif_chunk(tmp_path: Path):
    data = make_png(tmp_path / "a.png").read_bytes()
    out = with_metadata(data, NEW, (37.85, 15.28), 3)
    (tmp_path / "b.png").write_bytes(out)
    assert pixel_chunks(out) == pixel_chunks(data)
    assert image_date(tmp_path / "b.png") == NEW
    assert read_gps(tmp_path / "b.png") is not None
    assert orientation_of(out) == 3
    again = with_metadata(out, date=DT)  # an existing eXIf is replaced, not duplicated
    assert again.count(b"eXIf") == 1
    (tmp_path / "c.png").write_bytes(again)
    assert image_date(tmp_path / "c.png") == DT and orientation_of(again) == 3


def test_big_endian_tiff_is_edited_in_its_own_byte_order():
    mm = b"MM\x00*\x00\x00\x00\x08" + b"\x00\x00" + b"\x00\x00\x00\x00"
    t = Tiff(edited_tiff(mm, NEW, (1.5, 2.5), 6))
    assert t.bo == ">" and t.orientation() == 6
    assert t.get("exif", 0x9003) == b"2021:05:06 07:08:09\x00"
    assert t.get("gps", 1) == b"N\x00"


def test_garbage_is_refused():
    with pytest.raises(ExifError):
        with_metadata(b"not an image at all", date=NEW)
    with pytest.raises(ExifError):
        Tiff(b"XX*\x00")
