"""Search vocabulary: curated everyday concepts with their CLIP text embeddings, labelled in English.

The app (and the Worker) search with no text model on the device: a typed word is matched
against the `it`/`en` terms of vocab.json, and the matching row of vocab.f16 is compared with
embeddings.f16 like any image embedding.

concepts.tsv (UTF-8, in this package): one concept per line, `it<TAB>en<TAB>prompt`, synonyms and
plural forms separated by `|` (the first English term is the label shown in the app and written in the
manifest; Italian terms are search synonyms, so typing Italian still finds the concept), `#` lines are
comments, and a `#! group=<g>` line sets the group (GROUPS) of the concepts after it; it may add
`flag=<flag>` (labels.FLAGS, spaces as `_`) when those concepts imply a photo flag (`#! group=nature flag=landscape`).

Layout (state_dir/export/, mirrored to R2 photos/v1/):
  vocab.json  {"version":1,"model":"MobileCLIP-S2","hash":<sha256 of concepts.tsv>,"dim":512,
               "entries":[{"it":[...],"en":[...],"prompt":"...","group":"food"}]}
  vocab.f16   row i = entries[i], 512 float16 little-endian, L2-normalised.
Both are rewritten only when concepts.tsv changes; the upload ledger records `vocab:<hash>`.
"""
from __future__ import annotations

import hashlib
import json
import unicodedata
from dataclasses import dataclass
from pathlib import Path

import numpy as np

CONCEPTS = Path(__file__).with_name("concepts.tsv")
VOCAB_JSON = "vocab.json"
VOCAB_F16 = "vocab.f16"
MODEL = "MobileCLIP-S2"
DIM = 512
BATCH = 256
LEDGER_PREFIX = "vocab:"
# Groups of the app's category browser (manifest `categories[].group`).
GROUPS = ("things", "places", "colors", "types", "events", "activities", "food", "animals", "nature")
DEFAULT_GROUP = "things"


@dataclass(frozen=True)
class Concept:
    it: list[str]
    en: list[str]
    prompt: str
    group: str = DEFAULT_GROUP
    flag: str | None = None  # photo flag these concepts imply (labels.FLAGS), from the group directive

    def entry(self) -> dict:
        """The vocab.json entry."""
        return {"it": self.it, "en": self.en, "prompt": self.prompt, "group": self.group}

    @property
    def label(self) -> str:
        """The English name shown in the app (tag and category name)."""
        return self.en[0]


def norm_term(term: str) -> str:
    """Lower case, accents stripped, outer spaces trimmed: how terms are compared."""
    d = unicodedata.normalize("NFKD", term.strip().lower())
    return "".join(c for c in d if not unicodedata.combining(c))


def parse_concepts(text: str) -> list[Concept]:
    out = []
    from .labels import FLAGS

    group, flag = DEFAULT_GROUP, None
    for n, line in enumerate(text.splitlines(), 1):
        if line.startswith("#!"):
            opts = dict(part.partition("=")[::2] for part in line[2:].split())
            if opts.get("group") not in GROUPS or set(opts) - {"group", "flag"}:
                raise ValueError(f"concepts.tsv riga {n}: gruppo sconosciuto {line!r} (validi: {', '.join(GROUPS)})")
            if "flag" in opts and opts["flag"].replace("_", " ") not in FLAGS:
                raise ValueError(f"concepts.tsv riga {n}: flag sconosciuto {line!r} (validi: {', '.join(FLAGS)})")
            group = opts["group"]
            flag = opts["flag"].replace("_", " ") if "flag" in opts else None
            continue
        if not line.strip() or line.startswith("#"):
            continue
        cols = line.split("\t")
        if len(cols) != 3 or not all(c.strip() for c in cols):
            raise ValueError(f"concepts.tsv riga {n}: servono 3 colonne separate da TAB: {line!r}")
        it, en, prompt = cols
        out.append(Concept([t.strip() for t in it.split("|")], [t.strip() for t in en.split("|")], prompt.strip(), group, flag))
    return out


def load_concepts(path: Path | None = None) -> list[Concept]:
    return parse_concepts(Path(path or CONCEPTS).read_text(encoding="utf-8"))


def default_embed_texts(texts: list[str]) -> np.ndarray:
    """MobileCLIP-S2 text encoder (CPU), shared with the image indexer."""
    from .index_ml import _models

    return _models().embed_texts(texts)


def _embed(texts: list[str], embed_texts) -> np.ndarray:
    parts = []
    for start in range(0, len(texts), BATCH):
        chunk = texts[start:start + BATCH]
        v = np.asarray(embed_texts(chunk), dtype=np.float32)
        if v.shape != (len(chunk), DIM):
            raise ValueError(f"l'encoder di testo ha reso {v.shape}, attesi {(len(chunk), DIM)}")
        parts.append(v)
    mat = np.concatenate(parts) if parts else np.zeros((0, DIM), np.float32)
    norms = np.linalg.norm(mat, axis=1, keepdims=True)
    mat = mat / np.where(norms == 0, 1, norms)
    return mat.astype("<f2")


def current_hash(export_dir: Path) -> str | None:
    """Hash recorded in an existing, complete vocab export (None if missing or inconsistent)."""
    js, f16 = Path(export_dir) / VOCAB_JSON, Path(export_dir) / VOCAB_F16
    try:
        meta = json.loads(js.read_text(encoding="utf-8"))
        if meta.get("model") != MODEL or meta.get("dim") != DIM:
            return None
        if not f16.is_file() or f16.stat().st_size != len(meta["entries"]) * DIM * 2:
            return None
        return meta["hash"]
    except (OSError, ValueError, KeyError, TypeError):
        return None


def export_vocab(export_dir: Path, embed_texts=None, concepts_path: Path | None = None) -> list[Path]:
    """Write vocab.f16 + vocab.json unless they already match concepts.tsv.

    Returns the files written ([vocab.f16, vocab.json]) or [] when nothing changed.
    """
    from .export import _write_atomic

    export_dir = Path(export_dir)
    src = Path(concepts_path or CONCEPTS)
    raw = src.read_bytes()
    h = hashlib.sha256(raw).hexdigest()
    if current_hash(export_dir) == h:
        return []
    concepts = parse_concepts(raw.decode("utf-8"))
    mat = _embed([c.prompt for c in concepts], embed_texts or default_embed_texts)
    meta = {"version": 1, "model": MODEL, "hash": h, "dim": DIM, "entries": [c.entry() for c in concepts]}
    export_dir.mkdir(parents=True, exist_ok=True)
    f16, js = export_dir / VOCAB_F16, export_dir / VOCAB_JSON
    # vocab.json last: it carries the hash, so a half-written export is never taken as current.
    _write_atomic(f16, mat.tobytes())
    _write_atomic(js, json.dumps(meta, ensure_ascii=False, separators=(",", ":")).encode("utf-8"))
    return [f16, js]


def pending_vocab(export_dir: Path, embed_texts=None, concepts_path: Path | None = None) -> list[Path]:
    """Export the vocabulary if needed; return the files still to upload (in upload order):
    both when they changed or were never uploaded, else []."""
    from .export import uploaded_packs

    export_dir = Path(export_dir)
    written = export_vocab(export_dir, embed_texts=embed_texts, concepts_path=concepts_path)
    if written:
        return written
    if LEDGER_PREFIX + (current_hash(export_dir) or "") in uploaded_packs(export_dir):
        return []
    return [export_dir / VOCAB_F16, export_dir / VOCAB_JSON]


def ledger_line(vocab_json: Path) -> str:
    return LEDGER_PREFIX + json.loads(Path(vocab_json).read_text(encoding="utf-8"))["hash"]
