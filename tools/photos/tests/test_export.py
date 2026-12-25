import io
import json
from datetime import datetime
from pathlib import Path

import numpy as np
import pytest
from PIL import Image

from fixtures import fake_embed_texts, make_jpeg, make_png, make_video
from test_index_ml import FakeModels

from nfphotos.config import make_config
from nfphotos.export import export
from nfphotos.faces import Face
from nfphotos.index_ml import index_pending
from nfphotos.ingest import ingest
from nfphotos.store import Store
from nfphotos.upload import UploadError, upload


class FaceModels(FakeModels):
    def faces(self, image):
        v = np.zeros(128, dtype=np.float32)
        v[0] = 1
        if image.size[0] >= 600:
            return [Face(box=(0.1, 0.2, 0.3, 0.4), vec=v)]
        return []


@pytest.fixture
def cfg(tmp_path: Path):
    c = make_config(tmp_path / "Photos Archive", state_dir=tmp_path / "state")
    c.root.mkdir(parents=True)
    return c


def add_and_index(cfg, models=None):
    ingest(cfg, [], dry_run=False)
    with Store(cfg.db_path) as s:
        index_pending(cfg, s, models=models or FaceModels())


def seed(cfg):
    make_jpeg(cfg.root / "wide.jpg", datetime(2019, 8, 14, 18, 32, 5), gps=(37.85, 15.28), size=(900, 600))
    make_jpeg(cfg.root / "tall.jpg", datetime(2020, 2, 3, 4, 5, 6), size=(300, 450), color=(10, 200, 10))
    make_video(cfg.root / "clip.mp4", "2021-06-01T08:00:00Z", duration=2.0, size=(96, 64))
    make_png(cfg.root / "nodate.png", size=(50, 100))
    add_and_index(cfg)


def manifest(cfg):
    return json.loads((cfg.export_dir / "manifest.json").read_text(encoding="utf-8"))


def test_thumb_ranges_decode_with_the_photos_aspect(cfg):
    seed(cfg)
    with Store(cfg.db_path) as s:
        export(cfg, s, embed_texts=fake_embed_texts)
    m = manifest(cfg)
    assert m["version"] == 1 and len(m["photos"]) == 4
    for p in m["photos"]:
        blob = (cfg.export_dir / "packs" / p["pack"]).read_bytes()[p["off"]:p["off"] + p["len"]]
        with Image.open(io.BytesIO(blob)) as im:
            assert im.format == "JPEG"
            assert max(im.size) <= 400
            assert im.size[0] / im.size[1] == pytest.approx(p["w"] / p["h"], rel=0.03)


def test_manifest_order_fields_and_no_absolute_paths(cfg):
    seed(cfg)
    with Store(cfg.db_path) as s:
        export(cfg, s, embed_texts=fake_embed_texts)
    raw = (cfg.export_dir / "manifest.json").read_text(encoding="utf-8")
    assert str(cfg.root) not in raw and cfg.root.as_posix() not in raw and ":\\\\" not in raw
    photos = manifest(cfg)["photos"]
    assert [p["path"] for p in photos] == [
        "2021/2021-06-01_100000.mp4", "2020/2020-02-03_040506.jpg", "2019/2019-08-14_183205.jpg", "Senza data/nodate.png"]
    assert photos[0]["kind"] == "video" and photos[3]["taken"] is None
    assert photos[0]["dur"] == pytest.approx(2.0, abs=0.2) and "dur" not in photos[1]
    wide = photos[2]
    assert wide["place"] == "P37.9,15.3" and wide["text"] == "CIAO"
    assert wide["faces"] == [{"c": 1, "b": [0.1, 0.2, 0.3, 0.4]}]
    assert "place" not in photos[1]
    assert manifest(cfg)["clusters"][0]["c"] == 1 and manifest(cfg)["clusters"][0]["cover"] == wide["id"]


def test_embeddings_rows_follow_manifest(cfg):
    seed(cfg)
    with Store(cfg.db_path) as s:
        export(cfg, s, embed_texts=fake_embed_texts)
        photos = manifest(cfg)["photos"]
        data = (cfg.export_dir / "embeddings.f16").read_bytes()
        assert len(data) == 1024 * len(photos)
        mat = np.frombuffer(data, dtype="<f2").reshape(len(photos), 512)
        for i, p in enumerate(photos):
            assert np.array_equal(mat[i], s.embedding(p["id"]))


def test_second_export_writes_only_a_new_pack(cfg):
    seed(cfg)
    with Store(cfg.db_path) as s:
        first = export(cfg, s, pack_size=2, embed_texts=fake_embed_texts)
    packs = sorted((cfg.export_dir / "packs").iterdir())
    assert [p.name for p in packs] == ["p0001.bin", "p0002.bin"]
    before = {p.name: (p.read_bytes(), p.stat().st_mtime_ns) for p in packs}
    assert [p.name for p in first] == ["p0001.bin", "p0002.bin", "embeddings.f16", "vocab.f16", "vocab.json",
                                       "manifest.json"]
    upload(cfg, first, runner=lambda *a, **k: _ok())
    make_jpeg(cfg.root / "new.jpg", datetime(2022, 1, 1), color=(9, 9, 200))
    add_and_index(cfg)
    with Store(cfg.db_path) as s:
        second = export(cfg, s, pack_size=2, embed_texts=fake_embed_texts)
    assert [p.name for p in second] == ["p0003.bin", "embeddings.f16", "manifest.json"]
    for p in packs:
        assert (p.read_bytes(), p.stat().st_mtime_ns) == before[p.name]
    assert len(manifest(cfg)["photos"]) == 5


class _ok:
    returncode = 0
    stdout = b""
    stderr = b""


def test_upload_order_keys_and_retry_after_failure(cfg):
    seed(cfg)
    with Store(cfg.db_path) as s:
        changed = export(cfg, s, pack_size=2, embed_texts=fake_embed_texts)
    calls = []

    def failing(cmd, **kw):
        calls.append(cmd)
        r = _ok()
        r.returncode = 1 if any(str(a).endswith("p0002.bin") for a in cmd) else 0
        return r

    with pytest.raises(UploadError):
        upload(cfg, changed, runner=failing, sleep=lambda s: None)
    calls.clear()
    with Store(cfg.db_path) as s:
        again = export(cfg, s, pack_size=2, embed_texts=fake_embed_texts)
    assert [p.name for p in again] == ["p0002.bin", "embeddings.f16", "vocab.f16", "vocab.json", "manifest.json"]
    upload(cfg, again, runner=lambda cmd, **kw: calls.append((cmd, kw)) or _ok())
    keys = [c[0][c[0].index("put") + 1] for c in calls]
    assert keys == ["nowfrog-backup/photos/v1/packs/p0002.bin", "nowfrog-backup/photos/v1/embeddings.f16",
                    "nowfrog-backup/photos/v1/vocab.f16", "nowfrog-backup/photos/v1/vocab.json",
                    "nowfrog-backup/photos/v1/manifest.json"]
    cmd, kw = calls[0]
    assert "--remote" in cmd and Path(kw["cwd"]).name == "worker"


def test_upload_retries_a_network_blip_then_goes_on(cfg):
    seed(cfg)
    with Store(cfg.db_path) as s:
        changed = export(cfg, s, pack_size=2, embed_texts=fake_embed_texts)
    tries, waits = [], []

    def blip(cmd, **kw):
        name = Path(cmd[cmd.index("--file") + 1]).name
        tries.append(name)
        r = _ok()
        if name == "embeddings.f16" and tries.count(name) < 3:
            r.returncode, r.stderr = 1, b"X [ERROR] fetch failed"
        return r

    upload(cfg, changed, runner=blip, sleep=waits.append)
    assert tries.count("embeddings.f16") == 3
    assert waits == [5, 20]
    assert tries[-1] == "manifest.json"


def test_upload_gives_up_after_three_tries(cfg):
    seed(cfg)
    with Store(cfg.db_path) as s:
        changed = export(cfg, s, pack_size=2, embed_texts=fake_embed_texts)
    tries = []

    def down(cmd, **kw):
        tries.append(Path(cmd[cmd.index("--file") + 1]).name)
        r = _ok()
        r.returncode, r.stderr = 1, b"X [ERROR] fetch failed"
        return r

    with pytest.raises(UploadError, match="after 3 tries"):
        upload(cfg, changed, runner=down, sleep=lambda s: None)
    assert tries == ["p0001.bin"] * 3
