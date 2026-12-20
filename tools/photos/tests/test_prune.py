"""Photos deleted in the app (moved to the Google Drive trash) leave the index at the next run."""
import json
from datetime import date, datetime
from pathlib import Path

import pytest

from fixtures import fake_embed_texts, make_jpeg
from test_export import FaceModels, add_and_index, manifest

from nfphotos.config import LAST_UPDATE, make_config
from nfphotos.export import export
from nfphotos.prune import prune_missing
from nfphotos.store import Store


@pytest.fixture
def cfg(tmp_path: Path):
    c = make_config(tmp_path / "Photos Archive", state_dir=tmp_path / "state")
    c.root.mkdir(parents=True)
    return c


def seed(cfg):
    """Two photos with one face each (cluster 1), one without faces; exported once."""
    make_jpeg(cfg.root / "a.jpg", datetime(2019, 8, 14, 18, 32, 5), gps=(37.85, 15.28), size=(900, 600))
    make_jpeg(cfg.root / "b.jpg", datetime(2020, 2, 3, 4, 5, 6), size=(900, 600), color=(10, 200, 10))
    make_jpeg(cfg.root / "c.jpg", datetime(2021, 6, 1, 8, 0, 0), size=(300, 450), color=(10, 10, 200))
    add_and_index(cfg, FaceModels())
    with Store(cfg.db_path) as s:
        export(cfg, s, embed_texts=fake_embed_texts)
        return {Path(p["rel_path"]).name: p["id"] for p in s.all_photos()}


def rows(s: Store, pid: str) -> dict:
    out = {}
    for t in ("photos", "embeddings", "ocr", "places", "thumbs", "cameras", "visual", "labels"):
        out[t] = s.db.execute(f"SELECT COUNT(*) FROM {t} WHERE id=?", (pid,)).fetchone()[0]
    out["faces"] = s.db.execute("SELECT COUNT(*) FROM faces WHERE photo_id=?", (pid,)).fetchone()[0]
    return out


def test_prunes_a_missing_file_everywhere_and_reexports(cfg):
    ids = seed(cfg)
    a, b = ids["2019-08-14_183205.jpg"], ids["2020-02-03_040506.jpg"]
    packs = {p.name: p.read_bytes() for p in (cfg.export_dir / "packs").iterdir()}
    with Store(cfg.db_path) as s:
        assert rows(s, a)["faces"] == 1 and rows(s, a)["places"] == 1
        assert [(c["cluster"], c["n"]) for c in s.all_clusters()] == [(1, 2)]
    (cfg.root / "2019" / "2019-08-14_183205.jpg").unlink()  # trashed on Drive from the app

    with Store(cfg.db_path) as s:
        res = prune_missing(cfg, s)
        assert res.removed == 1 and res.error is None
        assert rows(s, a) == dict.fromkeys(rows(s, a), 0)
        assert rows(s, b)["photos"] == 1
        assert [(c["cluster"], c["n"]) for c in s.all_clusters()] == [(1, 1)], "counted again, never renumbered"
        export(cfg, s, embed_texts=fake_embed_texts)
    m = manifest(cfg)
    assert [p["id"] for p in m["photos"]] == [ids["2021-06-01_080000.jpg"], b]
    assert m["clusters"] == [{"c": 1, "n": 1, "cover": b}]
    assert all(a not in (c.get("cover"), ) for c in m["categories"])
    assert (cfg.export_dir / "embeddings.f16").stat().st_size == 2 * 512 * 2
    assert {p.name: p.read_bytes() for p in (cfg.export_dir / "packs").iterdir()} == packs, "packs are immutable"


def test_a_cluster_left_without_faces_stays_in_the_index_but_not_in_the_manifest(cfg):
    ids = seed(cfg)
    for name in ("2019/2019-08-14_183205.jpg", "2020/2020-02-03_040506.jpg"):
        (cfg.root / name).unlink()
    with Store(cfg.db_path) as s:
        assert prune_missing(cfg, s, max_share=1.0).removed == 2
        assert [(c["cluster"], c["n"]) for c in s.all_clusters()] == [(1, 0)], "kept: a new face of the person rejoins it"
        export(cfg, s, embed_texts=fake_embed_texts)
    assert manifest(cfg)["clusters"] == []
    assert [p["id"] for p in manifest(cfg)["photos"]] == [ids["2021-06-01_080000.jpg"]]


def test_pending_moves_and_present_files_are_kept(cfg):
    ids = seed(cfg)
    (cfg.root / "2019" / "2019-08-14_183205.jpg").unlink()
    with Store(cfg.db_path) as s:
        s.add_pending({"src": str(cfg.root / "x.jpg"), "rel_path": "2019/2019-08-14_183205.jpg", "src_hash": "h",
                       "id": ids["2019-08-14_183205.jpg"], "taken": None, "kind": "photo", "w": 1, "h": 1,
                       "converted": 0, "live": None})
        assert prune_missing(cfg, s).removed == 0
        assert len(s.all_photos()) == 3


def test_dry_run_counts_and_changes_nothing(cfg):
    seed(cfg)
    (cfg.root / "2019" / "2019-08-14_183205.jpg").unlink()
    with Store(cfg.db_path) as s:
        assert prune_missing(cfg, s, dry_run=True).removed == 1
        assert len(s.all_photos()) == 3


def test_refuses_when_most_of_the_library_is_missing(cfg):
    """A Drive that is not synced (or a wrong root) must never empty the index."""
    seed(cfg)
    for d in ("2019", "2020", "2021"):
        for f in (cfg.root / d).iterdir():
            f.unlink()
    with Store(cfg.db_path) as s:
        res = prune_missing(cfg, s, min_guard=2)
        assert res.removed == 0
        assert "3 photos" in res.error and "Google Drive" in res.error
        assert len(s.all_photos()) == 3


def test_process_reports_removed_photos(cfg):
    from test_cli import _R
    from nfphotos.cli import run_process

    seed(cfg)
    (cfg.root / "2020" / "2020-02-03_040506.jpg").unlink()
    summary, _ = run_process(cfg, [], dry_run=True, today=date(2026, 12, 14), publish=False)
    assert summary.removed == 1 and "Photos removed: 1" in summary.text()
    with Store(cfg.db_path) as s:
        assert len(s.all_photos()) == 3, "a dry run removes nothing"

    calls = []
    summary, _ = run_process(cfg, [], dry_run=False, today=date(2026, 12, 14), models=FaceModels(),
                             runner=lambda cmd, **kw: calls.append(cmd) or _R(0))
    assert summary.removed == 1 and summary.errors == []
    assert "Photos removed: 1" in summary.text()
    assert "Photos removed: 1" in (cfg.root / LAST_UPDATE).read_text(encoding="utf-8"), "a removal is a change"
    assert [Path(c[c.index("--file") + 1]).name for c in calls][-1] == "manifest.json"
    assert len(json.loads((cfg.export_dir / "manifest.json").read_text(encoding="utf-8"))["photos"]) == 2
