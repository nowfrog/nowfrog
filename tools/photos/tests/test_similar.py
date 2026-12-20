"""Near duplicates offered by the app's Duplicates screen."""
import io
import json

import numpy as np
import pytest
from PIL import Image, ImageFilter

from fixtures import fake_embed_texts

from nfphotos.config import make_config
from nfphotos.export import export
from nfphotos.similar import groups, sharpness
from nfphotos.store import Store


@pytest.fixture
def cfg(tmp_path):
    c = make_config(tmp_path / "Photos Archive", state_dir=tmp_path / "state")
    c.root.mkdir(parents=True)
    (c.export_dir / "packs").mkdir(parents=True)
    return c


def noise(blur=0):
    im = Image.fromarray(np.random.default_rng(1).integers(0, 255, (300, 400, 3), dtype=np.uint8), "RGB")
    return im.filter(ImageFilter.GaussianBlur(blur)) if blur else im


def add(cfg, s, pid, at, angle=0.0, w=4000, h=3000, kind="photo", blur=0, flags=()):
    """A photo whose embedding points `angle` radians away from the others' and whose thumbnail is blurred by `blur`."""
    s.add_photo({"id": pid, "src_hash": pid * 4, "rel_path": f"2024/{pid}.jpg", "taken": at, "kind": kind, "w": w, "h": h})
    v = np.zeros(512, dtype=np.float32)
    v[0], v[1] = np.cos(angle), np.sin(angle)
    s.save_index(pid, v, "", None, None)
    buf = io.BytesIO()
    noise(blur).save(buf, "JPEG")
    (cfg.export_dir / "packs" / f"{pid}.bin").write_bytes(buf.getvalue())
    s.add_thumbs(f"{pid}.bin", [(pid, 0, buf.tell())])
    if flags:
        s.db.execute("INSERT INTO labels(id, tags, colors, flags) VALUES(?,?,?,?)", (pid, "[]", "[]", json.dumps(list(flags))))


def at(sec, minute=0):
    return f"2024-05-01T10:{minute:02d}:{sec:02d}"


def test_a_burst_is_one_group_with_the_sharpest_first(cfg):
    with Store(cfg.db_path) as s:
        add(cfg, s, "a", at(0), blur=3)
        add(cfg, s, "b", at(2))
        add(cfg, s, "c", at(4), blur=1)
        assert groups(cfg, s) == [["b", "a", "c"]]


def test_full_size_wins_over_a_sharper_small_one(cfg):
    with Store(cfg.db_path) as s:
        add(cfg, s, "small", at(0), w=800, h=600)
        add(cfg, s, "full", at(1), blur=2)
        assert groups(cfg, s) == [["full", "small"]]


def test_other_scenes_other_moments_and_turned_shots_are_not_grouped(cfg):
    with Store(cfg.db_path) as s:
        add(cfg, s, "a", at(0))
        add(cfg, s, "other-scene", at(2), angle=0.6)
        add(cfg, s, "later", at(0, 5), angle=0.6)
        add(cfg, s, "upright", at(2, 5), angle=0.6, w=3000, h=4000)
        assert groups(cfg, s) == []


def test_a_slow_drift_is_split(cfg):
    with Store(cfg.db_path) as s:
        for i, pid in enumerate("abcd"):  # each like the one before (cos 0.25 = 0.97), not like the first (cos 0.5 = 0.88)
            add(cfg, s, pid, at(i), angle=0.25 * i)
        assert sorted(sorted(g) for g in groups(cfg, s)) == [["a", "b"], ["c", "d"]]


def test_videos_undated_photos_and_screens_are_left_out(cfg):
    with Store(cfg.db_path) as s:
        for i in (1, 2):
            add(cfg, s, f"v{i}", at(i), kind="video")
            add(cfg, s, f"u{i}", None)
            add(cfg, s, f"s{i}", at(i, 9), flags=["screenshot"])
        assert groups(cfg, s) == []


def test_newest_group_first_and_published_in_the_manifest(cfg):
    with Store(cfg.db_path) as s:
        for pid, t in (("a", at(0)), ("b", at(1)), ("c", at(0, 9)), ("d", at(1, 9))):
            add(cfg, s, pid, t)
        s.save_cameras([(p, None, None) for p in "abcd"])
        s.save_visual([(p, [], False, 0.5, None) for p in "abcd"])
        export(cfg, s, embed_texts=fake_embed_texts)
    m = json.loads((cfg.export_dir / "manifest.json").read_text(encoding="utf-8"))
    assert [sorted(g) for g in m["similar"]] == [["c", "d"], ["a", "b"]]


def test_sharpness_orders_blur():
    assert sharpness(noise()) > sharpness(noise(1)) > sharpness(noise(3))
