"""Search vocabulary: curated Italian/English concepts + their CLIP text embeddings."""
import hashlib
import json
import re
from pathlib import Path

import numpy as np
import pytest

from fixtures import fake_embed_texts

from nfphotos import vocab
from nfphotos.config import make_config
from nfphotos.export import UPLOADED, export
from nfphotos.store import Store
from nfphotos.upload import upload
from nfphotos.vocab import CONCEPTS, Concept, export_vocab, load_concepts, norm_term, pending_vocab

SMALL = ("# Animali\n"
         "cane\tdog|puppy\ta photo of a dog\n"
         "\n"
         "# Mare\n"
         "barca|barchetta\tboat\ta photo of a boat\n"
         "fuochi d'artificio\tfireworks\ta photo of fireworks\n")


def concepts_file(tmp_path: Path, text: str = SMALL) -> Path:
    p = tmp_path / "concepts.tsv"
    p.write_bytes(text.encode("utf-8"))
    return p


class Counting:
    def __init__(self):
        self.calls: list[list[str]] = []

    def __call__(self, texts):
        self.calls.append(list(texts))
        return fake_embed_texts(texts)


def unit(v):
    v = np.asarray(v, dtype=np.float32)
    return v / np.linalg.norm(v)


class _ok:
    returncode = 0
    stdout = b""
    stderr = b""


# ---- the curated list ----------------------------------------------------------

def test_load_concepts_parses_columns_and_skips_comments(tmp_path):
    got = load_concepts(concepts_file(tmp_path))
    assert got == [Concept(["cane"], ["dog", "puppy"], "a photo of a dog"),
                   Concept(["barca", "barchetta"], ["boat"], "a photo of a boat"),
                   Concept(["fuochi d'artificio"], ["fireworks"], "a photo of fireworks")]
    assert {c.group for c in got} == {"things"}  # no directive: things


def test_group_directive_sets_the_group_of_following_lines(tmp_path):
    text = ("#! group=animals\n"
            "cane|cani\tdog|dogs\ta photo of a dog\n"
            "# a plain comment does not reset it\n"
            "gatto\tcat\ta photo of a cat\n"
            "#! group=food\n"
            "pizza|pizze\tpizza|pizzas\ta photo of a pizza\n")
    got = load_concepts(concepts_file(tmp_path, text))
    assert [(c.it[0], c.group) for c in got] == [("cane", "animals"), ("gatto", "animals"), ("pizza", "food")]


def test_group_directive_may_carry_a_flag(tmp_path):
    text = ("#! group=nature flag=landscape\n"
            "montagna\tmountain\ta photo of mountains\n"
            "#! group=nature\n"
            "fiore\tflower\ta photo of a flower\n"
            "#! group=types flag=black_and_white\n"
            "foto in bianco e nero\tblack and white photo\ta photo in black and white\n")
    got = load_concepts(concepts_file(tmp_path, text))
    # The label shown in the app is the first English term; Italian terms stay search synonyms.
    assert [(c.label, c.flag) for c in got] == [("mountain", "landscape"), ("flower", None),
                                                ("black and white photo", "black and white")]
    with pytest.raises(ValueError, match="flag"):
        load_concepts(concepts_file(tmp_path, "#! group=nature flag=boh\nfiore\tflower\ta photo of a flower\n"))


def test_unknown_group_is_an_error(tmp_path):
    with pytest.raises(ValueError, match="gruppo"):
        load_concepts(concepts_file(tmp_path, "#! group=stuff\ncane\tdog\ta photo of a dog\n"))


def test_norm_term_lowercases_and_strips_accents():
    assert norm_term("  Caffè ") == "caffe"
    assert norm_term("Città") == "citta"


def test_bundled_concepts_are_well_formed():
    raw = CONCEPTS.read_text(encoding="utf-8")
    assert "\r" not in raw
    lines = [l for l in raw.split("\n") if l.strip() and not l.startswith("#")]
    assert len(lines) >= 6000
    # A term (either language) belongs to one concept only: the search maps it to that concept.
    seen: dict[str, int] = {}
    prompts: set[str] = set()
    for n, line in enumerate(lines):
        cols = line.split("\t")
        assert len(cols) == 3, line
        it, en, prompt = cols
        assert all(c.strip() == c and c for c in cols), line
        assert re.match(r"^a photo [a-z]", prompt), line
        assert prompt not in prompts, f"duplicate prompt {prompt!r}"
        prompts.add(prompt)
        mine = set()
        for term in it.split("|") + en.split("|"):
            assert term and term == term.strip(), line
            # Italian terms are lower case; English ones keep proper nouns ("Christmas tree", "Leaning Tower of Pisa").
            assert term in en.split("|") or term == term.lower(), line
            k = " ".join(re.split(r"[^0-9a-z]+", norm_term(term))).strip()
            if k in mine:
                continue
            mine.add(k)
            assert k not in seen, f"duplicate term {term!r}: line {n} and line {seen[k]}"
            seen[k] = n
    concepts = load_concepts()
    assert len(concepts) == len(lines)
    groups = {c.group for c in concepts}
    assert groups == set(vocab.GROUPS), groups
    for g in vocab.GROUPS:
        assert sum(c.group == g for c in concepts) >= 20, g


# ---- export ------------------------------------------------------------------

def test_export_vocab_writes_rows_in_entry_order_normalised(tmp_path):
    src = concepts_file(tmp_path)
    out = tmp_path / "export"
    written = export_vocab(out, embed_texts=fake_embed_texts, concepts_path=src)
    assert written == [out / "vocab.f16", out / "vocab.json"]
    meta = json.loads((out / "vocab.json").read_text(encoding="utf-8"))
    assert meta["version"] == 1 and meta["model"] == "MobileCLIP-S2" and meta["dim"] == 512
    assert meta["hash"] == hashlib.sha256(src.read_bytes()).hexdigest()
    assert meta["entries"] == [{"it": ["cane"], "en": ["dog", "puppy"], "prompt": "a photo of a dog", "group": "things"},
                               {"it": ["barca", "barchetta"], "en": ["boat"], "prompt": "a photo of a boat", "group": "things"},
                               {"it": ["fuochi d'artificio"], "en": ["fireworks"], "prompt": "a photo of fireworks",
                                "group": "things"}]
    raw = (out / "vocab.json").read_bytes()
    assert "d'artificio".encode() in raw and b", " not in raw  # compact, UTF-8
    data = (out / "vocab.f16").read_bytes()
    assert len(data) == 3 * 512 * 2
    mat = np.frombuffer(data, dtype="<f2").reshape(3, 512).astype(np.float32)
    assert np.allclose(np.linalg.norm(mat, axis=1), 1, atol=2e-3)
    for i, e in enumerate(meta["entries"]):
        assert np.allclose(mat[i], unit(fake_embed_texts([e["prompt"]])[0]), atol=2e-3)


def test_same_hash_is_a_noop(tmp_path):
    src = concepts_file(tmp_path)
    out = tmp_path / "export"
    export_vocab(out, embed_texts=fake_embed_texts, concepts_path=src)
    before = {p.name: p.stat().st_mtime_ns for p in out.iterdir()}
    emb = Counting()
    assert export_vocab(out, embed_texts=emb, concepts_path=src) == []
    assert emb.calls == []
    assert {p.name: p.stat().st_mtime_ns for p in out.iterdir()} == before


def test_rewrite_after_concepts_change(tmp_path):
    src = concepts_file(tmp_path)
    out = tmp_path / "export"
    export_vocab(out, embed_texts=fake_embed_texts, concepts_path=src)
    src.write_bytes((SMALL + "gatto\tcat\ta photo of a cat\n").encode("utf-8"))
    emb = Counting()
    assert export_vocab(out, embed_texts=emb, concepts_path=src) == [out / "vocab.f16", out / "vocab.json"]
    assert emb.calls and sum(len(c) for c in emb.calls) == 4
    meta = json.loads((out / "vocab.json").read_text(encoding="utf-8"))
    assert meta["entries"][-1]["it"] == ["gatto"]
    assert len((out / "vocab.f16").read_bytes()) == 4 * 1024
    assert not list(out.glob("*.tmp"))


def test_truncated_f16_is_rewritten(tmp_path):
    src = concepts_file(tmp_path)
    out = tmp_path / "export"
    export_vocab(out, embed_texts=fake_embed_texts, concepts_path=src)
    (out / "vocab.f16").write_bytes(b"\0" * 100)
    assert export_vocab(out, embed_texts=fake_embed_texts, concepts_path=src) != []
    assert len((out / "vocab.f16").read_bytes()) == 3 * 1024


def test_embedder_shape_mismatch_is_an_error(tmp_path):
    with pytest.raises(ValueError):
        export_vocab(tmp_path / "export", embed_texts=lambda t: np.ones((len(t), 256)),
                     concepts_path=concepts_file(tmp_path))


def test_large_lists_are_embedded_in_batches(tmp_path):
    text = "".join(f"parola{i}\tword{i}\ta photo of thing {i}\n" for i in range(600))
    emb = Counting()
    export_vocab(tmp_path / "export", embed_texts=emb, concepts_path=concepts_file(tmp_path, text))
    assert len(emb.calls) > 1 and max(len(c) for c in emb.calls) <= vocab.BATCH
    assert [t for c in emb.calls for t in c] == [f"a photo of thing {i}" for i in range(600)]


# ---- upload ------------------------------------------------------------------

@pytest.fixture
def cfg(tmp_path: Path):
    c = make_config(tmp_path / "Photos Archive", state_dir=tmp_path / "state")
    c.root.mkdir(parents=True)
    return c


def test_pending_vocab_until_uploaded(cfg, tmp_path):
    src = concepts_file(tmp_path)
    first = pending_vocab(cfg.export_dir, embed_texts=fake_embed_texts, concepts_path=src)
    assert [p.name for p in first] == ["vocab.f16", "vocab.json"]
    # written but never uploaded (e.g. the upload failed): still pending, not re-embedded
    emb = Counting()
    assert pending_vocab(cfg.export_dir, embed_texts=emb, concepts_path=src) == first
    assert emb.calls == []
    upload(cfg, first, runner=lambda *a, **k: _ok())
    h = hashlib.sha256(src.read_bytes()).hexdigest()
    assert f"vocab:{h}" in (cfg.export_dir / UPLOADED).read_text(encoding="utf-8").split()
    assert pending_vocab(cfg.export_dir, embed_texts=emb, concepts_path=src) == []


def test_upload_order_keys_types_and_ledger(cfg, tmp_path):
    out = cfg.export_dir
    (out / "packs").mkdir(parents=True)
    pack = out / "packs" / "p0001.bin"
    pack.write_bytes(b"x")
    emb, man = out / "embeddings.f16", out / "manifest.json"
    emb.write_bytes(b"\0" * 1024)
    man.write_text("{}", encoding="utf-8")
    vf = export_vocab(out, embed_texts=fake_embed_texts, concepts_path=concepts_file(tmp_path))
    calls = []
    upload(cfg, [man, *reversed(vf), emb, pack], runner=lambda cmd, **kw: calls.append(cmd) or _ok())
    keys = [c[c.index("put") + 1] for c in calls]
    assert keys == ["nowfrog-backup/photos/v1/packs/p0001.bin", "nowfrog-backup/photos/v1/embeddings.f16",
                    "nowfrog-backup/photos/v1/vocab.f16", "nowfrog-backup/photos/v1/vocab.json",
                    "nowfrog-backup/photos/v1/manifest.json"]
    types = [c[c.index("--content-type") + 1] for c in calls]
    assert types[2:4] == ["application/octet-stream", "application/json"]
    ledger = (out / UPLOADED).read_text(encoding="utf-8").split()
    h = json.loads((out / "vocab.json").read_text(encoding="utf-8"))["hash"]
    assert ledger == ["p0001.bin", f"vocab:{h}"]


def test_failed_vocab_json_upload_writes_no_ledger_line(cfg, tmp_path):
    vf = export_vocab(cfg.export_dir, embed_texts=fake_embed_texts, concepts_path=concepts_file(tmp_path))

    def failing(cmd, **kw):
        r = _ok()
        r.returncode = 1 if any(str(a).endswith("vocab.json") for a in cmd) else 0
        return r

    with pytest.raises(Exception):
        upload(cfg, vf, runner=failing)
    assert not (cfg.export_dir / UPLOADED).exists()


def test_export_includes_vocab_only_when_needed(cfg, tmp_path):
    src = concepts_file(tmp_path)
    with Store(cfg.db_path) as s:
        first = export(cfg, s, embed_texts=fake_embed_texts, concepts_path=src)
        assert [p.name for p in first] == ["embeddings.f16", "vocab.f16", "vocab.json", "manifest.json"]
        # not uploaded yet: offered again
        again = export(cfg, s, embed_texts=fake_embed_texts, concepts_path=src)
        assert [p.name for p in again] == ["embeddings.f16", "vocab.f16", "vocab.json", "manifest.json"]
        upload(cfg, again, runner=lambda *a, **k: _ok())
        emb = Counting()
        assert [p.name for p in export(cfg, s, embed_texts=emb, concepts_path=src)] == \
            ["embeddings.f16", "manifest.json"]
        assert emb.calls == []
        src.write_bytes((SMALL + "gatto\tcat\ta photo of a cat\n").encode("utf-8"))
        assert [p.name for p in export(cfg, s, embed_texts=fake_embed_texts, concepts_path=src)] == \
            ["embeddings.f16", "vocab.f16", "vocab.json", "manifest.json"]


def test_export_survives_a_broken_text_encoder(cfg, tmp_path, capsys):
    def broken(texts):
        raise RuntimeError("no model")

    with Store(cfg.db_path) as s:
        got = export(cfg, s, embed_texts=broken, concepts_path=concepts_file(tmp_path))
    assert [p.name for p in got] == ["embeddings.f16", "manifest.json"]
    assert "no model" in capsys.readouterr().err


# ---- command line ------------------------------------------------------------

def test_run_vocab_exports_uploads_then_does_nothing(cfg, tmp_path):
    from nfphotos.cli import run_vocab

    src = concepts_file(tmp_path)
    calls = []
    runner = lambda cmd, **kw: calls.append(cmd) or _ok()  # noqa: E731
    assert run_vocab(cfg, embed_texts=fake_embed_texts, runner=runner, concepts_path=src) == 0
    assert [Path(c[c.index("--file") + 1]).name for c in calls] == ["vocab.f16", "vocab.json"]
    calls.clear()
    assert run_vocab(cfg, embed_texts=Counting(), runner=runner, concepts_path=src) == 0
    assert calls == []


def test_run_vocab_without_upload(cfg, tmp_path):
    from nfphotos.cli import run_vocab

    calls = []
    assert run_vocab(cfg, embed_texts=fake_embed_texts, runner=lambda c, **k: calls.append(c) or _ok(),
                     upload=False, concepts_path=concepts_file(tmp_path)) == 0
    assert calls == [] and (cfg.export_dir / "vocab.json").is_file()


def test_run_vocab_upload_failure_returns_1(cfg, tmp_path):
    from nfphotos.cli import run_vocab

    class _bad(_ok):
        returncode = 1

    assert run_vocab(cfg, embed_texts=fake_embed_texts, runner=lambda c, **k: _bad(),
                     concepts_path=concepts_file(tmp_path)) == 1


def test_vocab_command_needs_no_library(tmp_path, monkeypatch):
    from nfphotos.cli import main

    st = tmp_path / "st"
    toml = tmp_path / "config.toml"
    toml.write_text(f'parent = "{(tmp_path / "missing").as_posix()}"\nstate_dir = "{st.as_posix()}"\n'
                    "upload = false\n", encoding="utf-8")
    seen = []
    monkeypatch.setattr(vocab, "default_embed_texts", lambda t: seen.append(len(t)) or fake_embed_texts(t))
    assert main(["--config", str(toml), "vocab"]) == 0
    assert seen and sum(seen) == len(load_concepts())
    meta = json.loads((st / "export" / "vocab.json").read_text(encoding="utf-8"))
    assert len(meta["entries"]) == len(load_concepts())
    assert not (tmp_path / "missing").exists()


# ---- real model ----------------------------------------------------------------

@pytest.mark.ml
def test_real_text_encoder_matches_single_queries():
    from nfphotos.index_ml import RealModels

    m = RealModels()
    prompts = ["a photo of a dog", "a photo of a boat", "a photo of a birthday cake"]
    mat = m.embed_texts(prompts).astype(np.float32)
    assert mat.shape == (3, 512)
    assert np.allclose(np.linalg.norm(mat, axis=1), 1, atol=1e-2)
    for i, p in enumerate(prompts):
        assert float(mat[i] @ m.embed_text(p).astype(np.float32)) > 0.99
    assert float(mat[0] @ m.embed_text("a puppy").astype(np.float32)) > float(mat[1] @ m.embed_text("a puppy").astype(np.float32))


def test_flag_concepts_are_in_the_bundled_vocabulary():
    from nfphotos.labels import FLAG_CONCEPTS

    terms = {norm_term(t) for c in vocab.load_concepts(CONCEPTS) for t in c.it + c.en}
    missing = {f: sorted(t for t in n if norm_term(t) not in terms) for f, n in FLAG_CONCEPTS.items()}
    missing = {f: m for f, m in missing.items() if m}
    assert missing == {}


def test_bundled_labels_are_english_and_name_the_palette_and_flags():
    from nfphotos.labels import COLOR_NAMES

    concepts = load_concepts()
    by_label = {c.label: c for c in concepts}
    assert len(by_label) == len(concepts)  # one concept per English label
    assert {c.label for c in concepts if c.group == "colors"} >= set(COLOR_NAMES)
    for name in ("selfie", "screenshot", "document", "receipt", "portrait", "landscape", "night", "black and white",
                 "food", "text"):
        assert name in by_label, name
    for label, it in (("beach", "spiaggia"), ("sunset", "tramonto"), ("dog", "cane"), ("red", "rosso")):
        assert it in by_label[label].it
    # No disambiguation crutches left in the labels.
    crutches = {"orange color", "orange fruit", "dates fruit", "service tree fruit", "black and white photo",
                "close-up face", "birdcages", "watercolors"}
    assert not crutches & {c.label for c in concepts}
    # Singular and plural of one thing are one concept ("flower" and "flowers").
    assert {"flowers", "trees", "flags", "towels"}.isdisjoint(by_label)
    assert "flowers" in by_label["flower"].en and "fiori" in by_label["flower"].it
