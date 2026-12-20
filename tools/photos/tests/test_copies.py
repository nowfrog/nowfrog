"""Copies of the same photo: found, compared on the real files, one kept; new ones never filed."""
import json
from datetime import date, datetime, timedelta
from pathlib import Path

import numpy as np
import pytest
from PIL import Image

from fixtures import make_exif
from test_index_ml import FakeModels

from nfphotos import copies
from nfphotos.cli import run_process
from nfphotos.config import make_config
from nfphotos.ingest import ingest
from nfphotos.store import Store

WHEN = datetime(2019, 8, 14, 18, 32, 5)
NAME = "2019/2019-08-14_183205"


@pytest.fixture
def cfg(tmp_path: Path):
    c = make_config(tmp_path / "Photos Archive", state_dir=tmp_path / "state")
    c.root.mkdir(parents=True)
    return c


def shot(path: Path, seed=7, quality=90, when=WHEN, gps=None, spot=False, fmt="JPEG"):
    rng = np.random.default_rng(seed)
    im = Image.fromarray(rng.integers(0, 255, (12, 16, 3), dtype=np.uint8)).resize((800, 600), Image.BICUBIC)
    if spot:  # something moved between two shots of a burst
        im.paste((255, 255, 255), (300, 200, 360, 260))
        im.paste((0, 0, 0), (360, 200, 420, 260))
    im.save(path, fmt, quality=quality, exif=make_exif(when, gps).tobytes())


def run(cfg, choose_copies=None):
    return run_process(cfg, [], dry_run=False, today=date(2026, 12, 20), models=FakeModels(), upload=False,
                       choose_copies=choose_copies)[0]


def files(cfg):
    return sorted(p.relative_to(cfg.root).as_posix() for p in cfg.root.glob("*/*.jpg"))


def seed_copies(cfg, monkeypatch, *shots):
    """Files that got in before new copies were checked."""
    with monkeypatch.context() as m:
        m.setattr(copies, "filed_copy", lambda *a: None)
        for i, kw in enumerate(shots):
            shot(cfg.root / f"in{i}.jpg", **kw)
            run(cfg)
    with Store(cfg.db_path) as s:
        ids = {r["rel_path"]: r["id"] for r in s.all_photos()}
        v = np.ones(512, dtype="<f2").tobytes()
        s.db.execute("UPDATE embeddings SET vec=?", (v,))
        s.db.commit()
    return ids


def test_the_best_version_stays_and_stands_for_the_copy(cfg, monkeypatch):
    ids = seed_copies(cfg, monkeypatch, dict(quality=70, gps=(38.2, 15.5)), dict(quality=95))
    asked = []
    s = run(cfg, choose_copies=lambda n: asked.append(n) or True)
    assert asked == [1]
    assert s.copies == [f"{NAME}.jpg"] and files(cfg) == [f"{NAME}_2.jpg"] and s.freed > 0
    man = json.loads((cfg.export_dir / "manifest.json").read_text(encoding="utf-8"))
    assert [p["id"] for p in man["photos"]] == [ids[f"{NAME}_2.jpg"]]
    assert man["merged"] == {ids[f"{NAME}.jpg"]: ids[f"{NAME}_2.jpg"]}
    assert man["photos"][0]["gps"] == [38.2, 15.5], "the position only the copy had is kept"


def test_keeping_them_deletes_nothing(cfg, monkeypatch):
    seed_copies(cfg, monkeypatch, dict(quality=70), dict(quality=95))
    s = run(cfg, choose_copies=lambda n: False)
    assert s.copies == [] and len(files(cfg)) == 2


def test_burst_shots_stay_and_are_not_offered_again(cfg, monkeypatch):
    seed_copies(cfg, monkeypatch, dict(), dict(spot=True))
    asked = []
    for _ in range(2):
        assert run(cfg, choose_copies=lambda n: asked.append(n) or True).copies == []
    assert asked == [1] and len(files(cfg)) == 2


def test_an_edited_photo_is_the_one_that_stays(cfg, monkeypatch):
    ids = seed_copies(cfg, monkeypatch, dict(quality=70), dict(quality=95))
    with Store(cfg.db_path) as s:
        s.db.execute("INSERT INTO edits(id) VALUES(?)", (ids[f"{NAME}.jpg"],))
        s.db.commit()
        done = copies.delete_copies(cfg, s, copies.likely(s))
    assert done.paths == [f"{NAME}_2.jpg"] and files(cfg) == [f"{NAME}.jpg"]


def test_a_file_that_cannot_be_deleted_stays_whole_in_the_index(cfg, monkeypatch):
    seed_copies(cfg, monkeypatch, dict(quality=70), dict(quality=95))
    monkeypatch.setattr(Path, "unlink", lambda *a, **k: (_ for _ in ()).throw(PermissionError("busy")))
    with Store(cfg.db_path) as s:
        done = copies.delete_copies(cfg, s, copies.likely(s))
        assert done.paths == [] and len(done.errors) == 1 and s.merged() == {} and len(s.all_photos()) == 2


def test_a_new_copy_is_not_filed(cfg):
    shot(cfg.root / "a.jpg", quality=95)
    run(cfg)
    shot(cfg.root / "b.jpg", quality=70)
    s = run(cfg)
    assert s.duplicates == 1 and s.processed == 0 and files(cfg) == [f"{NAME}.jpg"] and not (cfg.root / "b.jpg").exists()


def test_a_better_new_copy_takes_the_place_of_the_old_one(cfg):
    shot(cfg.root / "a.jpg", quality=60)
    run(cfg)
    shot(cfg.root / "b.jpg", quality=95)
    s = run(cfg)
    assert s.duplicates == 1 and files(cfg) == [f"{NAME}_2.jpg"] and s.errors == []
    with Store(cfg.db_path) as st:
        assert len(st.all_photos()) == 1 and len(st.merged()) == 1


def test_a_new_shot_of_the_same_second_is_filed(cfg):
    shot(cfg.root / "a.jpg")
    run(cfg)
    shot(cfg.root / "b.jpg", spot=True)
    assert run(cfg).processed == 1 and len(files(cfg)) == 2


def same_jpeg(monkeypatch):
    """Two different HEIC that convert to the very same JPEG."""
    from nfphotos import ingest as ing

    monkeypatch.setattr(ing, "heic_to_jpeg", lambda src, dst: shot(dst))


def test_heic_that_converts_to_a_photo_already_filed(cfg, monkeypatch):
    import pillow_heif

    pillow_heif.register_heif_opener()
    same_jpeg(monkeypatch)
    shot(cfg.root / "a.heic", fmt="HEIF")
    run(cfg)
    shot(cfg.root / "b.heic", fmt="HEIF", quality=50)
    s = run(cfg)
    assert s.errors == [] and s.duplicates == 1 and files(cfg) == [f"{NAME}.jpg"] and not (cfg.root / "b.heic").exists()


def test_a_second_file_left_by_the_old_error_is_cleaned_up(cfg):
    shot(cfg.root / "a.jpg")
    run(cfg)
    first, second = cfg.root / f"{NAME}.jpg", cfg.root / f"{NAME}_2.jpg"
    second.write_bytes(first.read_bytes())
    with Store(cfg.db_path) as s:
        row = s.all_photos()[0]
        s.add_pending({**{k: row[k] for k in ("id", "taken", "kind", "w", "h")}, "src": str(cfg.root / "gone.heic"),
                       "src_hash": "f" * 64, "rel_path": f"{NAME}_2.jpg", "converted": 1, "live": None})
    s = ingest(cfg, [], dry_run=False)
    assert s.errors == [] and files(cfg) == [f"{NAME}.jpg"]
    with Store(cfg.db_path) as st:
        assert st.pending() == []


def film(path: Path, size="640x360", pattern="testsrc2", length=3, when=None):
    import subprocess

    from nfphotos.dates import ffmpeg_exe

    meta = ["-movflags", "use_metadata_tags", "-metadata", f"com.apple.quicktime.creationdate={when}"] if when else []
    subprocess.run([ffmpeg_exe(), "-y", "-loglevel", "error", "-f", "lavfi", "-i", f"{pattern}=s={size}:d={length}:r=10",
                    "-c:v", "libx264", "-pix_fmt", "yuv420p", *meta, str(path)], check=True, capture_output=True)


DATED = "2024-05-01T10:00:00+0200"


def video_groups(store):
    v = np.ones(512, dtype="<f2").tobytes()
    store.db.execute("UPDATE embeddings SET vec=?", (v,))
    store.db.commit()
    return copies.likely(store)


def all_files(cfg):
    return sorted(p.relative_to(cfg.root).as_posix() for p in cfg.root.glob("*/*.*") if not p.parent.name.startswith("."))


def test_the_best_video_stays_and_gets_the_date_of_its_copy(cfg):
    film(cfg.root / "big.mov", "1280x720")
    run(cfg)
    film(cfg.root / "small.mp4", "640x360", when=DATED)
    run(cfg)
    with Store(cfg.db_path) as s:
        big = next(r for r in s.all_photos() if r["w"] == 1280)
        done = copies.delete_copies(cfg, s, video_groups(s))
        assert len(done.paths) == 1 and done.errors == []
        (left,) = s.all_photos()
        assert left["id"] == big["id"] and left["taken"].startswith("2024-05-01") and s.pending() == []
        assert all_files(cfg) == [left["rel_path"]] and left["rel_path"].startswith("2024/")


def test_different_videos_of_the_same_length_stay(cfg):
    film(cfg.root / "a.mov")
    film(cfg.root / "b.mp4", pattern="smptebars")
    run(cfg)
    with Store(cfg.db_path) as s:
        groups = video_groups(s)
        assert len(groups) == 1
        assert copies.delete_copies(cfg, s, groups).paths == [] and len(s.all_photos()) == 2
        assert copies.likely(s) == []


def slow_drive(monkeypatch, times):
    """The first `times` looks at a video take too long (Drive still downloading it)."""
    import subprocess

    real, left = copies.film, [times]

    def film(path, length):
        if left[0] > 0:
            left[0] -= 1
            raise subprocess.TimeoutExpired("ffmpeg", 180)
        return real(path, length)

    monkeypatch.setattr(copies, "film", film)


def test_a_slow_video_is_tried_again_once_downloaded(cfg, monkeypatch):
    film(cfg.root / "big.mov", "1280x720")
    run(cfg)
    film(cfg.root / "small.mp4", "640x360")
    run(cfg)
    slow_drive(monkeypatch, 1)
    with Store(cfg.db_path) as s:
        done = copies.delete_copies(cfg, s, video_groups(s))
        assert len(done.paths) == 1 and done.errors == []


def test_a_video_drive_never_delivers_does_not_stop_the_run(cfg, monkeypatch):
    film(cfg.root / "big.mov", "1280x720")
    run(cfg)
    film(cfg.root / "small.mp4", "640x360")
    run(cfg)
    slow_drive(monkeypatch, 99)
    with Store(cfg.db_path) as s:
        groups = video_groups(s)
        done = copies.delete_copies(cfg, s, groups)
        assert done.paths == [] and len(done.errors) == 2 and "next time" in done.errors[0]
        assert len(s.all_photos()) == 2 and len(copies.likely(s)) == 1, "offered again"


def test_a_new_copy_of_a_video_is_not_filed(cfg):
    film(cfg.root / "a.mov", "1280x720", when=DATED)
    run(cfg)
    film(cfg.root / "b.mp4", "640x360", when=DATED)
    s = run(cfg)
    assert s.duplicates == 1 and s.errors == [] and len(all_files(cfg)) == 1


def test_a_move_interrupted_before_the_index_knew_is_finished(cfg):
    film(cfg.root / "a.mov")
    run(cfg)
    with Store(cfg.db_path) as s:
        row = s.all_photos()[0]
        new = "2024/2024-05-01_100000.mov"
        s.add_pending({**{k: row[k] for k in ("id", "src_hash", "kind", "w", "h")}, "src": str(cfg.root / row["rel_path"]),
                       "rel_path": new, "taken": "2024-05-01T10:00:00", "converted": 0, "live": None})
    (cfg.root / "2024").mkdir(exist_ok=True)
    (cfg.root / row["rel_path"]).rename(cfg.root / new)
    assert run(cfg).errors == []
    with Store(cfg.db_path) as s:
        (left,) = s.all_photos()
        assert (left["id"], left["rel_path"], left["taken"]) == (row["id"], new, "2024-05-01T10:00:00") and s.pending() == []


def test_files_left_by_the_old_error_at_every_run_are_cleaned_up(cfg):
    shot(cfg.root / "a.jpg")
    run(cfg)
    first = cfg.root / f"{NAME}.jpg"
    for n in (2, 3):
        (cfg.root / f"{NAME}_{n}.jpg").write_bytes(first.read_bytes())
    shot(cfg.root / f"{NAME}_4.jpg", seed=9)  # not in the index, but nobody else's: it stays
    assert run(cfg).duplicates == 2
    assert files(cfg) == [f"{NAME}.jpg", f"{NAME}_4.jpg"]
