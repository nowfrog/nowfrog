import json
from datetime import datetime
from pathlib import Path

import pytest

from fixtures import fake_embed_texts, make_jpeg, make_png, make_video
from test_export import add_and_index, cfg, manifest  # noqa: F401  (cfg fixture)

from nfphotos.camera import camera_name, read_camera, video_camera
from nfphotos.export import export
from nfphotos.store import Store


@pytest.mark.parametrize("make, model, expected", [
    ("Apple", "iPhone 15 Pro", "Apple iPhone 15 Pro"),
    ("LG Electronics", "LG-H870", "LG Electronics LG-H870"),
    ("Canon", "Canon EOS 5D Mark III", "Canon EOS 5D Mark III"),
    ("NIKON CORPORATION", "NIKON D750", "NIKON D750"),
    ("samsung", "SM-G991B", "samsung SM-G991B"),
    ("  Apple\x00 ", " iPhone  8 \x00", "Apple iPhone 8"),
    ("", "iPhone 8", "iPhone 8"),
    ("Apple", "", "Apple"),
    (None, None, None),
    ("  ", "\x00", None),
])
def test_camera_name_joins_make_and_model_without_repeating_the_make(make, model, expected):
    assert camera_name(make, model) == expected


def test_reads_make_model_and_lens_from_exif(tmp_path: Path):
    p = make_jpeg(tmp_path / "a.jpg", datetime(2023, 1, 2, 3, 4, 5), camera=("Apple", "iPhone 15 Pro"),
                  lens="iPhone 15 Pro back camera 6.86mm f/1.78")
    assert read_camera(p, "photo") == ("Apple iPhone 15 Pro", "iPhone 15 Pro back camera 6.86mm f/1.78")


def test_no_exif_gives_nothing(tmp_path: Path):
    assert read_camera(make_png(tmp_path / "a.png"), "photo") == (None, None)
    assert read_camera(tmp_path / "missing.jpg", "photo") == (None, None)


def test_video_camera_from_quicktime_metadata():
    info = ("  Metadata:\n    com.apple.quicktime.make: Apple\n    com.apple.quicktime.model: iPhone 12 mini\n"
            "    com.apple.quicktime.software: 17.1\n")
    assert video_camera(info) == "Apple iPhone 12 mini"
    assert video_camera("  Metadata:\n    major_brand     : isom\n") is None


def test_reads_a_real_video(tmp_path: Path):
    v = make_video(tmp_path / "v.mov", "2021-06-01T08:00:00Z", camera=("Apple", "iPhone 12 mini"))
    assert read_camera(v, "video") == ("Apple iPhone 12 mini", None)


def test_export_adds_cam_and_lens_and_backfills_without_reindexing(cfg, monkeypatch):  # noqa: F811
    make_jpeg(cfg.root / "a.jpg", datetime(2019, 8, 14, 18, 32, 5), camera=("LG Electronics", "LG-H870"), lens="LG lens")
    make_jpeg(cfg.root / "b.jpg", datetime(2020, 2, 3, 4, 5, 6), color=(1, 2, 3))
    add_and_index(cfg)
    with Store(cfg.db_path) as s:
        export(cfg, s, embed_texts=fake_embed_texts)
    m = manifest(cfg)
    by_taken = {e["taken"][:4]: e for e in m["photos"]}
    assert by_taken["2019"]["cam"] == "LG Electronics LG-H870"
    assert by_taken["2019"]["lens"] == "LG lens"
    assert "cam" not in by_taken["2020"] and "lens" not in by_taken["2020"]

    # Already-read photos are not read again (a database from before cameras existed is backfilled once).
    import nfphotos.export as ex
    calls = []
    monkeypatch.setattr(ex, "read_camera", lambda p, k: calls.append(p) or (None, None))
    with Store(cfg.db_path) as s:
        export(cfg, s, embed_texts=fake_embed_texts)
    assert calls == []
    with Store(cfg.db_path) as s:
        s.db.execute("DELETE FROM cameras")
        s.db.commit()
        export(cfg, s, embed_texts=fake_embed_texts)
    assert len(calls) == 2


def test_forgetting_a_photo_forgets_its_camera(cfg):  # noqa: F811
    make_jpeg(cfg.root / "a.jpg", datetime(2019, 8, 14, 18, 32, 5), camera=("Apple", "iPhone 8"))
    add_and_index(cfg)
    with Store(cfg.db_path) as s:
        export(cfg, s, embed_texts=fake_embed_texts)
        pid = s.all_photos()[0]["id"]
        assert s.camera(pid) == ("Apple iPhone 8", None)
        s.delete_photo(pid)
        assert s.camera(pid) is None
