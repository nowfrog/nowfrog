"""Per-photo labels for browsing and search, computed on the PC from what the index already has.

- tags: vocabulary concepts that clearly fit the photo. Scores come from the existing image embeddings
  (no image is embedded again) against the concept prompts' text vectors, calibrated twice:
  * per photo, against a background of generic prompts ("a photo", "an image", …): a concept must beat
    what any photo scores for "a photo of something" (margin M);
  * per concept, against the library: M is compared with the concept's own "absent" level (a low
    quantile of its margins over all photos, shrunk towards the global level when the library is small),
    so concepts whose prompt resembles every photo ("team", "person") need a much higher margin than
    rare, specific ones ("beach").
  A concept is a tag when it stands out for the concept (z) and is close to the photo's best concept
  (window), or stands out very strongly. At most MAX_TAGS per photo, score 0..1 (0.5 at the threshold).
- colors: dominant colours from the thumbnail's pixels (k-means in Lab, centroids named with an English
  palette, shades of one name merged), at most 3 with a share >= 12 %.
- flags: selfie, screenshot, document, receipt, portrait, landscape, night, black and white, food,
  animal, text, short video — from tags, pixels, OCR text, faces, camera lens and video length.

Every name is English (tags are the concepts' first English term). Index databases from before the switch
stored Italian colour names in `visual`: they are read through `english_color` and rewritten in English by
`update_labels`, so nothing is computed again from the images.
"""
from __future__ import annotations

import re
import unicodedata
from dataclasses import dataclass, field

import numpy as np
from PIL import Image

from .vocab import Concept

# ---- colours ------------------------------------------------------------------------------------

# Reference shades per name (sRGB). Neutrals (low chroma) are named by lightness instead.
PALETTE: dict[str, list[tuple[int, int, int]]] = {
    "red": [(205, 25, 30), (150, 20, 25), (230, 60, 50), (120, 15, 25)],
    "orange": [(245, 140, 25), (220, 100, 20), (250, 170, 80)],
    "yellow": [(245, 225, 40), (250, 240, 120), (225, 190, 30)],
    "green": [(40, 150, 50), (90, 170, 60), (30, 90, 40), (150, 190, 90), (100, 120, 50), (60, 110, 70)],
    "turquoise": [(50, 190, 180), (40, 150, 150), (120, 215, 205)],
    "light blue": [(130, 185, 235), (170, 210, 240), (80, 150, 210), (100, 160, 190)],
    "blue": [(25, 50, 160), (20, 30, 90), (50, 90, 200), (40, 60, 110)],
    "purple": [(120, 50, 165), (90, 40, 110), (170, 130, 200), (140, 70, 140)],
    "pink": [(245, 165, 190), (230, 120, 160), (250, 200, 210), (220, 40, 150)],
    "brown": [(115, 70, 35), (90, 55, 35), (150, 100, 60), (70, 45, 30), (160, 110, 80)],
    "beige": [(225, 205, 165), (200, 180, 140), (235, 220, 195), (210, 175, 150)],
}
NEUTRAL_CHROMA = 9.0
COLOR_NAMES = (*PALETTE, "white", "gray", "black")
MAX_COLORS = 3
MIN_COLOR_SHARE = 0.12
NEUTRALS = ("white", "gray", "black")
# Italian names written by runs before the switch to English (index.db `visual`, old labels).
ITALIAN_COLORS = {"rosso": "red", "arancione": "orange", "giallo": "yellow", "verde": "green", "turchese": "turquoise",
                  "azzurro": "light blue", "blu": "blue", "viola": "purple", "rosa": "pink", "marrone": "brown",
                  "beige": "beige", "bianco": "white", "grigio": "gray", "nero": "black"}


def english_color(name: str) -> str:
    """A stored colour name in English (Italian names of earlier runs translated, others unchanged)."""
    return ITALIAN_COLORS.get(name, name)
# Grey skies, stone and dark clothes are in most photos: a neutral is named only when it fills much of the photo.
MIN_NEUTRAL_SHARE = 0.4


def rgb_to_lab(rgb: np.ndarray) -> np.ndarray:
    """sRGB (0..255, shape (..., 3)) to CIE Lab (D65)."""
    c = np.asarray(rgb, dtype=np.float64) / 255.0
    c = np.where(c <= 0.04045, c / 12.92, ((c + 0.055) / 1.055) ** 2.4)
    m = np.array([[0.4124564, 0.3575761, 0.1804375],
                  [0.2126729, 0.7151522, 0.0721750],
                  [0.0193339, 0.1191920, 0.9503041]])
    xyz = c @ m.T / np.array([0.95047, 1.0, 1.08883])
    f = np.where(xyz > 216 / 24389, np.cbrt(xyz), (24389 / 27 * xyz + 16) / 116)
    return np.stack([116 * f[..., 1] - 16, 500 * (f[..., 0] - f[..., 1]), 200 * (f[..., 1] - f[..., 2])], axis=-1)


_REF_NAMES = [n for n, shades in PALETTE.items() for _ in shades]
_REF_LAB = rgb_to_lab(np.array([s for shades in PALETTE.values() for s in shades]))


def _name_lab(lab: np.ndarray) -> list[str]:
    lab = np.atleast_2d(lab)
    chroma = np.hypot(lab[:, 1], lab[:, 2])
    d = ((lab[:, None, :] - _REF_LAB[None, :, :]) ** 2).sum(-1)
    near = d.argmin(1)
    out = []
    for L, C, j in zip(lab[:, 0], chroma, near):
        if C < NEUTRAL_CHROMA:
            out.append("white" if L >= 88 else "black" if L <= 20 else "gray")
        else:
            out.append(_REF_NAMES[j])
    return out


def color_name(rgb) -> str:
    return _name_lab(rgb_to_lab(np.asarray(rgb, dtype=np.float64)))[0]


def _pixels(image: Image.Image, side: int = 64) -> np.ndarray:
    im = image.convert("RGB")
    im.thumbnail((side, side))
    return np.asarray(im, dtype=np.float64).reshape(-1, 3)


def _kmeans(x: np.ndarray, k: int, iters: int = 15, seed: int = 0) -> tuple[np.ndarray, np.ndarray]:
    """Deterministic k-means (k-means++ init). Returns (centroids, assignment)."""
    rng = np.random.default_rng(seed)
    k = min(k, len(np.unique(x, axis=0)))
    cent = [x[rng.integers(len(x))]]
    for _ in range(1, k):
        d = np.min(((x[:, None, :] - np.array(cent)[None]) ** 2).sum(-1), axis=1)
        if d.sum() == 0:
            break
        cent.append(x[rng.choice(len(x), p=d / d.sum())])
    c = np.array(cent)
    for _ in range(iters):
        a = ((x[:, None, :] - c[None]) ** 2).sum(-1).argmin(1)
        new = np.array([x[a == i].mean(0) if np.any(a == i) else c[i] for i in range(len(c))])
        if np.allclose(new, c):
            break
        c = new
    a = ((x[:, None, :] - c[None]) ** 2).sum(-1).argmin(1)
    return c, a


def dominant_colors(image: Image.Image, k: int = 8) -> list[tuple[str, float]]:
    """[(name, share)] most first: at most MAX_COLORS names with share >= MIN_COLOR_SHARE
    (MIN_NEUTRAL_SHARE for white/gray/black)."""
    lab = rgb_to_lab(_pixels(image))
    if len(lab) == 0:
        return []
    cent, a = _kmeans(lab, k)
    names = _name_lab(cent)
    share: dict[str, float] = {}
    for i, n in enumerate(names):
        share[n] = share.get(n, 0.0) + float(np.mean(a == i))
    return pick_colors(share.items())


def pick_colors(shares) -> list[tuple[str, float]]:
    """The colours worth naming from (name, share) pairs: thresholds, most first, at most MAX_COLORS.
    Also applied to the colours stored by an earlier run, so the thresholds can change without
    re-reading the thumbnails. Italian names of earlier runs come out in English."""
    got = sorted(((english_color(n), float(s)) for n, s in shares if s >= (MIN_NEUTRAL_SHARE if n in NEUTRALS else MIN_COLOR_SHARE)),
                 key=lambda t: (-t[1], t[0]))
    return [(n, round(s, 2)) for n, s in got[:MAX_COLORS]]


@dataclass
class Visual:
    colors: list[tuple[str, float]]
    bw: bool
    luma: float  # mean lightness 0..1


BW_CHROMA = 10.0
BW_MAX_COLORED = 0.02


def visual_features(image: Image.Image) -> Visual:
    lab = rgb_to_lab(_pixels(image, side=96))
    chroma = np.hypot(lab[:, 1], lab[:, 2])
    bw = bool(np.mean(chroma > BW_CHROMA) < BW_MAX_COLORED)
    return Visual(dominant_colors(image), bw, round(float(lab[:, 0].mean() / 100), 3))


# ---- concept tags -------------------------------------------------------------------------------

# Generic prompts: what any photo scores for "a photo" (the per-photo background).
BACKGROUND_PROMPTS = (
    "a photo", "a picture", "an image", "a photo of something", "a photo of an object", "a photo of a thing",
    "a snapshot", "a photo of a scene", "a random photo", "a photo of stuff",
)
LOGIT_SCALE = 100.0
MAX_TAGS = 15


@dataclass(frozen=True)
class TagParams:
    floor: float = 0.01  # minimum margin over the background
    absent_q: float = 0.2  # quantile taken as the concept's "absent" level
    low_q: float = 0.05  # with absent_q, gives the spread
    z_min: float = 3.0  # stand out for the concept…
    window: float = 0.03  # …and be this close to the photo's best concept with at least top_floor margin,
    top_floor: float = 0.035
    z_strong: float = 8.0  # …or stand out this much
    sd_min: float = 0.008
    prior_n: float = 10.0  # library size at which the concept's own statistics weigh half
    z_scale: float = 3.0  # score = 1 - 0.5·exp(-(z - z_min)/z_scale)
    z_parent: float = 2.0  # a tag brings a concept named in its Italian name ("spiaggia" in "bambini in spiaggia") at this z
    max_tags: int = MAX_TAGS


def _unit(m: np.ndarray) -> np.ndarray:
    m = np.asarray(m, dtype=np.float32)
    n = np.linalg.norm(m, axis=-1, keepdims=True)
    return m / np.where(n == 0, 1, n)


def margins(E: np.ndarray, V: np.ndarray, B: np.ndarray) -> np.ndarray:
    """Concept similarity minus the photo's background level (soft maximum over the generic prompts)."""
    S = _unit(E) @ _unit(V).T
    if len(B):
        SB = (_unit(E) @ _unit(B).T).astype(np.float64) * LOGIT_SCALE
        top = SB.max(1, keepdims=True)
        bg = (top + np.log(np.exp(SB - top).mean(1, keepdims=True))) / LOGIT_SCALE
        S = S - bg.astype(np.float32)
    return S


def parent_concepts(concepts: list[Concept]) -> list[list[int]]:
    """Per concept: the concepts one of whose Italian terms is a run of whole words of its Italian name
    ("bambini in spiaggia" -> spiaggia, bambino), colours excluded (they come from the pixels).
    Deliberately Italian (as tuned on the real library): English compounds name unrelated things
    ("hot dog" -> dog, "sea lion" -> lion), and the tags stay the same concepts as before the switch."""
    terms: dict[str, set[int]] = {}
    for q, c in enumerate(concepts):
        if c.group == "colors":
            continue
        for t in c.it:
            k = _norm(t)
            if len(k) >= 3:
                terms.setdefault(k, set()).add(q)
    out = []
    for j, c in enumerate(concepts):
        words = _norm(c.it[0]).split()
        found: set[int] = set()
        for a in range(len(words)):
            for b in range(a + 1, len(words) + 1):
                if b - a < len(words):
                    found |= terms.get(" ".join(words[a:b]), set())
        found.discard(j)
        out.append(sorted(found))
    return out


def concept_tags(E: np.ndarray, V: np.ndarray, B: np.ndarray, params: TagParams = TagParams(),
                 parents: list[list[int]] | None = None) -> list[list[tuple[int, float]]]:
    """Per photo: [(concept index, score 0..1, 2 decimals)], best first. With `parents`
    (from parent_concepts), a tag also brings its parent concepts that are likely enough
    (z >= z_parent), scored like the tag."""
    n, C = len(E), len(V)
    if n == 0:
        return []
    if C == 0:
        return [[] for _ in range(n)]
    p = params
    M = margins(E, V, B)
    base_c = np.quantile(M, p.absent_q, axis=0)
    sd_c = (base_c - np.quantile(M, p.low_q, axis=0)) / 0.8
    base_g = float(np.quantile(M, p.absent_q))
    sd_g = float((base_g - np.quantile(M, p.low_q)) / 0.8)
    w = n / (n + p.prior_n)
    base = w * base_c + (1 - w) * base_g
    sd = np.maximum(w * sd_c + (1 - w) * sd_g, p.sd_min)
    Z = (M - base) / sd
    top = M.max(1, keepdims=True)
    near_top = (M >= top - p.window) & (M >= p.top_floor)
    ok = (M >= p.floor) & (Z >= p.z_min) & (near_top | (Z >= p.z_strong))
    out = []
    for i in range(n):
        idx = np.flatnonzero(ok[i])
        idx = idx[np.lexsort((-M[i, idx], -Z[i, idx]))][:p.max_tags]
        got = {int(j): round(max(0.01, 1 - 0.5 * float(np.exp(-(Z[i, j] - p.z_min) / p.z_scale))), 2) for j in idx}
        if parents:
            for j in list(got):
                for q in parents[j]:
                    if q not in got and Z[i, q] >= p.z_parent and M[i, q] >= p.floor:
                        got[q] = got[j]
        ranked = sorted(got.items(), key=lambda x: (-x[1], -float(Z[i, x[0]])))
        out.append(ranked[:p.max_tags])
    return out


# ---- flags --------------------------------------------------------------------------------------

FLAGS = ("selfie", "screenshot", "document", "receipt", "portrait", "landscape", "night", "black and white", "food",
         "animal", "text", "short video")
# Category group of each flag in the manifest.
FLAG_GROUPS = {f: "types" for f in FLAGS} | {"food": "food", "animal": "animals", "landscape": "nature",
                                             "night": "nature"}
# Flag names written by runs before the switch to English.
ITALIAN_FLAGS = {"selfie": "selfie", "screenshot": "screenshot", "documento": "document", "scontrino": "receipt",
                 "ritratto": "portrait", "paesaggio": "landscape", "notte": "night", "bianco e nero": "black and white",
                 "cibo": "food", "animale": "animal", "testo": "text", "video breve": "short video"}
# Vocabulary concepts (by any term, English or Italian) that set a flag; concepts can also carry a flag from
# concepts.tsv (`#! group=… flag=…`).
FLAG_CONCEPTS: dict[str, set[str]] = {
    "selfie": {"selfie", "mirror selfie", "group selfie"},
    "screenshot": {"screenshot", "chat screenshot", "phone home screen", "lock screen", "tweet screenshot"},
    "document": {"document", "identity card", "id card", "passport", "driving license", "tax code card", "health card",
                 "invoice", "contract", "certificate", "utility bill", "payslip", "form", "prescription",
                 "medical report", "diploma"},
    "receipt": {"receipt"},
    "portrait": {"portrait", "close-up face"},
    "landscape": {"landscape", "panorama"},
    "night": {"night", "starry sky", "night photography", "milky way", "sea at night"},
}
FLAG_FROM_GROUP = {"food": "food", "animals": "animal"}
SHORT_VIDEO_S = 15.0
PORTRAIT_FACE_AREA = 0.04
LANDSCAPE_MAX_FACE_AREA = 0.01
NIGHT_LUMA = 0.18
# Italian receipts first (the library's), plus the English words of receipts from abroad.
RECEIPT_WORDS = ("totale", "contanti", "iva", "scontrino", "documento commerciale", "resto", "importo", "pagamento",
                 "bancomat", "subtotale", "euro", "eur", "total", "subtotal", "cash", "vat", "receipt", "change due")


def english_flag(name: str) -> str:
    """A stored flag name in English (Italian names of earlier runs translated, others unchanged)."""
    return ITALIAN_FLAGS.get(name, name)


@dataclass
class PhotoFacts:
    kind: str
    path: str
    cam: str | None
    lens: str | None
    text: str
    faces: list[tuple[float, float, float, float]]
    taken: str | None
    concepts: list[int]  # tagged concept indices (before flag/colour names are removed)
    visual: Visual | None
    duration: float | None = None
    extra: dict = field(default_factory=dict)


def _norm(s: str) -> str:
    d = unicodedata.normalize("NFKD", (s or "").lower())
    return " ".join(re.split(r"[^0-9a-z]+", "".join(c for c in d if not unicodedata.combining(c)))).strip()


def has_text(text: str) -> bool:
    words = [w for w in re.split(r"[^\w]+", text or "") if len(re.sub(r"[^A-Za-zÀ-ÿ]", "", w)) >= 3]
    return len(re.sub(r"[\W_]", "", text or "")) >= 10 and len(words) >= 2


def is_receipt_text(text: str) -> bool:
    t = f" {_norm(text)} "
    return sum(1 for w in RECEIPT_WORDS if f" {w} " in t) >= 2


def _hour(taken: str | None) -> int | None:
    try:
        return int(taken[11:13]) if taken and len(taken) >= 13 else None
    except ValueError:
        return None


def photo_flags(f: PhotoFacts, concepts: list[Concept]) -> list[str]:
    tagged = [concepts[i] for i in f.concepts]
    names = {_norm(t) for c in tagged for t in (*c.it, *c.en)}
    hinted = {getattr(c, "flag", None) for c in tagged}
    groups = {c.group for c in tagged}

    def by_concept(flag: str) -> bool:
        return flag in hinted or any(_norm(t) in names for t in FLAG_CONCEPTS.get(flag, ()))

    areas = [w * h for _, _, w, h in f.faces]
    lens, ext = (f.lens or "").lower(), f.path.rsplit(".", 1)[-1].lower() if "." in f.path else ""
    hour = _hour(f.taken)
    on = set()
    if "front" in lens or by_concept("selfie"):
        on.add("selfie")
    if f.kind != "video" and not f.cam and (ext == "png" or by_concept("screenshot")):
        on.add("screenshot")
    if by_concept("document"):
        on.add("document")
    if by_concept("receipt") or is_receipt_text(f.text):
        on.add("receipt")
    if by_concept("portrait") or (0 < len(areas) <= 2 and max(areas) >= PORTRAIT_FACE_AREA):
        on.add("portrait")
    if by_concept("landscape") and not any(a >= LANDSCAPE_MAX_FACE_AREA for a in areas):
        on.add("landscape")
    if by_concept("night") or (f.visual is not None and f.visual.luma < NIGHT_LUMA and hour is not None
                               and (hour >= 20 or hour < 6)):
        on.add("night")
    if f.visual is not None and f.visual.bw:
        on.add("black and white")
    for g, flag in FLAG_FROM_GROUP.items():
        if g in groups or by_concept(flag):
            on.add(flag)
    if has_text(f.text):
        on.add("text")
    if f.kind == "video" and f.duration is not None and f.duration <= SHORT_VIDEO_S:
        on.add("short video")
    return [x for x in FLAGS if x in on]


# ---- in the export ------------------------------------------------------------------------------

def _thumb_image(cfg, store, pid: str):
    import io

    th = store.thumb(pid)
    if not th:
        return None
    f = cfg.export_dir / "packs" / th["pack"]
    try:
        with open(f, "rb") as fh:
            fh.seek(th["off"])
            data = fh.read(th["len"])
        im = Image.open(io.BytesIO(data))
        im.load()
        return im.convert("RGB")
    except (OSError, ValueError):
        return None


def update_visual(cfg, store, progress=None) -> int:
    """Colours/black-and-white/brightness from each new thumbnail, and the length of new videos.
    Photos whose thumbnail is not there yet are left for the next run."""
    import sys

    from .dates import probe, video_duration
    from .driveread import readable

    rows, done = [], 0
    for r in store.without_visual():
        im = _thumb_image(cfg, store, r["id"])
        if im is None:
            continue
        v = visual_features(im)
        dur = None
        if r["kind"] == "video":
            path = cfg.root / r["rel_path"]
            info = probe(path)
            if not readable(info):  # Drive did not deliver it: next run
                print(f"  durata da riprovare: {r['rel_path']}", file=sys.stderr, flush=True)
                continue
            dur = video_duration(path, info)
        rows.append((r["id"], v.colors, v.bw, v.luma, dur))
        if len(rows) >= 200:
            store.save_visual(rows)
            done += len(rows)
            rows = []
    if rows:
        store.save_visual(rows)
        done += len(rows)
    return done


def load_vocab(export_dir, concepts_path=None) -> tuple[list[Concept], np.ndarray]:
    """The exported vocabulary (vocab.json + vocab.f16) as concepts and vectors. Flags implied by a
    concepts.tsv directive are taken from concepts.tsv when it is the file the export was made from."""
    import hashlib
    import json
    from pathlib import Path

    from .vocab import CONCEPTS, DIM, VOCAB_F16, VOCAB_JSON, current_hash, parse_concepts

    export_dir = Path(export_dir)
    h = current_hash(export_dir)
    if not h:
        return [], np.zeros((0, DIM), np.float32)
    meta = json.loads((export_dir / VOCAB_JSON).read_text(encoding="utf-8"))
    V = np.frombuffer((export_dir / VOCAB_F16).read_bytes(), dtype="<f2").reshape(-1, DIM).astype(np.float32)
    src = Path(concepts_path or CONCEPTS)
    try:
        raw = src.read_bytes()
        if hashlib.sha256(raw).hexdigest() == h:
            return parse_concepts(raw.decode("utf-8")), V
    except OSError:
        pass
    return [Concept(e["it"], e["en"], e["prompt"], e.get("group", "things")) for e in meta["entries"]], V


# Named landmarks and towns ("Empire State Building", "Taormina Greek theatre"): the image model guesses them from
# look-alikes (any Manhattan tower), and the photo's place already comes from GPS. They stay in the vocabulary for
# search, but never become tags or categories. Generic kinds of place that happen to be capitalised stay labels.
GENERIC_CAPITALISED_PLACES = frozenset({
    "Greek temple", "Romanesque church", "Gothic cathedral", "Arab-Norman church", "Orthodox church", "Roman villa",
    "Roman baths", "Art Nouveau villa", "Japanese restaurant", "Chinese restaurant", "Turkish bath", "TV studio",
    "Chinatown",
})
NAMED_OUTSIDE_PLACES = frozenset({"Riace Bronzes"})


def is_named_place(c) -> bool:
    label = c.label
    if label in NAMED_OUTSIDE_PLACES:
        return True
    return c.group == "places" and label[:1].isupper() and label not in GENERIC_CAPITALISED_PLACES


def update_labels(cfg, store, embed_texts=None, concepts_path=None, params: TagParams = TagParams()) -> int:
    """Recompute every photo's tags, colours and flags (cheap: matrix products over stored vectors).
    Returns how many photos have at least one label."""
    import sys

    concepts, V = load_vocab(cfg.export_dir, concepts_path)
    store.rename_visual_colors(ITALIAN_COLORS)  # index.db from before the switch to English: once, in place
    photos = store.all_photos()
    with_vec = [(r, store.embedding(r["id"])) for r in photos]
    rows_e = [(r, v) for r, v in with_vec if v is not None and r["indexed"] == 1]
    tags_of: dict[str, list[tuple[int, float]]] = {}
    if rows_e and len(V):
        try:
            if embed_texts is None:
                from .vocab import default_embed_texts as embed_texts
            B = store.text_vecs(list(BACKGROUND_PROMPTS), embed_texts)
        except Exception as e:  # no text model: compare with the concepts only
            print(f"  sfondo per le etichette non calcolato: {e}", file=sys.stderr, flush=True)
            B = np.zeros((0, V.shape[1]), np.float32)
        E = np.stack([v.astype(np.float32) for _, v in rows_e])
        for (r, _), t in zip(rows_e, concept_tags(E, V, B, params, parents=parent_concepts(concepts))):
            tags_of[r["id"]] = t
    hidden = set(FLAGS) | set(COLOR_NAMES)
    faces: dict[str, list] = {}
    for f in store.all_faces():
        faces.setdefault(f["photo_id"], []).append((f["x"], f["y"], f["w"], f["h"]))
    out, labelled = [], 0
    for r in photos:
        pid = r["id"]
        tagged = tags_of.get(pid, [])
        vis = store.visual(pid)
        visual = Visual(pick_colors(vis["colors"]), vis["bw"], vis["luma"]) if vis else None
        cam = store.camera(pid) or (None, None)
        facts = PhotoFacts(kind=r["kind"], path=r["rel_path"], cam=cam[0], lens=cam[1], text=store.ocr_text(pid) or "",
                           faces=faces.get(pid, []), taken=r["taken"], concepts=[i for i, _ in tagged], visual=visual,
                           duration=vis["duration"] if vis else None)
        flags = photo_flags(facts, concepts)
        tags = [[concepts[i].label, s] for i, s in tagged
                if concepts[i].label not in hidden and not is_named_place(concepts[i])]
        colors = [n for n, _ in visual.colors] if visual else []
        out.append((pid, tags, colors, flags))
        labelled += bool(tags or colors or flags)
    store.replace_labels(out)
    return labelled


def categories(photos: list[dict], concepts: list[Concept], color_share: dict[str, dict[str, float]],
               min_n: int = 2) -> list[dict]:
    """Every tag, colour and flag carried by at least min_n photos: {t, n, cover, group}, most photos first.
    photos: manifest entries (newest first). The cover is the photo where the label fits best (tag score,
    colour share), the newest one for flags."""
    group_of = {c.label: c.group for c in concepts}
    acc: dict[str, dict] = {}

    def add(t: str, group: str, pid: str, strength: float) -> None:
        a = acc.setdefault(t, {"t": t, "n": 0, "cover": pid, "group": group, "_best": strength})
        a["n"] += 1
        if strength > a["_best"]:
            a["cover"], a["_best"] = pid, strength

    for p in photos:
        for t in p.get("tags", []):
            add(t["t"], group_of.get(t["t"], "things"), p["id"], t["s"])
        for c in p.get("colors", []):
            add(c, "colors", p["id"], color_share.get(p["id"], {}).get(c, 0.0))
        for f in p.get("flags", []):
            add(f, FLAG_GROUPS.get(f, "types"), p["id"], 0.0)
    cats = [{k: v for k, v in a.items() if k != "_best"} for a in acc.values() if a["n"] >= min_n]
    return sorted(cats, key=lambda c: (-c["n"], c["t"]))
