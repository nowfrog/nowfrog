"""Local indexing on the CPU: concept embeddings (MobileCLIP-S2), OCR text, place name.

Nothing leaves the PC here. Model weights are cached under the state folder.
"""
from __future__ import annotations

import io
import os
import re
import subprocess
from pathlib import Path

import numpy as np
from PIL import Image, ImageOps

from . import ui
from .config import Config, default_state_dir
from .convert import read_gps
from .dates import _heif_registered, ffmpeg_exe, is_video, probe
from .driveread import NotReady, Reader
from .store import Store

# Keep every model cache in the state folder (not scattered over C:).
os.environ.setdefault("HF_HOME", str(default_state_dir() / "hf"))
os.environ.setdefault("TORCH_HOME", str(default_state_dir() / "torch"))

CLIP_MODEL = ("MobileCLIP-S2", "datacompdr")
BATCH = 32
WORK_SIDE = 1600  # long side used for OCR/faces; CLIP resizes further


def load_image(path: Path | io.BytesIO, side: int = WORK_SIDE) -> Image.Image:
    _heif_registered()
    with Image.open(path) as im:
        if im.format == "JPEG":
            im.draft("RGB", (side, side))
        im = ImageOps.exif_transpose(im)
        im = im.convert("RGB")
    im.thumbnail((side, side))
    return im


def video_frame(path: Path, at: float = 1.0) -> Image.Image:
    for t in (at, 0.0):
        r = subprocess.run([ffmpeg_exe(), "-v", "error", "-ss", str(t), "-i", str(path), "-frames:v", "1",
                            "-f", "image2pipe", "-vcodec", "png", "-"], capture_output=True, timeout=120)
        if r.stdout:
            im = Image.open(io.BytesIO(r.stdout)).convert("RGB")
            im.thumbnail((WORK_SIDE, WORK_SIDE))
            return im
    raise ValueError(f"nessun fotogramma da {path.name}")


_ISO6709 = re.compile(r"(?:location(?:\.ISO6709)?|location-eng)\s*:\s*([+-]\d+(?:\.\d+)?)([+-]\d+(?:\.\d+)?)")


def video_gps(info: str) -> tuple[float, float] | None:
    m = _ISO6709.search(info)
    if not m:
        return None
    lat, lon = float(m.group(1)), float(m.group(2))
    return None if (lat == 0 and lon == 0) else (lat, lon)



def quiet_ocr_logs() -> None:
    """RapidOCR logs a coloured WARNING for every photo without text: keep only its errors."""
    import logging

    log = logging.getLogger("RapidOCR")
    log.setLevel(logging.ERROR)
    for h in log.handlers:
        h.setLevel(logging.ERROR)

class Geocoder:
    """Nearest GeoNames town (cities1000, shipped with reverse_geocoder), offline.

    Distances are measured on the sphere: reverse_geocoder's own query uses raw lat/lon
    degrees, which picks Castelmola over Taormina for a photo in Taormina.
    """

    def __init__(self):
        import csv

        import reverse_geocoder
        from scipy.spatial import cKDTree

        path = Path(reverse_geocoder.__file__).parent / "rg_cities1000.csv"
        with open(path, encoding="utf-8") as f:
            rows = list(csv.DictReader(f))
        self.names = [f"{r['name']}, {r['cc']}" for r in rows]
        lat = np.radians([float(r["lat"]) for r in rows])
        lon = np.radians([float(r["lon"]) for r in rows])
        self.tree = cKDTree(self._xyz(lat, lon))

    @staticmethod
    def _xyz(lat, lon):
        return np.column_stack([np.cos(lat) * np.cos(lon), np.cos(lat) * np.sin(lon), np.sin(lat)])

    def name(self, lat: float, lon: float) -> str:
        _, i = self.tree.query(self._xyz(np.radians([lat]), np.radians([lon]))[0])
        return self.names[int(i)]


class Models:
    """Interface; RealModels loads the real ones lazily, tests inject fakes."""

    def embed_images(self, images: list[Image.Image]) -> np.ndarray: ...
    def embed_text(self, q: str) -> np.ndarray: ...

    def embed_texts(self, texts: list[str]) -> np.ndarray:
        return np.stack([self.embed_text(t) for t in texts]) if texts else np.zeros((0, 512), np.float16)

    def ocr(self, image: Image.Image) -> str: ...
    def place(self, lat: float, lon: float) -> str: ...
    def faces(self, image: Image.Image) -> list: return []


class RealModels(Models):
    def __init__(self, models_dir: Path | None = None):
        self.models_dir = Path(models_dir) if models_dir else default_state_dir() / "models"
        self._clip = self._ocr = self._geo = self._faces = None

    # concepts
    def _load_clip(self):
        if self._clip is None:
            import open_clip
            import torch

            torch.set_num_threads(max(1, os.cpu_count() or 1))
            model, _, preprocess = open_clip.create_model_and_transforms(*CLIP_MODEL)
            model.eval()
            try:
                from timm.utils.model import reparameterize_model

                model = reparameterize_model(model)
            except Exception:
                pass
            self._clip = (model, preprocess, open_clip.get_tokenizer(CLIP_MODEL[0]), torch)
        return self._clip

    def embed_images(self, images):
        model, preprocess, _, torch = self._load_clip()
        with torch.no_grad():
            x = torch.stack([preprocess(im) for im in images])
            v = model.encode_image(x)
            v = v / v.norm(dim=-1, keepdim=True)
        return v.numpy().astype(np.float16)

    def embed_text(self, q):
        model, _, tokenizer, torch = self._load_clip()
        with torch.no_grad():
            v = model.encode_text(tokenizer([q]))
            v = v / v.norm(dim=-1, keepdim=True)
        return v.numpy().astype(np.float16)[0]

    def embed_texts(self, texts):
        model, _, tokenizer, torch = self._load_clip()
        with torch.no_grad():
            v = model.encode_text(tokenizer(list(texts)))
            v = v / v.norm(dim=-1, keepdim=True)
        return v.numpy().astype(np.float16)

    # text in the photo
    def ocr(self, image):
        if self._ocr is None:
            from rapidocr import RapidOCR

            quiet_ocr_logs()
            self._ocr = RapidOCR()
            quiet_ocr_logs()  # the constructor resets the level from its config
        res = self._ocr(np.asarray(image))
        txts = getattr(res, "txts", None) or ()
        scores = getattr(res, "scores", None) or [1.0] * len(txts)
        return " ".join(t for t, s in zip(txts, scores) if s >= 0.5).strip()

    # place
    def place(self, lat, lon):
        if self._geo is None:
            self._geo = Geocoder()
        return self._geo.name(lat, lon)

    # faces (Task 6)
    def faces(self, image):
        if self._faces is None:
            from .faces import FaceModel

            self._faces = FaceModel(self.models_dir)
        return self._faces.detect(image)


_default: RealModels | None = None


def _models() -> RealModels:
    global _default
    if _default is None:
        _default = RealModels()
    return _default


def embed_images(paths: list[Path]) -> np.ndarray:
    return _models().embed_images([video_frame(p) if is_video(p) else load_image(p) for p in paths])


def embed_text(q: str) -> np.ndarray:
    return _models().embed_text(q)


def ocr_text(path: Path) -> str:
    return _models().ocr(load_image(path))


def place_name(lat: float, lon: float) -> str:
    return _models().place(lat, lon)


def index_pending(cfg: Config, store: Store, models: Models | None = None, batch: int = BATCH) -> int:
    """Index every photo not yet indexed. Returns how many were indexed successfully."""
    from .edits import render_paths

    models = models or RealModels(cfg.models_dir)
    store.requeue_unread()
    reader = Reader()
    todo = store.unindexed()
    renders = render_paths(cfg, store) if todo else {}
    with ui.bar(len(todo)) as bar:
        done = _index(cfg, store, models, batch, reader, todo, renders, bar)
    from .faces import assign_clusters

    assign_clusters(store)
    name_places(store, models)
    return done


def _index(cfg: Config, store: Store, models: Models, batch: int, reader: Reader, todo: list[dict], renders: dict,
           bar: ui.Bar) -> int:
    done = 0
    for start in range(0, len(todo), batch):
        rows = todo[start:start + batch]
        items = []
        for r in rows:
            bar.show(f"leggo {Path(r['rel_path']).name}")
            path = cfg.root / r["rel_path"]
            render = renders.get(r["id"])  # edited in the app: its pixels are the render's, its place the file's
            try:
                if r["kind"] == "video":
                    if render:
                        info, im = probe(path), load_image(reader.open(render))
                    else:
                        info, im = reader.video(path, video_frame)
                    items.append((r, im, video_gps(info)))
                else:
                    data = reader.open(path)
                    im = load_image(reader.open(render) if render else data)
                    data.seek(0)
                    items.append((r, im, read_gps(data)))
            except (NotReady, MemoryError, subprocess.TimeoutExpired) as e:
                ui.note(f"da riprovare: {r['rel_path']} ({e})")
                bar.step()
            except Exception as e:
                ui.note(f"foto rovinata: {r['rel_path']} ({e})")
                store.mark_damaged(r["id"])
                bar.step()
        if not items:
            continue
        if not start:
            bar.show("preparo i modelli (la prima volta ci vuole un po')")
        vecs = models.embed_images([im for _, im, _ in items])
        for (r, im, gps), vec in zip(items, vecs):
            bar.show(f"analizzo {Path(r['rel_path']).name}")
            try:
                text = models.ocr(im)
                place = models.place(*gps) if gps else None
                faces = models.faces(im)
                if faces:
                    store.save_faces(r["id"], faces, commit=False)
                store.save_index(r["id"], vec, text, gps, place)
                done += 1
            except Exception as e:
                store.db.rollback()
                ui.note(f"errore indice, da riprovare: {r['rel_path']} ({e})")
            bar.step()
    return done


def name_places(store: Store, models: Models) -> int:
    """Place names for positions an edit wrote (stored without a name). Returns how many were named."""
    n = 0
    for p in store.unnamed_places():
        try:
            store.name_place(p["id"], models.place(p["lat"], p["lon"]))
            n += 1
        except Exception as e:
            ui.note(f"luogo non trovato: {p['lat']:.4f}, {p['lon']:.4f} ({e})")
    return n
