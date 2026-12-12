from pathlib import Path

import numpy as np
import pytest
from PIL import Image

from nfphotos.faces import Face, assign_clusters
from nfphotos.store import Store

rng = np.random.default_rng(7)


def unit(v):
    v = np.asarray(v, dtype=np.float32)
    return v / np.linalg.norm(v)


def rand_vec():
    return unit(rng.normal(size=128))


def near(v, eps=0.05):
    return unit(v + rng.normal(size=128).astype(np.float32) * eps)


def add(store, photo, *vecs):
    store.save_faces(photo, [Face(box=(0.1, 0.1, 0.2, 0.2), vec=v) for v in vecs])


def clusters_by_face(store):
    return {r["face_id"]: r["cluster"] for r in store.all_faces()}


def test_near_faces_share_a_cluster_far_one_gets_new_id(tmp_path: Path):
    a, b = rand_vec(), rand_vec()
    with Store(tmp_path / "i.db") as s:
        add(s, "p1", a, near(a))
        add(s, "p2", b)
        assign_clusters(s)
        c = list(clusters_by_face(s).values())
        assert c[0] == c[1] and c[2] != c[0]
        assert sorted(set(c)) == [1, 2]
        assert {r["cluster"]: r["n"] for r in s.all_clusters()} == {c[0]: 2, c[2]: 1}


def test_new_faces_never_change_existing_clusters(tmp_path: Path):
    people = [rand_vec() for _ in range(5)]
    with Store(tmp_path / "i.db") as s:
        for i, p in enumerate(people):
            add(s, f"p{i}", p, near(p))
        assign_clusters(s)
        before = clusters_by_face(s)
        # More photos of the same people plus strangers, in a different order.
        for i, p in enumerate(reversed(people)):
            add(s, f"q{i}", near(p), rand_vec())
        assign_clusters(s)
        after = clusters_by_face(s)
        assert all(after[f] == c for f, c in before.items())
        new = {f: c for f, c in after.items() if f not in before}
        assert len(set(new.values()) - set(before.values())) == 5  # five strangers, five new ids
        assert max(after.values()) == 10


def test_cluster_ids_continue_after_max(tmp_path: Path):
    with Store(tmp_path / "i.db") as s:
        add(s, "p", rand_vec())
        assign_clusters(s)
        add(s, "q", rand_vec())
        assign_clusters(s)
        assert sorted(clusters_by_face(s).values()) == [1, 2]


@pytest.mark.ml
def test_no_face_in_plain_image():
    from nfphotos.faces import FaceModel
    from nfphotos.config import default_state_dir

    img = Image.new("RGB", (640, 480), (120, 160, 200))
    assert FaceModel(default_state_dir() / "models").detect(img) == []


def test_index_pending_stores_and_clusters_faces(tmp_path: Path):
    from datetime import datetime

    from fixtures import make_jpeg
    from test_index_ml import FakeModels

    from nfphotos.config import make_config
    from nfphotos.index_ml import index_pending
    from nfphotos.ingest import ingest

    cfg = make_config(tmp_path / "Photos Archive (12-12-26)", state_dir=tmp_path / "state")
    cfg.root.mkdir(parents=True)
    make_jpeg(cfg.root / "a.jpg", datetime(2019, 8, 14, 18, 32, 5))
    make_jpeg(cfg.root / "b.jpg", datetime(2019, 8, 14, 18, 33, 5), color=(1, 2, 3))
    ingest(cfg, [], dry_run=False)
    person = rand_vec()

    class WithFaces(FakeModels):
        def faces(self, image):
            return [Face(box=(0.25, 0.25, 0.5, 0.5), vec=near(person))]

    with Store(cfg.db_path) as s:
        index_pending(cfg, s, models=WithFaces())
        faces = s.all_faces()
        assert len(faces) == 2 and {f["cluster"] for f in faces} == {1}
        assert faces[0]["w"] == pytest.approx(0.5)


def test_delete_photo_removes_its_index_data(tmp_path: Path):
    with Store(tmp_path / "i.db") as s:
        s.db.execute("INSERT INTO photos(id, src_hash, rel_path, taken, kind, w, h) VALUES('x','h','2019/a.jpg',NULL,'photo',1,1)")
        s.save_index("x", np.zeros(512, dtype=np.float16), "t", (1.0, 2.0), "P")
        add(s, "x", rand_vec())
        s.add_thumbs("p0001.bin", [("x", 0, 10)])
        s.delete_photo("x")
        for t in ("photos", "embeddings", "ocr", "places", "faces", "thumbs"):
            col = "photo_id" if t == "faces" else "id"
            assert s.db.execute(f"SELECT COUNT(*) FROM {t} WHERE {col}='x'").fetchone()[0] == 0, t
