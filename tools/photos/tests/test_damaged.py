"""Damaged photos: finding the intact copy, the question at the end of a run, deleting."""
import os
from datetime import date, datetime
from pathlib import Path

import pytest
from PIL import Image

from fixtures import make_exif, make_jpeg
from test_index_ml import FakeModels

from nfphotos import damaged, driveread
from nfphotos.cli import _chooser, build_parser, run_process
from nfphotos.config import make_config
from nfphotos.damaged import ALL, COPIES, ask
from nfphotos.store import Store

WHEN = datetime(2017, 8, 9, 21, 31, 54)
WHOLE, CUT = "2017/2017-08-09_213154.jpg", "2017/2017-08-09_213154_2.jpg"
ALONE = "2018/2018-03-22_140101.jpg"


@pytest.fixture
def cfg(tmp_path: Path):
    c = make_config(tmp_path / "Photos Archive", state_dir=tmp_path / "state")
    c.root.mkdir(parents=True)
    return c


def picture(path: Path, when: datetime, seed: int, cut: bool = False) -> None:
    noise = Image.frombytes("RGB", (40, 30), bytes((i * seed) % 251 for i in range(3600))).resize((400, 300))
    noise.save(path, "JPEG", quality=90, exif=make_exif(when).tobytes())
    if cut:
        data = path.read_bytes()
        path.write_bytes(data[: len(data) * 2 // 3])


def run(cfg, choose=None, **kw):
    return run_process(cfg, [], dry_run=False, today=date(2026, 12, 20), models=FakeModels(), upload=False,
                       choose=choose, **kw)[0]


def seed(cfg):
    """A whole photo, its cut copy, and a cut photo with no copy."""
    picture(cfg.root / "a.jpg", WHEN, 7)
    run(cfg)
    picture(cfg.root / "b.jpg", WHEN, 7, cut=True)
    picture(cfg.root / "c.jpg", datetime(2018, 3, 22, 14, 1, 1), 11, cut=True)


def files(cfg):
    return {p for p in (WHOLE, CUT, ALONE) if (cfg.root / p).exists()}


def indexed(cfg):
    with Store(cfg.db_path) as s:
        return {p["rel_path"] for p in s.all_photos()}


def test_the_question_gets_each_damaged_photo_with_its_intact_copy(cfg):
    seed(cfg)
    seen = []
    s = run(cfg, choose=lambda copies: seen.append(copies))
    assert seen == [{CUT: WHOLE, ALONE: None}]
    assert files(cfg) == {WHOLE, CUT, ALONE}, "no answer keeps them"
    assert s.damaged == [CUT, ALONE] and s.deleted == []


def test_copies_deletes_only_those_with_an_intact_copy(cfg):
    seed(cfg)
    s = run(cfg, choose=lambda copies: COPIES)
    assert s.deleted == [CUT] and s.damaged == [ALONE]
    assert files(cfg) == indexed(cfg) == {WHOLE, ALONE}
    assert CUT not in (cfg.export_dir / "manifest.json").read_text(encoding="utf-8")
    assert "Foto rovinate eliminate (nel cestino di Drive): 1" in s.text()


def test_all_deletes_every_damaged_photo(cfg):
    seed(cfg)
    s = run(cfg, choose=lambda copies: ALL)
    assert s.deleted == [CUT, ALONE] and s.damaged == []
    assert files(cfg) == indexed(cfg) == {WHOLE}


def test_another_picture_taken_in_the_same_second_is_no_copy(cfg):
    picture(cfg.root / "a.jpg", WHEN, 7)
    run(cfg)
    picture(cfg.root / "b.jpg", WHEN, 13, cut=True)
    s = run(cfg, choose=lambda copies: COPIES)
    assert s.deleted == [] and files(cfg) == {WHOLE, CUT}


def test_a_file_that_opens_again_is_never_deleted(cfg):
    seed(cfg)
    run(cfg)
    picture(cfg.root / ALONE, datetime(2018, 3, 22, 14, 1, 1), 11)  # replaced with the whole one
    s = run(cfg, choose=lambda copies: ALL)
    assert s.deleted == [CUT] and files(cfg) == {WHOLE, ALONE}


def test_a_file_drive_does_not_deliver_is_never_deleted(cfg, monkeypatch):
    seed(cfg)
    run(cfg)
    monkeypatch.setattr(driveread, "WAITS", ())

    def away(path, *a):
        if os.path.basename(path) == os.path.basename(ALONE):
            raise OSError(22, "Invalid argument")
        return open(path, *a)

    with Store(cfg.db_path) as store:
        monkeypatch.setattr(driveread, "_open", away)
        done = damaged.delete_damaged(cfg, store, ALL)
    assert done.paths == [CUT] and len(done.errors) == 1
    assert files(cfg) == indexed(cfg) == {WHOLE, ALONE}


def test_nothing_is_asked_without_damaged_photos(cfg):
    make_jpeg(cfg.root / "a.jpg", WHEN)
    run(cfg, choose=lambda copies: pytest.fail("asked"))


@pytest.mark.parametrize("typed,which", [("1", COPIES), ("2", ALL), ("", None), ("sì", None)])
def test_answers(typed, which, capsys):
    assert ask({CUT: WHOLE, ALONE: None}, read=lambda _: typed) == which
    out = capsys.readouterr().out
    assert "Foto rovinate: 2" in out and ALONE in out


def test_one_is_not_offered_when_nothing_has_a_copy(capsys):
    assert ask({ALONE: None}, read=lambda _: "1") is None
    assert "1 =" not in capsys.readouterr().out


def test_no_question_without_a_keyboard_but_the_flag_works(monkeypatch):
    class Pipe:
        def isatty(self):
            return False

    monkeypatch.setattr("sys.stdin", Pipe())
    assert _chooser(build_parser().parse_args(["process"])) is None
    assert _chooser(build_parser().parse_args(["process", "--delete-damaged", "copies"]))({}) == COPIES


def test_a_copy_cut_after_a_few_bytes_still_finds_the_whole_one(cfg):
    picture(cfg.root / "a.jpg", WHEN, 7)
    run(cfg)
    picture(cfg.root / "b.jpg", WHEN, 7)
    data = (cfg.root / "b.jpg").read_bytes()
    (cfg.root / "b.jpg").write_bytes(data[:2500])  # nothing of the picture to look at
    assert run(cfg, choose=lambda copies: COPIES).deleted == [CUT]
