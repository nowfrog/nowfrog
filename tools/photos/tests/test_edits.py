import io
import json
import shutil
import subprocess
from datetime import datetime
from pathlib import Path

import numpy as np
import pytest
from PIL import Image

from fixtures import make_jpeg, make_png, make_video
from test_index_ml import FakeModels

import nfphotos.edits as edits_mod
from nfphotos.cli import run_process
from nfphotos.config import make_config
from nfphotos.convert import read_gps
from nfphotos.dates import ffmpeg_exe, image_date, probe, video_date, video_duration
from nfphotos.edits import apply_edits, edits_dir, originals_dir, parse_edit
from nfphotos.exifedit import orientation_of, scan_data
from nfphotos.index_ml import video_gps
from nfphotos.ingest import ingest, sha256
from nfphotos.store import Store

DT = datetime(2019, 8, 14, 18, 32, 5)


@pytest.fixture
def cfg(tmp_path: Path):
    c = make_config(tmp_path / "Photos Archive", state_dir=tmp_path / "state")
    c.root.mkdir(parents=True)
    return c


def file_one(cfg, maker, name, *args, **kw) -> dict:
    maker(cfg.root / name, *args, **kw)
    s = ingest(cfg, [], dry_run=False)
    assert not s.errors, s.errors
    with Store(cfg.db_path) as st:
        return [r for r in st.all_photos() if r["rel_path"].endswith(Path(s.renames[-1][1]).name)][0]


def write_edit(cfg, pid, meta, **fields) -> Path:
    d = edits_dir(cfg)
    d.mkdir(parents=True, exist_ok=True)
    body = {"v": 1, "id": pid, "path": fields.pop("path", "x"), "updated": fields.pop("updated", f"2026-12-13T10:00:0{meta}Z"),
            "metaVersion": meta, "date": None, "location": None, "rotate": 0, "render": None,
            "recipe": {"exposure": 0.2}, "videoTrim": None, "originalDate": None, "originalLocation": None}
    body.update(fields)
    p = d / f"{pid}.json"
    p.write_text(json.dumps(body), encoding="utf-8")
    return p


def run(cfg, **kw):
    logs, said = [], []
    with Store(cfg.db_path) as st:
        res = apply_edits(cfg, st, log=logs.append, say=said.append, **kw)
    res.logs, res.said = logs, said
    return res


def photo(cfg, pid) -> dict:
    with Store(cfg.db_path) as st:
        return st.photo(pid)


def edit_row(cfg, pid):
    with Store(cfg.db_path) as st:
        return st.edit_row(pid)


def year_files(cfg, d):
    p = cfg.root / d
    return sorted(x.name for x in p.iterdir()) if p.is_dir() else []


# ---- date ----------------------------------------------------------------------------------------------

def test_date_change_rewrites_exif_renames_and_keeps_the_id(cfg):
    r = file_one(cfg, make_jpeg, "a.jpg", DT, gps=(37.85, 15.28))
    pid = r["id"]
    original = (cfg.root / r["rel_path"]).read_bytes()
    with Store(cfg.db_path) as st:  # rows keyed by id (faces, embeddings) must stay attached
        st.db.execute("INSERT INTO faces(photo_id, x, y, w, h, vec, cluster) VALUES(?,0.1,0.1,0.2,0.2,x'00',7)", (pid,))
        st.db.execute("INSERT INTO embeddings(id, vec) VALUES(?, x'0000')", (pid,))
        st.db.commit()
    write_edit(cfg, pid, 1, date="2021-05-06T07:08:09", originalDate="2019-08-14T18:32:05")
    res = run(cfg)
    assert res.errors == [] and res.changed == 1
    assert res.renames == [("2019/2019-08-14_183205.jpg", "2021/2021-05-06_070809.jpg")]
    new = cfg.root / "2021" / "2021-05-06_070809.jpg"
    assert new.is_file() and year_files(cfg, "2019") == []
    assert image_date(new) == datetime(2021, 5, 6, 7, 8, 9)
    assert scan_data(new.read_bytes()) == scan_data(original), "pixels never re-encoded"
    p = photo(cfg, pid)
    assert p["id"] == pid and p["rel_path"] == "2021/2021-05-06_070809.jpg" and p["taken"] == "2021-05-06T07:08:09"
    with Store(cfg.db_path) as st:
        assert len(st.all_faces()) == 1 and st.all_faces()[0]["photo_id"] == pid
        assert st.embedding(pid) is not None
        assert st.edit_row(pid)["applied_meta"] == 1
    # the untouched original is kept, byte for byte
    assert (originals_dir(cfg) / f"{pid}.jpg").read_bytes() == original
    # nothing more to do on the next run
    again = run(cfg)
    assert again.changed == 0 and again.renames == []


def test_date_clash_gets_a_suffix_like_ingest(cfg):
    make_jpeg(cfg.root / "x.jpg", datetime(2021, 5, 6, 7, 8, 9), color=(1, 2, 3))
    ingest(cfg, [], dry_run=False)
    r = file_one(cfg, make_jpeg, "a.jpg", DT)
    write_edit(cfg, r["id"], 1, date="2021-05-06T07:08:09")
    assert run(cfg).errors == []
    assert year_files(cfg, "2021") == ["2021-05-06_070809.jpg", "2021-05-06_070809_2.jpg"]


def test_undated_photo_gets_a_date_and_back(cfg):
    r = file_one(cfg, make_png, "scan.png")
    assert r["rel_path"] == "Senza data/scan.png" and r["taken"] is None
    original = (cfg.root / r["rel_path"]).read_bytes()
    write_edit(cfg, r["id"], 1, date="1999-12-31T23:59:58")
    assert run(cfg).errors == []
    assert photo(cfg, r["id"])["rel_path"] == "1999/1999-12-31_235958.png"
    assert image_date(cfg.root / "1999" / "1999-12-31_235958.png") == datetime(1999, 12, 31, 23, 59, 58)
    write_edit(cfg, r["id"], 2, date=None, originalDate=None)  # revert in the app: date back to none
    assert run(cfg).errors == []
    p = photo(cfg, r["id"])
    assert p["rel_path"] == "Senza data/scan.png" and p["taken"] is None
    assert (cfg.root / p["rel_path"]).read_bytes() == original
    assert year_files(cfg, "1999") == [] and not any(originals_dir(cfg).iterdir())


# ---- location ------------------------------------------------------------------------------------------

def test_location_set_then_restored(cfg):
    r = file_one(cfg, make_jpeg, "a.jpg", DT, gps=(37.85, 15.28))
    pid = r["id"]
    with Store(cfg.db_path) as st:
        st.save_index(pid, np.ones(512), "", (37.85, 15.28), "Taormina, IT")
    write_edit(cfg, pid, 1, location={"lat": 45.4642, "lon": 9.19})
    assert run(cfg).errors == []
    path = cfg.root / photo(cfg, pid)["rel_path"]
    assert photo(cfg, pid)["rel_path"] == r["rel_path"], "a new place keeps the name"
    lat, lon = read_gps(path)
    assert abs(lat - 45.4642) < 1e-5 and abs(lon - 9.19) < 1e-5
    with Store(cfg.db_path) as st:
        assert st.place(pid)["place"] is None  # named at the next index
        from nfphotos.index_ml import name_places

        assert name_places(st, FakeModels()) == 1
        assert st.place(pid)["place"] == "P45.5,9.2"
    write_edit(cfg, pid, 2, location=None, originalLocation={"lat": 37.85, "lon": 15.28})
    assert run(cfg).errors == []
    lat, lon = read_gps(path)
    assert abs(lat - 37.85) < 1e-4 and abs(lon - 15.28) < 1e-4
    assert sha256(path)[:16] == pid, "the revert is the original, byte for byte"


def test_location_added_then_removed_when_the_original_had_none(cfg):
    r = file_one(cfg, make_jpeg, "a.jpg", DT)
    write_edit(cfg, r["id"], 1, location={"lat": -33.86, "lon": 151.2})
    assert run(cfg).errors == []
    path = cfg.root / r["rel_path"]
    assert read_gps(path) is not None
    with Store(cfg.db_path) as st:
        assert st.place(r["id"]) is not None
    write_edit(cfg, r["id"], 2, location=None, originalLocation=None)
    assert run(cfg).errors == []
    assert read_gps(path) is None
    with Store(cfg.db_path) as st:
        assert st.place(r["id"]) is None


# ---- rotation ------------------------------------------------------------------------------------------

@pytest.mark.parametrize("orig, rotate, want", [(None, 90, 6), (1, 270, 8), (6, 90, 3), (6, 270, 1), (2, 90, 7)])
def test_rotation_is_an_orientation_tag_and_lossless(cfg, orig, rotate, want):
    r = file_one(cfg, make_jpeg, "a.jpg", DT, orientation=orig, size=(80, 40))
    path = cfg.root / r["rel_path"]
    before = path.read_bytes()
    with Store(cfg.db_path) as st:
        st.db.execute("UPDATE photos SET indexed=1 WHERE id=?", (r["id"],))
        st.db.execute("INSERT INTO thumbs(id, pack, off, len) VALUES(?, 'p0001.bin', 0, 10)", (r["id"],))
        st.db.commit()
    write_edit(cfg, r["id"], 1, rotate=rotate)
    assert run(cfg).errors == []
    after = path.read_bytes()
    assert orientation_of(after) == want
    assert scan_data(after) == scan_data(before), "image data byte-identical"
    p = photo(cfg, r["id"])
    assert (p["w"], p["h"]) == ((40, 80) if want in (5, 6, 7, 8) else (80, 40))
    assert p["indexed"] == 0, "the thumbnail and index are made again"
    with Store(cfg.db_path) as st:
        assert st.thumb(r["id"]) is None


def test_rotation_is_ignored_when_there_is_a_render(cfg):
    r = file_one(cfg, make_jpeg, "a.jpg", DT)
    edits_dir(cfg).mkdir(parents=True)
    make_jpeg(edits_dir(cfg) / f"{r['id']}.jpg", color=(0, 0, 250))
    write_edit(cfg, r["id"], 1, rotate=90, render=f"{r['id']}.jpg")
    assert run(cfg).errors == []
    assert sha256(cfg.root / r["rel_path"])[:16] == r["id"], "the file is not touched"


# ---- revert --------------------------------------------------------------------------------------------

def test_json_gone_restores_the_original_and_cleans_up(cfg):
    r = file_one(cfg, make_jpeg, "a.jpg", DT, gps=(37.85, 15.28))
    pid = r["id"]
    original = (cfg.root / r["rel_path"]).read_bytes()
    j = write_edit(cfg, pid, 3, date="2022-01-02T03:04:05", location={"lat": 1.5, "lon": 2.5}, rotate=180)
    assert run(cfg).errors == []
    assert photo(cfg, pid)["rel_path"] == "2022/2022-01-02_030405.jpg"
    j.unlink()  # Revert in the app trashes the json
    res = run(cfg)
    assert res.errors == [] and res.changed == 1
    p = photo(cfg, pid)
    assert p["rel_path"] == r["rel_path"] and p["taken"] == r["taken"]
    assert (cfg.root / p["rel_path"]).read_bytes() == original
    assert year_files(cfg, "2022") == [] and not any(originals_dir(cfg).iterdir())
    assert edit_row(cfg, pid) is None
    assert p["indexed"] == 0, "rotated thumbnail made again from the original"


def test_no_edits_folder_means_no_revert(cfg):
    r = file_one(cfg, make_jpeg, "a.jpg", DT)
    write_edit(cfg, r["id"], 1, date="2022-01-02T03:04:05")
    run(cfg)
    shutil.rmtree(edits_dir(cfg))
    res = run(cfg)
    assert res.changed == 0 and photo(cfg, r["id"])["rel_path"] == "2022/2022-01-02_030405.jpg"
    assert any("not found" in s for s in res.said)


# ---- malformed -----------------------------------------------------------------------------------------

def test_malformed_json_is_logged_and_skipped_without_reverting(cfg):
    a = file_one(cfg, make_jpeg, "a.jpg", DT)
    b = file_one(cfg, make_jpeg, "b.jpg", datetime(2020, 1, 1, 10, 0, 0), color=(1, 2, 3))
    write_edit(cfg, a["id"], 1, date="2022-01-02T03:04:05")
    run(cfg)
    (edits_dir(cfg) / f"{a['id']}.json").write_text("{ half written", encoding="utf-8")
    write_edit(cfg, "0123456789abcdef", 1, id="ffffffffffffffff")  # id does not match the name
    write_edit(cfg, b["id"], 1, rotate=45)
    res = run(cfg)
    assert res.errors == [] and res.changed == 0
    assert len(res.logs) == 3 and all(l.startswith("edit ignored: ") for l in res.logs)
    assert photo(cfg, a["id"])["rel_path"] == "2022/2022-01-02_030405.jpg", "an unreadable json is not a revert"
    assert sha256(cfg.root / b["rel_path"])[:16] == b["id"]


def test_errors_log_gets_the_line(cfg):
    file_one(cfg, make_jpeg, "a.jpg", DT)
    edits_dir(cfg).mkdir(parents=True)
    (edits_dir(cfg) / "0123456789abcdef.json").write_text("[]", encoding="utf-8")
    with Store(cfg.db_path) as st:
        apply_edits(cfg, st, say=lambda m: None)
    assert "edit ignored: 0123456789abcdef.json" in (cfg.state_dir / "errori.log").read_text(encoding="utf-8")


@pytest.mark.parametrize("bad", [{"v": 2}, {"metaVersion": -1}, {"metaVersion": "1"}, {"date": "ieri"},
                                 {"date": "1900-01-01T00:00:00"}, {"location": {"lat": 91, "lon": 0}},
                                 {"location": {"lat": "x", "lon": 1}}, {"rotate": 45}, {"render": "../x.jpg"}])
def test_parse_edit_refuses(tmp_path: Path, bad):
    pid = "0123456789abcdef"
    body = {"v": 1, "id": pid, "metaVersion": 1, "date": None, "location": None, "rotate": 0, "render": None}
    body.update(bad)
    p = tmp_path / f"{pid}.json"
    p.write_text(json.dumps(body), encoding="utf-8")
    with pytest.raises(ValueError):
        parse_edit(p)


# ---- identity ------------------------------------------------------------------------------------------

def test_the_same_photo_dropped_again_is_still_a_duplicate(cfg):
    r = file_one(cfg, make_jpeg, "a.jpg", DT)
    original = (cfg.root / r["rel_path"]).read_bytes()
    write_edit(cfg, r["id"], 1, date="2022-01-02T03:04:05")
    run(cfg)
    edited = (cfg.root / "2022" / "2022-01-02_030405.jpg").read_bytes()
    (cfg.root / "again.jpg").write_bytes(original)
    (cfg.root / "edited-copy.jpg").write_bytes(edited)
    s = ingest(cfg, [], dry_run=False)
    assert s.duplicates == 2 and s.processed == 0 and s.errors == []
    with Store(cfg.db_path) as st:
        assert [p["id"] for p in st.all_photos()] == [r["id"]]
    assert photo(cfg, r["id"])["rel_path"] == "2022/2022-01-02_030405.jpg"


def test_interrupted_replacement_is_finished_by_the_next_run(cfg, monkeypatch):
    r = file_one(cfg, make_jpeg, "a.jpg", DT)
    write_edit(cfg, r["id"], 1, date="2022-01-02T03:04:05")
    real = edits_mod.media_size
    monkeypatch.setattr(edits_mod, "media_size", lambda p: (_ for _ in ()).throw(OSError("power cut")))
    res = run(cfg)
    assert len(res.errors) == 1
    assert (cfg.root / "2022" / "2022-01-02_030405.jpg").is_file() and (cfg.root / r["rel_path"]).is_file()
    monkeypatch.setattr(edits_mod, "media_size", real)
    res = run(cfg)
    assert res.errors == []
    assert year_files(cfg, "2019") == [] and year_files(cfg, "2022") == ["2022-01-02_030405.jpg"]
    p = photo(cfg, r["id"])
    assert p["rel_path"] == "2022/2022-01-02_030405.jpg" and p["taken"] == "2022-01-02T03:04:05"


# ---- delete --------------------------------------------------------------------------------------------

def test_deleted_photo_takes_its_edit_state_with_it(cfg):
    from nfphotos.prune import prune_missing

    r = file_one(cfg, make_jpeg, "a.jpg", DT)
    write_edit(cfg, r["id"], 1, date="2022-01-02T03:04:05")
    run(cfg)
    (cfg.root / "2022" / "2022-01-02_030405.jpg").unlink()  # deleted in the app (Drive trash)
    (edits_dir(cfg) / f"{r['id']}.json").unlink()
    with Store(cfg.db_path) as st:
        assert prune_missing(cfg, st).removed == 1
    run(cfg)
    assert edit_row(cfg, r["id"]) and any(originals_dir(cfg).iterdir()), "kept while the photo can be restored"
    with Store(cfg.db_path) as st:
        st.drop_gone(r["id"])  # 30 days later
    res = run(cfg)
    assert res.errors == [] and res.changed == 0
    assert edit_row(cfg, r["id"]) is None and not any(originals_dir(cfg).iterdir())


def test_orphan_json_of_an_unknown_photo_is_ignored(cfg):
    file_one(cfg, make_jpeg, "a.jpg", DT)
    write_edit(cfg, "0123456789abcdef", 1, date="2022-01-02T03:04:05")
    res = run(cfg)
    assert res.errors == [] and res.changed == 0 and res.logs == []


# ---- videos --------------------------------------------------------------------------------------------

def _video_md5(path: Path) -> str:
    r = subprocess.run([ffmpeg_exe(), "-v", "error", "-i", str(path), "-map", "0:v", "-c", "copy", "-f", "md5", "-"],
                       capture_output=True, check=True)
    return r.stdout.decode().strip()


def test_video_date_location_rotation_without_reencoding(cfg):
    r = file_one(cfg, make_video, "clip.mp4", "2021-06-01T08:00:00Z", duration=2.0, size=(96, 64))
    assert r["rel_path"] == "2021/2021-06-01_100000.mp4"
    path = cfg.root / r["rel_path"]
    md5 = _video_md5(path)
    write_edit(cfg, r["id"], 1, date="2018-03-04T05:06:07", location={"lat": 37.85, "lon": 15.28}, rotate=90)
    res = run(cfg)
    assert res.errors == [], res.errors
    new = cfg.root / "2018" / "2018-03-04_050607.mp4"
    assert new.is_file() and not path.exists()
    info = probe(new)
    assert video_date(new, info) == datetime(2018, 3, 4, 5, 6, 7)
    lat, lon = video_gps(info)
    assert abs(lat - 37.85) < 1e-3 and abs(lon - 15.28) < 1e-3
    assert abs(video_duration(new, info) - 2.0) < 0.2
    assert _video_md5(new) == md5, "video stream copied, not re-encoded"
    p = photo(cfg, r["id"])
    assert (p["w"], p["h"]) == (64, 96) and p["taken"] == "2018-03-04T05:06:07"
    (edits_dir(cfg) / f"{r['id']}.json").unlink()
    assert run(cfg).errors == []
    assert sha256(path)[:16] == r["id"] and not new.exists()


def test_unsupported_format_is_an_error_and_the_file_is_untouched(cfg):
    from PIL import Image as I

    I.new("RGB", (20, 10), (5, 5, 5)).save(cfg.root / "old.gif")
    ingest(cfg, [], dry_run=False)
    with Store(cfg.db_path) as st:
        r = st.all_photos()[0]
    write_edit(cfg, r["id"], 1, date="2022-01-02T03:04:05")
    res = run(cfg)
    assert len(res.errors) == 1 and ".gif" in res.errors[0]
    assert sha256(cfg.root / r["rel_path"])[:16] == r["id"]


# ---- through process: manifest and thumbnail -----------------------------------------------------------

def _thumb_rgb(cfg, entry) -> tuple:
    data = (cfg.export_dir / "packs" / entry["pack"]).read_bytes()[entry["off"]:entry["off"] + entry["len"]]
    im = Image.open(io.BytesIO(data)).convert("RGB")
    return im.getpixel((im.width // 2, im.height // 2))


def _manifest(cfg) -> dict:
    return json.loads((cfg.export_dir / "manifest.json").read_text(encoding="utf-8"))


def test_manifest_edit_field_and_thumbnail_from_the_render(cfg):
    make_jpeg(cfg.root / "a.jpg", DT, color=(200, 30, 30), size=(80, 60))
    make_jpeg(cfg.root / "b.jpg", datetime(2020, 1, 1), color=(30, 200, 30), size=(80, 60))
    models = FakeModels()
    run_process(cfg, [], dry_run=False, models=models, upload=False)
    m = _manifest(cfg)
    assert all("edit" not in p for p in m["photos"])
    a = next(p for p in m["photos"] if p["path"].startswith("2019"))
    pid = a["id"]
    assert _thumb_rgb(cfg, a)[0] > 150

    d = edits_dir(cfg)
    d.mkdir(parents=True)
    make_jpeg(d / f"{pid}.jpg", color=(20, 20, 220), size=(60, 60))  # the app's render: blue, cropped square
    write_edit(cfg, pid, 0, render=f"{pid}.jpg")
    summary, _ = run_process(cfg, [], dry_run=False, models=models, upload=False)
    assert summary.edited == 1 and summary.errors == []
    m = _manifest(cfg)
    a = next(p for p in m["photos"] if p["id"] == pid)
    assert a["edit"] == {"metaVersion": 0, "render": f"{pid}.jpg"}
    assert a["path"] == "2019/2019-08-14_183205.jpg"
    assert _thumb_rgb(cfg, a)[2] > 150, "thumbnail made from the render"
    assert (60, 60) in models.embedded, "index made from the render's pixels"
    assert "edit" not in next(p for p in m["photos"] if p["id"] != pid)

    write_edit(cfg, pid, 1, date="2023-03-03T03:03:03", render=f"{pid}.jpg")
    run_process(cfg, [], dry_run=False, models=models, upload=False)
    a = next(p for p in _manifest(cfg)["photos"] if p["id"] == pid)
    assert a["edit"] == {"metaVersion": 1, "render": f"{pid}.jpg"}
    assert a["path"] == "2023/2023-03-03_030303.jpg" and a["taken"] == "2023-03-03T03:03:03"

    (d / f"{pid}.json").unlink()
    (d / f"{pid}.jpg").unlink()
    summary, _ = run_process(cfg, [], dry_run=False, models=models, upload=False)
    assert summary.edited == 1 and "Edits applied: 1" in summary.text()
    a = next(p for p in _manifest(cfg)["photos"] if p["id"] == pid)
    assert "edit" not in a and a["path"] == "2019/2019-08-14_183205.jpg"
    assert _thumb_rgb(cfg, a)[0] > 150, "thumbnail made again from the original"


def test_dry_run_counts_and_changes_nothing(cfg):
    r = file_one(cfg, make_jpeg, "a.jpg", DT)
    write_edit(cfg, r["id"], 1, date="2022-01-02T03:04:05")
    summary, _ = run_process(cfg, [], dry_run=True, publish=False)
    assert summary.edited == 1
    assert sha256(cfg.root / r["rel_path"])[:16] == r["id"]
    assert not originals_dir(cfg).exists()
    with Store(cfg.db_path) as st:
        assert st.edit_rows() == {}


def test_no_edits_no_writes(cfg):
    file_one(cfg, make_jpeg, "a.jpg", DT)
    summary, _ = run_process(cfg, [], dry_run=False, publish=False)
    assert summary.edited == 0 and "Edits applied: 0" in summary.text()
    assert not (cfg.root / ".nowfrog").exists()


def test_nowfrog_folder_is_never_a_source(cfg):
    """Renders, untouched originals and the state backup under .nowfrog/ are never filed, deduplicated or renamed,
    whether the run scans the root or the folder is dropped on the launcher."""
    r = file_one(cfg, make_jpeg, "a.jpg", DT)
    write_edit(cfg, r["id"], 1, date="2022-01-02T03:04:05")
    run(cfg)
    make_jpeg(edits_dir(cfg) / f"{r['id']}.jpg", DT, color=(9, 9, 9))
    shutil.copy2(originals_dir(cfg) / f"{r['id']}.jpg", edits_dir(cfg) / "copy.jpg")
    before = sorted(p.relative_to(cfg.root).as_posix() for p in (cfg.root / ".nowfrog").rglob("*"))
    for paths in ([], [cfg.root], [cfg.root / ".nowfrog"], [edits_dir(cfg)]):
        s = ingest(cfg, paths, dry_run=False)
        assert s.processed == s.duplicates == s.no_date == 0 and s.errors == []
    assert sorted(p.relative_to(cfg.root).as_posix() for p in (cfg.root / ".nowfrog").rglob("*")) == before
