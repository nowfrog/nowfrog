"""Google Drive streams the library: a file that could not be downloaded now is not a damaged photo."""
import os
from datetime import datetime
from pathlib import Path

import pytest

from fixtures import fake_embed_texts, make_jpeg, make_video
from test_index_ml import FakeModels

import nfphotos.driveread as dr
from nfphotos.cli import run_process
from nfphotos.config import make_config
from nfphotos.driveread import NotReady, Reader
from nfphotos.export import _write_atomic, export
from nfphotos.index_ml import index_pending
from nfphotos.ingest import ingest
from nfphotos.store import DAMAGED, Store

DT = datetime(2020, 1, 1)


class Drive:
    """Stands for open(): the first `fails` opens of a file in `names` raise, or deliver half of it."""

    def __init__(self, fails=10**6, short=False, names=None):
        self.fails, self.short, self.names, self.opens = fails, short, names, 0

    def __call__(self, path, *a, **kw):
        if self.names is None or Path(path).name in self.names:
            self.opens += 1
            if self.fails > 0:
                self.fails -= 1
                if not self.short:
                    raise OSError(22, "Invalid argument")
                import io
                return io.BytesIO(Path(path).read_bytes()[: os.path.getsize(path) // 2])
        return open(path, *a, **kw)


@pytest.fixture
def cfg(tmp_path: Path):
    c = make_config(tmp_path / "Photos Archive", state_dir=tmp_path / "state")
    c.root.mkdir(parents=True)
    return c


@pytest.fixture
def waits(monkeypatch):
    out = []
    monkeypatch.setattr(dr.time, "sleep", out.append)
    return out


def drive(monkeypatch, **kw):
    d = Drive(**kw)
    monkeypatch.setattr(dr, "_open", d)
    return d


@pytest.mark.parametrize("short", [False, True])
def test_read_retries_errors_and_half_files(tmp_path, monkeypatch, waits, short):
    f = tmp_path / "a.bin"
    f.write_bytes(b"0123456789")
    drive(monkeypatch, fails=2, short=short)
    assert Reader().read(f) == b"0123456789"
    assert len(waits) == 2


def test_read_gives_up_as_not_ready(tmp_path, monkeypatch, waits):
    f = tmp_path / "a.bin"
    f.write_bytes(b"0123456789")
    drive(monkeypatch)
    with pytest.raises(NotReady):
        Reader().read(f)
    with pytest.raises(NotReady):
        Reader().read(tmp_path / "missing.bin")


def test_a_long_outage_stops_waiting_on_every_file(tmp_path, monkeypatch, waits):
    f = tmp_path / "a.bin"
    f.write_bytes(b"0123456789")
    d = drive(monkeypatch)
    r = Reader()
    for _ in range(20):
        with pytest.raises(NotReady):
            r.read(f)
    assert len(waits) == dr.OUTAGE * len(dr.WAITS)
    d.fails = 0
    assert r.read(f)
    d.fails = 1
    assert r.read(f), "Drive is back: it waits again"


def test_photo_drive_did_not_deliver_is_indexed_next_run(cfg, monkeypatch, waits):
    make_jpeg(cfg.root / "a.jpg", DT, gps=(37.85, 15.28))
    ingest(cfg, [], dry_run=False)
    with Store(cfg.db_path) as s:
        d = drive(monkeypatch, short=True)
        assert index_pending(cfg, s, models=FakeModels()) == 0
        assert s.all_photos()[0]["indexed"] == 0
        d.fails = 0
        assert index_pending(cfg, s, models=FakeModels()) == 1
        assert s.place(s.all_photos()[0]["id"])["lat"] == pytest.approx(37.85, abs=1e-3)


def test_video_drive_did_not_deliver_is_indexed_next_run(cfg, monkeypatch, waits):
    import nfphotos.index_ml as ml

    make_video(cfg.root / "v.mp4", "2021-06-01T08:00:00Z")
    ingest(cfg, [], dry_run=False)
    real = ml.video_frame
    with Store(cfg.db_path) as s:
        d = drive(monkeypatch)
        monkeypatch.setattr(ml, "video_frame", lambda p, at=1.0: (_ for _ in ()).throw(ValueError("no frame")))
        assert index_pending(cfg, s, models=FakeModels()) == 0
        assert s.all_photos()[0]["indexed"] == 0
        d.fails = 0
        assert index_pending(cfg, s, models=FakeModels()) == 0
        assert s.all_photos()[0]["indexed"] == DAMAGED, "delivered in full, still no frame"
        s.db.execute("UPDATE photos SET indexed=0")
        monkeypatch.setattr(ml, "video_frame", real)
        assert index_pending(cfg, s, models=FakeModels()) == 1


def test_photos_an_older_version_gave_up_on_are_queued_again(cfg):
    make_jpeg(cfg.root / "a.jpg", DT)
    make_video(cfg.root / "v.mp4", "2021-06-01T08:00:00Z")
    ingest(cfg, [], dry_run=False)
    with Store(cfg.db_path) as s:
        ids = {p["kind"]: p["id"] for p in s.all_photos()}
        s.save_cameras([(ids["photo"], None, None), (ids["video"], "Apple iPhone 13", None)])
        s.save_visual([(ids["photo"], [], False, 0.5, None), (ids["video"], [], False, 0.5, None)])
        s.db.execute("UPDATE photos SET indexed=-1")
        s.db.commit()
        assert index_pending(cfg, s, models=FakeModels()) == 2
        assert {p["indexed"] for p in s.all_photos()} == {1}
        assert s.camera(ids["photo"]) is None, "an empty camera may be a failed read"
        assert s.camera(ids["video"])
        assert s.visual(ids["photo"]) and s.visual(ids["video"]) is None, "its length was never read"


def test_thumbnail_and_camera_wait_for_drive(cfg, monkeypatch, waits):
    make_jpeg(cfg.root / "a.jpg", DT)
    ingest(cfg, [], dry_run=False)
    with Store(cfg.db_path) as s:
        index_pending(cfg, s, models=FakeModels())
        pid = s.all_photos()[0]["id"]
        d = drive(monkeypatch)
        export(cfg, s, embed_texts=fake_embed_texts)
        assert s.thumb(pid) is None and s.camera(pid) is None
        d.fails = 0
        export(cfg, s, embed_texts=fake_embed_texts)
        assert s.thumb(pid) and s.camera(pid) is not None


def test_a_file_read_by_halves_is_never_filed(cfg, monkeypatch, waits):
    make_jpeg(cfg.root / "a.jpg", DT)
    drive(monkeypatch, short=True)
    s = ingest(cfg, [], dry_run=False)
    assert len(s.errors) == 1 and (cfg.root / "a.jpg").exists()


def test_summary_tells_waiting_from_damaged(cfg, monkeypatch, waits):
    make_jpeg(cfg.root / "a.jpg", DT)
    make_jpeg(cfg.root / "b.jpg", datetime(2021, 2, 3), color=(1, 2, 3))
    ingest(cfg, [], dry_run=False)
    (cfg.root / "2021/2021-02-03_000000.jpg").write_bytes(b"not a photo")
    drive(monkeypatch, names={"2020-01-01_000000.jpg"})
    summary, _ = run_process(cfg, [], False, models=FakeModels(), upload=False)
    assert summary.waiting == ["2020/2020-01-01_000000.jpg"]
    assert summary.damaged == ["2021/2021-02-03_000000.jpg"]
    text = summary.text()
    assert "Da riprovare (Drive non le ha scaricate): 1" in text
    assert "Foto rovinate: 1\n  - 2021/2021-02-03_000000.jpg" in text
    assert summary.errors == []


def test_write_atomic_waits_for_a_busy_file(tmp_path, monkeypatch, waits):
    import nfphotos.export as ex

    real, left = os.replace, [2]

    def busy(a, b):
        if left[0]:
            left[0] -= 1
            raise PermissionError(5, "Accesso negato")
        real(a, b)

    monkeypatch.setattr(ex.os, "replace", busy)
    _write_atomic(tmp_path / "x", b"new")
    assert (tmp_path / "x").read_bytes() == b"new"
    left[0] = 10**6
    with pytest.raises(PermissionError):
        _write_atomic(tmp_path / "x", b"newer")
