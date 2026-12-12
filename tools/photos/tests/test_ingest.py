import shutil
from datetime import datetime
from pathlib import Path

import pytest

from fixtures import make_heic, make_jpeg, make_png, make_video

import nfphotos.ingest as ingest_mod
from nfphotos.config import make_config
from nfphotos.ingest import ingest
from nfphotos.store import Store

DT = datetime(2019, 8, 14, 18, 32, 5)
NAME = "2019/2019-08-14_183205.jpg"


@pytest.fixture
def cfg(tmp_path: Path):
    c = make_config(tmp_path / "Photos Archive (12-12-26)", state_dir=tmp_path / "state")
    c.root.mkdir(parents=True)
    return c


def tree(root: Path) -> set[str]:
    return {p.relative_to(root).as_posix() for p in root.rglob("*") if p.is_file()}


def rows(cfg):
    with Store(cfg.db_path) as s:
        return s.all_photos()


def test_heic_is_converted_filed_in_year_and_deleted(cfg):
    make_heic(cfg.root / "IMG_0001.HEIC", DT)
    s = ingest(cfg, [], dry_run=False)
    assert (s.processed, s.converted, s.errors) == (1, 1, [])
    assert tree(cfg.root) == {NAME}
    r = rows(cfg)
    assert len(r) == 1 and r[0]["rel_path"] == NAME
    assert r[0]["kind"] == "photo" and r[0]["taken"] == "2019-08-14T18:32:05"
    assert (r[0]["w"], r[0]["h"]) == (64, 48)


def test_same_file_dropped_again_is_deleted(cfg, tmp_path):
    src = make_jpeg(tmp_path / "IMG_5.JPG", DT)
    shutil.copy(src, cfg.root / "IMG_5.JPG")
    ingest(cfg, [], dry_run=False)
    shutil.copy(src, cfg.root / "IMG_5 copia.JPG")
    s = ingest(cfg, [], dry_run=False)
    assert (s.processed, s.duplicates) == (0, 1)
    assert tree(cfg.root) == {NAME}
    assert len(rows(cfg)) == 1


def test_heic_dropped_again_after_conversion_is_deleted(cfg, tmp_path):
    src = make_heic(tmp_path / "IMG_6.HEIC", DT)
    shutil.copy(src, cfg.root / "IMG_6.HEIC")
    ingest(cfg, [], dry_run=False)
    shutil.copy(src, cfg.root / "IMG_6.HEIC")
    s = ingest(cfg, [], dry_run=False)
    assert s.duplicates == 1 and tree(cfg.root) == {NAME}


def test_final_jpeg_dropped_back_is_deleted(cfg):
    make_heic(cfg.root / "IMG_7.HEIC", DT)
    ingest(cfg, [], dry_run=False)
    shutil.copy(cfg.root / NAME, cfg.root / "copy.jpg")
    s = ingest(cfg, [], dry_run=False)
    assert s.duplicates == 1 and len(rows(cfg)) == 1 and tree(cfg.root) == {NAME}


def test_known_hash_with_missing_library_file_is_never_deleted(cfg, tmp_path):
    src = make_jpeg(tmp_path / "a.jpg", DT)
    shutil.copy(src, cfg.root / "a.jpg")
    ingest(cfg, [], dry_run=False)
    (cfg.root / NAME).unlink()  # library file lost
    shutil.copy(src, cfg.root / "a.jpg")
    s = ingest(cfg, [], dry_run=False)
    assert (s.processed, s.duplicates) == (1, 0)
    assert tree(cfg.root) == {NAME}
    assert len(rows(cfg)) == 1


def test_same_file_twice_in_one_batch(cfg, tmp_path):
    src = make_jpeg(tmp_path / "a.jpg", DT)
    shutil.copy(src, cfg.root / "a.jpg")
    shutil.copy(src, cfg.root / "b.jpg")
    s = ingest(cfg, [], dry_run=False)
    assert (s.processed, s.duplicates) == (1, 1)
    assert tree(cfg.root) == {NAME}


def test_no_date_goes_to_senza_data_with_original_name(cfg):
    make_png(cfg.root / "Screenshot 1.png")
    s = ingest(cfg, [], dry_run=False)
    assert s.no_date == 1 and s.processed == 0
    assert tree(cfg.root) == {"Senza data/Screenshot 1.png"}
    r = rows(cfg)
    assert r[0]["rel_path"] == "Senza data/Screenshot 1.png" and r[0]["taken"] is None
    again = ingest(cfg, [], dry_run=False)
    assert (again.processed, again.no_date, again.duplicates) == (0, 0, 0)


def test_live_mov_deleted_long_mov_kept_as_video(cfg):
    make_heic(cfg.root / "IMG_1.HEIC", DT)
    make_video(cfg.root / "IMG_1.MOV", "2019-08-14T16:32:05Z", duration=2.8)
    make_heic(cfg.root / "IMG_2.HEIC", datetime(2019, 8, 14, 18, 40, 0))
    make_video(cfg.root / "IMG_2.MOV", "2019-08-14T16:41:00Z", duration=12)
    s = ingest(cfg, [], dry_run=False)
    assert s.live == 1 and s.processed == 3 and s.errors == []
    assert tree(cfg.root) == {NAME, "2019/2019-08-14_184000.jpg", "2019/2019-08-14_184100.mov"}
    kinds = {r["rel_path"]: r["kind"] for r in rows(cfg)}
    assert kinds["2019/2019-08-14_184100.mov"] == "video"


def test_live_mov_kept_when_still_fails(cfg):
    (cfg.root / "IMG_3.HEIC").write_bytes(b"broken")
    make_video(cfg.root / "IMG_3.MOV", "2019-08-14T16:32:05Z", duration=2.0)
    s = ingest(cfg, [], dry_run=False)
    assert len(s.errors) == 1
    assert tree(cfg.root) == {"IMG_3.HEIC", "IMG_3.MOV"}


def test_clash_gets_suffix(cfg):
    make_jpeg(cfg.root / "a.jpg", DT, color=(1, 2, 3))
    make_jpeg(cfg.root / "b.jpg", DT, color=(200, 200, 3))
    ingest(cfg, [], dry_run=False)
    assert tree(cfg.root) == {NAME, "2019/2019-08-14_183205_2.jpg"}


def test_already_final_name_kept(cfg):
    make_jpeg(cfg.root / "2019-08-14_183205_4.jpg", DT)
    ingest(cfg, [], dry_run=False)
    assert tree(cfg.root) == {"2019/2019-08-14_183205_4.jpg"}


def test_dry_run_changes_nothing_and_reports_same(cfg):
    make_heic(cfg.root / "IMG_1.HEIC", DT)
    make_video(cfg.root / "IMG_1.MOV", "2019-08-14T16:32:05Z", duration=2.8)
    make_png(cfg.root / "x.png")
    make_jpeg(cfg.root / "a.jpg", datetime(2010, 1, 2, 3, 4, 5))
    shutil.copy(cfg.root / "a.jpg", cfg.root / "a copy.jpg")
    before = tree(cfg.root)
    dry = ingest(cfg, [], dry_run=True)
    assert tree(cfg.root) == before
    assert not cfg.db_path.exists()
    real = ingest(cfg, [], dry_run=False)
    for f in ("processed", "converted", "duplicates", "no_date", "live"):
        assert getattr(dry, f) == getattr(real, f), f
    assert dry.renames == real.renames
    assert ("IMG_1.HEIC", NAME) in dry.renames


def test_crash_after_convert_before_move_then_rerun(cfg, monkeypatch):
    make_heic(cfg.root / "IMG_8.HEIC", DT)

    def boom(*a, **k):
        raise KeyboardInterrupt("PC went to sleep")

    monkeypatch.setattr(ingest_mod, "_move", boom)
    with pytest.raises(KeyboardInterrupt):
        ingest(cfg, [], dry_run=False)
    assert any(".nfphotos-tmp" in n for n in tree(cfg.root))
    monkeypatch.undo()
    s = ingest(cfg, [], dry_run=False)
    assert s.processed == 1
    assert tree(cfg.root) == {NAME}


def test_crash_after_move_before_db_then_rerun(cfg, monkeypatch):
    make_heic(cfg.root / "IMG_9.HEIC", DT)
    make_video(cfg.root / "IMG_9.MOV", "2019-08-14T16:32:05Z", duration=2.0)

    def boom(*a, **k):
        raise KeyboardInterrupt("PC went to sleep")

    monkeypatch.setattr(Store, "add_photo", boom)
    with pytest.raises(KeyboardInterrupt):
        ingest(cfg, [], dry_run=False)
    assert (cfg.root / NAME).exists() and (cfg.root / "IMG_9.HEIC").exists()
    monkeypatch.undo()
    ingest(cfg, [], dry_run=False)
    assert tree(cfg.root) == {NAME}
    assert len(rows(cfg)) == 1


def test_subfolders_are_not_scanned(cfg):
    (cfg.root / "2018").mkdir()
    make_jpeg(cfg.root / "2018" / "IMG_old.jpg", datetime(2018, 1, 1), color=(5, 5, 5))
    (cfg.root / "Altro").mkdir()
    make_jpeg(cfg.root / "Altro" / "keep.jpg", DT, color=(9, 9, 9))
    (cfg.root / ".nowfrog-photos").write_text("marker")
    (cfg.root / "Elabora foto.cmd").write_text("@echo off")
    s = ingest(cfg, [], dry_run=False)
    assert s.processed == 0
    assert tree(cfg.root) == {"2018/IMG_old.jpg", "Altro/keep.jpg", ".nowfrog-photos", "Elabora foto.cmd"}


def test_dropped_paths_are_moved_into_library(cfg, tmp_path):
    make_jpeg(cfg.root / "loose.jpg", DT)
    outside = tmp_path / "drop"
    (outside / "sub").mkdir(parents=True)
    make_jpeg(outside / "sub" / "d.jpg", datetime(2021, 5, 6, 7, 8, 9), color=(1, 100, 1))
    make_png(outside / "n.png")
    s = ingest(cfg, [outside], dry_run=False)
    assert (s.processed, s.no_date) == (1, 1)
    assert tree(cfg.root) == {"loose.jpg", "2021/2021-05-06_070809.jpg", "Senza data/n.png"}
    assert not (outside / "sub" / "d.jpg").exists()
