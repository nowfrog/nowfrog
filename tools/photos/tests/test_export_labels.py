"""Labels in the export: tags, colors and flags per photo, categories, stored in index.db, backfilled."""
from datetime import datetime

import numpy as np
import pytest

from fixtures import fake_embed_texts, make_jpeg, make_png, make_video
from test_export import add_and_index, cfg, manifest  # noqa: F401  (fixture)

from nfphotos.export import export
from nfphotos.store import Store

CONCEPTS = ("#! group=animals\n"
            "cane|cani\tdog|dogs\ta photo of a dog\n"
            "gatto|gatti\tcat|cats\ta photo of a cat\n"
            "#! group=food\n"
            "pizza|pizze\tpizza|pizzas\ta photo of a pizza\n"
            "#! group=nature flag=landscape\n"
            "montagna|montagne\tmountain|mountains\ta photo of mountains\n"
            "#! group=places\n"
            "chiesa|chiese\tchurch|churches\ta photo of a church\n"
            "#! group=colors\n"
            "rosso|rossa|rossi|rosse\tred\ta photo of something red\n"
            "#! group=things\n"
            "sedia|sedie\tchair|chairs\ta photo of a chair\n")


def unit(v):
    v = np.asarray(v, dtype=np.float32)
    return v / np.linalg.norm(v)


def looks_like(rng, *prompts):
    """An image vector close to the prompts' (fake) text vectors."""
    v = 0.3 * unit(rng.standard_normal(512))
    for p in prompts:
        v = v + 0.25 * unit(fake_embed_texts([p])[0])
    return unit(v).astype("<f2")


@pytest.fixture
def concepts_path(tmp_path):
    p = tmp_path / "concepts.tsv"
    p.write_bytes(CONCEPTS.encode("utf-8"))
    return p


def seed_labels(cfg):
    make_jpeg(cfg.root / "dog1.jpg", datetime(2019, 8, 14, 18, 32, 5), size=(300, 200), color=(205, 25, 30))
    make_jpeg(cfg.root / "dog2.jpg", datetime(2020, 2, 3, 12, 0, 0), size=(300, 200), color=(40, 150, 50),
              camera=("Apple", "iPhone 12"), lens="iPhone 12 front camera 2.71mm f/2.2")
    make_video(cfg.root / "clip.mp4", "2021-06-01T08:00:00Z", duration=2.0, size=(96, 64))
    make_png(cfg.root / "nodate.png", size=(80, 160), color=(40, 150, 50))
    make_jpeg(cfg.root / "plain.jpg", datetime(2018, 1, 1, 9, 0, 0), size=(200, 200), color=(225, 205, 165))
    add_and_index(cfg)
    rng = np.random.default_rng(1)
    want = {"2019-08-14_183205.jpg": looks_like(rng, "a photo of a dog"),
            "2020-02-03_120000.jpg": looks_like(rng, "a photo of a dog"),
            "2021-06-01_100000.mp4": looks_like(rng, "a photo of a pizza"),
            "nodate.png": looks_like(rng),
            "2018-01-01_090000.jpg": looks_like(rng)}
    with Store(cfg.db_path) as s:
        for r in s.all_photos():
            s.db.execute("UPDATE embeddings SET vec=? WHERE id=?", (want[r["rel_path"].rsplit("/", 1)[-1]].tobytes(), r["id"]))
        s.db.commit()


def by_name(cfg):
    return {p["path"].rsplit("/", 1)[-1]: p for p in manifest(cfg)["photos"]}


def run_export(cfg, concepts_path):
    with Store(cfg.db_path) as s:
        return export(cfg, s, embed_texts=fake_embed_texts, concepts_path=concepts_path)


def test_photos_get_tags_colors_and_flags(cfg, concepts_path):
    seed_labels(cfg)
    run_export(cfg, concepts_path)
    p = by_name(cfg)
    dog1, dog2, clip, nodate, plain = (p["2019-08-14_183205.jpg"], p["2020-02-03_120000.jpg"], p["2021-06-01_100000.mp4"],
                                       p["nodate.png"], p["2018-01-01_090000.jpg"])
    assert [t["t"] for t in dog1["tags"]] == ["dog"]
    assert 0.5 <= dog1["tags"][0]["s"] <= 1 and dog1["tags"][0]["s"] == round(dog1["tags"][0]["s"], 2)
    assert dog1["colors"] == ["red"]
    assert dog1["flags"] == ["animal"]
    assert dog2["colors"] == ["green"] and dog2["flags"] == ["selfie", "animal"]
    assert [t["t"] for t in clip["tags"]] == ["pizza"]
    assert clip["colors"] == ["blue"] and clip["flags"] == ["food", "short video"]
    assert nodate["flags"] == ["screenshot"] and "tags" not in nodate
    assert plain["colors"] == ["beige"] and "tags" not in plain and "flags" not in plain


def test_colours_stored_by_an_earlier_run_follow_the_current_thresholds(cfg, concepts_path):
    seed_labels(cfg)
    run_export(cfg, concepts_path)
    with Store(cfg.db_path) as s:
        pid = next(p["id"] for p in manifest(cfg)["photos"] if p["path"].endswith("2019-08-14_183205.jpg"))
        s.db.execute("UPDATE visual SET colors=? WHERE id=?", ('[["grigio", 0.3], ["rosso", 0.5], ["nero", 0.15]]', pid))
        s.db.commit()
    run_export(cfg, concepts_path)
    assert by_name(cfg)["2019-08-14_183205.jpg"]["colors"] == ["red"]


def test_tags_never_repeat_colour_or_flag_names(cfg, concepts_path):
    seed_labels(cfg)
    rng = np.random.default_rng(5)
    with Store(cfg.db_path) as s:
        pid = next(r["id"] for r in s.all_photos() if r["rel_path"].endswith("plain.jpg") or "2018" in r["rel_path"])
        s.db.execute("UPDATE embeddings SET vec=? WHERE id=?", (looks_like(rng, "a photo of something red").tobytes(), pid))
        s.db.commit()
    run_export(cfg, concepts_path)
    plain = by_name(cfg)["2018-01-01_090000.jpg"]
    assert "tags" not in plain  # "red" is a colour: it comes from the pixels, not from a tag


def test_categories_with_at_least_two_photos(cfg, concepts_path):
    seed_labels(cfg)
    run_export(cfg, concepts_path)
    m = manifest(cfg)
    ids = {p["path"].rsplit("/", 1)[-1]: p["id"] for p in m["photos"]}
    cats = {c["t"]: c for c in m["categories"]}
    assert set(cats) == {"dog", "animal", "green"}
    assert cats["dog"]["n"] == 2 and cats["dog"]["group"] == "animals"
    assert cats["dog"]["cover"] in {ids["2019-08-14_183205.jpg"], ids["2020-02-03_120000.jpg"]}
    assert cats["animal"]["group"] == "animals" and cats["green"]["group"] == "colors"
    assert cats["green"]["cover"] in {ids["2020-02-03_120000.jpg"], ids["nodate.png"]}
    assert [c["n"] for c in m["categories"]] == sorted((c["n"] for c in m["categories"]), reverse=True)
    assert all(set(c) == {"t", "n", "cover", "group"} for c in m["categories"])


def test_labels_are_stored_in_the_index_and_backfilled(cfg, concepts_path):
    seed_labels(cfg)
    run_export(cfg, concepts_path)
    with Store(cfg.db_path) as s:
        pid = next(r["id"] for r in s.all_photos() if r["rel_path"].endswith("2019-08-14_183205.jpg"))
        got = s.labels(pid)
        assert got["tags"][0][0] == "dog" and got["colors"] == ["red"] and got["flags"] == ["animal"]
        # A database from before labels existed: everything is computed at the next export.
        s.db.execute("DELETE FROM labels")
        s.db.execute("DELETE FROM visual")
        s.db.commit()
    before = manifest(cfg)["photos"]
    run_export(cfg, concepts_path)
    after = manifest(cfg)["photos"]
    strip = lambda ps: [{k: v for k, v in p.items()} for p in ps]  # noqa: E731
    assert strip(after) == strip(before)


def test_background_prompts_are_embedded_once(cfg, concepts_path):
    seed_labels(cfg)
    calls = []

    def counting(texts):
        calls.append(list(texts))
        return fake_embed_texts(texts)

    with Store(cfg.db_path) as s:
        export(cfg, s, embed_texts=counting, concepts_path=concepts_path)
        n = len(calls)
        export(cfg, s, embed_texts=counting, concepts_path=concepts_path)
    assert n >= 1 and len(calls) == n  # vocabulary and background unchanged: no text model needed


def test_an_index_labelled_in_italian_is_migrated_without_the_image_model(cfg, concepts_path):
    """index.db from before the switch: Italian colours in `visual`, Italian labels. The next export rewrites both
    in English from the stored vectors and pixels; no image is embedded again."""
    seed_labels(cfg)
    run_export(cfg, concepts_path)
    before = manifest(cfg)
    with Store(cfg.db_path) as s:
        pid = next(r["id"] for r in s.all_photos() if r["rel_path"].endswith("2019-08-14_183205.jpg"))
        s.db.execute("UPDATE visual SET colors=? WHERE id=?", ('[["rosso", 0.8], ["grigio", 0.15]]', pid))
        s.db.execute("UPDATE labels SET tags=?, colors=?, flags=? WHERE id=?",
                     ('[["cane", 0.7]]', '["rosso"]', '["animale"]', pid))
        s.db.commit()
    calls = []

    def counting(texts):
        calls.append(list(texts))
        return fake_embed_texts(texts)

    with Store(cfg.db_path) as s:
        export(cfg, s, embed_texts=counting, concepts_path=concepts_path)
        assert calls == []  # stored vectors only
        assert s.visual(pid)["colors"] == [("red", 0.8), ("gray", 0.15)]
        assert s.labels(pid)["colors"] == ["red"] and s.labels(pid)["flags"] == ["animal"]
    after = manifest(cfg)
    assert after["photos"] == before["photos"]
    assert after["categories"] == before["categories"]
