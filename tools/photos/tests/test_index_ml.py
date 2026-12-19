"""Concepts, text, place. Tests marked `ml` load the real models (downloaded on first run)."""
from datetime import datetime
from pathlib import Path

import numpy as np
import pytest
from PIL import Image, ImageDraw, ImageFont

from fixtures import fake_embed_texts, make_jpeg, make_video

from nfphotos.config import make_config
from nfphotos.index_ml import Models, index_pending, video_gps
from nfphotos.ingest import ingest
from nfphotos.store import DAMAGED, Store

DT = datetime(2019, 8, 14, 18, 32, 5)


@pytest.fixture
def cfg(tmp_path: Path):
    c = make_config(tmp_path / "Photos Archive", state_dir=tmp_path / "state")
    c.root.mkdir(parents=True)
    return c


class FakeModels(Models):
    def __init__(self):
        self.embedded: list[tuple[int, int]] = []

    def embed_images(self, images):
        self.embedded += [im.size for im in images]
        v = np.ones((len(images), 512), dtype=np.float32)
        return (v / np.linalg.norm(v, axis=1, keepdims=True)).astype(np.float16)

    def embed_texts(self, texts):
        return fake_embed_texts(texts)

    def ocr(self, image):
        return "CIAO" if image.getpixel((0, 0))[0] > 100 else ""

    def place(self, lat, lon):
        return f"P{lat:.1f},{lon:.1f}"

    def faces(self, image):
        return []


def test_index_pending_writes_rows_and_marks_indexed(cfg):
    make_jpeg(cfg.root / "a.jpg", DT, gps=(37.85, 15.28), size=(80, 60))
    make_jpeg(cfg.root / "b.jpg", datetime(2020, 1, 1), color=(10, 10, 10))
    make_video(cfg.root / "v.mp4", "2021-01-01T10:00:00Z", duration=2.0)
    ingest(cfg, [], dry_run=False)
    fake = FakeModels()
    with Store(cfg.db_path) as s:
        assert index_pending(cfg, s, models=fake) == 3
        assert index_pending(cfg, s, models=fake) == 0
        photos = s.all_photos()
        assert all(p["indexed"] == 1 for p in photos)
        vec = s.embedding(photos[0]["id"])
        assert vec.dtype == np.float16 and vec.shape == (512,)
        by_name = {p["rel_path"].split("/")[-1]: p["id"] for p in photos}
        assert s.ocr_text(by_name["2019-08-14_183205.jpg"]) == "CIAO"
        assert s.ocr_text(by_name["2020-01-01_000000.jpg"]) == ""
        place = s.place(by_name["2019-08-14_183205.jpg"])
        assert place["place"] == "P37.9,15.3" and place["lat"] == pytest.approx(37.85, abs=1e-3)
        assert s.place(by_name["2020-01-01_000000.jpg"]) is None
    assert len(fake.embedded) == 3


def test_index_pending_survives_a_broken_file(cfg):
    make_jpeg(cfg.root / "a.jpg", DT)
    ingest(cfg, [], dry_run=False)
    with Store(cfg.db_path) as s:
        rel = s.all_photos()[0]["rel_path"]
        (cfg.root / rel).write_bytes(b"corrupted later")
        assert index_pending(cfg, s, models=FakeModels()) == 0
        assert s.all_photos()[0]["indexed"] == DAMAGED  # read in full and broken: not retried every run


def test_video_gps_from_iso6709():
    info = "    location        : +37.8500+015.2800/\n"
    assert video_gps(info) == pytest.approx((37.85, 15.28))
    assert video_gps("    com.apple.quicktime.location.ISO6709: +37.8500+015.2800+100.000/") == pytest.approx((37.85, 15.28))
    assert video_gps("nothing") is None


# ---- real models -------------------------------------------------------------

@pytest.fixture(scope="module")
def real():
    from nfphotos.index_ml import RealModels

    return RealModels()


@pytest.mark.ml
def test_red_square_matches_its_caption(real):
    img = Image.new("RGB", (256, 256), "white")
    ImageDraw.Draw(img).rectangle((48, 48, 208, 208), fill=(220, 0, 0))
    v = real.embed_images([img]).astype(np.float32)[0]
    t_red = real.embed_text("a red square").astype(np.float32)
    t_boat = real.embed_text("a boat").astype(np.float32)
    assert abs(np.linalg.norm(v) - 1) < 1e-2
    assert v @ t_red > v @ t_boat


@pytest.mark.ml
def test_ocr_reads_rendered_text(real):
    img = Image.new("RGB", (640, 160), "white")
    ImageDraw.Draw(img).text((20, 40), "NOWFROG 2026", fill="black", font=ImageFont.load_default(size=64))
    assert "NOWFROG" in real.ocr(img).upper()


@pytest.mark.ml
def test_place_name_taormina(real):
    assert "Taormina" in real.place(37.85, 15.28)
    assert real.place(37.85, 15.28).endswith(", IT")


def test_rapidocr_warnings_are_silenced(capsys):
    import logging

    from nfphotos.index_ml import quiet_ocr_logs

    log = logging.getLogger("RapidOCR")
    h = logging.StreamHandler()
    log.addHandler(h)
    log.setLevel(logging.INFO)
    h.setLevel(logging.INFO)
    try:
        quiet_ocr_logs()
        log.warning("The text detection result is empty")
        log.info("loading model")
        assert capsys.readouterr().err == ""
        log.error("real failure")
        assert "real failure" in capsys.readouterr().err
    finally:
        log.removeHandler(h)
