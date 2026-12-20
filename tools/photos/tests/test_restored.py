"""Photos restored from the Google Drive trash: back with their old id; forgotten after 30 days."""
from datetime import datetime, timedelta
from pathlib import Path

import pytest

from fixtures import fake_embed_texts, make_jpeg
from test_export import FaceModels, add_and_index, manifest
from test_prune import cfg, rows, seed  # noqa: F401

from nfphotos.cli import _prune
from nfphotos.export import UPLOADED, export
from nfphotos.ingest import ingest
from nfphotos.restored import expire, take_back, wipe_thumbs
from nfphotos.store import Store

A = "2019/2019-08-14_183205.jpg"


def trash(cfg, rel=A):
    data = (cfg.root / rel).read_bytes()
    (cfg.root / rel).unlink()
    return data


def test_a_restored_photo_gets_its_id_back_and_is_indexed_again(cfg):
    a = seed(cfg)[Path(A).name]
    data = trash(cfg)
    res = _prune(cfg, False)
    assert (res.removed, res.back) == (1, 0)
    (cfg.root / A).write_bytes(data)
    assert _prune(cfg, True).back == 1
    res = _prune(cfg, False)
    assert (res.removed, res.back) == (0, 1)
    with Store(cfg.db_path) as s:
        p = s.photo(a)
        assert p["rel_path"] == A and p["taken"] == "2019-08-14T18:32:05" and p["indexed"] == 0
        assert s.gone() == [] and [r["id"] for r in s.unindexed()] == [a]
    assert _prune(cfg, False).back == 0, "once"


def test_an_edited_photo_keeps_its_id_and_edit_state(cfg):
    from nfphotos.edits import apply_edits
    from nfphotos.ingest import sha256

    a = seed(cfg)[Path(A).name]
    make_jpeg(cfg.root / A, datetime(2018, 1, 1), color=(1, 2, 3))  # rewritten by an edit: another hash than its id
    edited = sha256(cfg.root / A)[:16]
    with Store(cfg.db_path) as s:
        s.add_edit_row(a, A, None)
        s.update_edit(a, file_hash=edited, applied_meta=3, json_meta=3)
    data = trash(cfg)
    _prune(cfg, False)
    with Store(cfg.db_path) as s:
        apply_edits(cfg, s)
        assert s.edit_row(a), "kept while the photo can come back"
    (cfg.root / A).write_bytes(data)
    assert _prune(cfg, False).back == 1
    with Store(cfg.db_path) as s:
        assert s.photo(a) and s.edit_row(a)["applied_meta"] == 3 and s.photo(edited) is None


def test_a_file_restored_by_hand_that_was_never_kept_is_taken_in(cfg):
    a = seed(cfg)[Path(A).name]
    data = trash(cfg)
    _prune(cfg, False)
    with Store(cfg.db_path) as s:
        s.drop_gone(a)
        (cfg.root / A).write_bytes(data)
        (cfg.root / "2019" / "notes.txt").write_text("x")
        (cfg.root / "2019" / "broken.jpg").write_bytes(b"not a picture")
        assert take_back(cfg, s) == 1
        assert s.photo(a)["taken"] == "2019-08-14T18:32:05" and len(s.all_photos()) == 3


def test_a_second_file_of_a_photo_is_not_a_new_photo(cfg):
    seed(cfg)
    (cfg.root / "2019" / "again.jpg").write_bytes((cfg.root / A).read_bytes())
    assert _prune(cfg, False).back == 0


def test_dropped_again_while_in_the_trash_then_restored(cfg):
    a = seed(cfg)[Path(A).name]
    data = trash(cfg)
    _prune(cfg, False)
    (cfg.root / "again.jpg").write_bytes(data)
    ingest(cfg, [], dry_run=False)
    with Store(cfg.db_path) as s:
        assert s.photo(a)
    assert _prune(cfg, False).back == 0


def test_thumbnails_go_blank_only_after_thirty_days(cfg):
    ids = seed(cfg)
    a, b = ids[Path(A).name], ids["2020-02-03_040506.jpg"]
    pack = next((cfg.export_dir / "packs").iterdir())
    ledger = cfg.export_dir / UPLOADED
    ledger.write_text(f"{pack.name}\nvocab:x\n", encoding="utf-8")
    before = pack.read_bytes()
    with Store(cfg.db_path) as s:
        ta, tb = s.thumb(a), s.thumb(b)
    trash(cfg)
    _prune(cfg, False)
    with Store(cfg.db_path) as s:
        assert wipe_thumbs(cfg, s, ledger) == [] and pack.read_bytes() == before
        expire(s, datetime.now() + timedelta(days=31))
        changed = export(cfg, s, embed_texts=fake_embed_texts)
        assert pack in changed, "uploaded again"
        assert wipe_thumbs(cfg, s, ledger) == [], "once"
    after = pack.read_bytes()
    assert len(after) == len(before)
    assert not any(after[ta["off"]:ta["off"] + ta["len"]])
    assert after[tb["off"]:tb["off"] + tb["len"]] == before[tb["off"]:tb["off"] + tb["len"]]
    assert ledger.read_text(encoding="utf-8") == "vocab:x\n"


def test_a_pack_number_is_never_used_twice(cfg):
    ids = seed(cfg)
    first = {p.name for p in (cfg.export_dir / "packs").iterdir()}
    with Store(cfg.db_path) as s:
        for pid in ids.values():
            s.delete_photo(pid)
    make_jpeg(cfg.root / "new.jpg", datetime(2022, 1, 1, 1, 1, 1), color=(9, 9, 9))
    add_and_index(cfg, FaceModels())
    with Store(cfg.db_path) as s:
        export(cfg, s, embed_texts=fake_embed_texts)
    assert manifest(cfg)["photos"][0]["pack"] not in first
