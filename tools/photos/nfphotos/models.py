"""Model files fetched once into state_dir/models (never committed)."""
from __future__ import annotations

import sys
import urllib.request
from pathlib import Path
from typing import Callable

_ZOO = "https://github.com/opencv/opencv_zoo/raw/main/models"
FACE_MODELS = {
    "face_detection_yunet_2023mar.onnx": f"{_ZOO}/face_detection_yunet/face_detection_yunet_2023mar.onnx",
    "face_recognition_sface_2021dec.onnx": f"{_ZOO}/face_recognition_sface/face_recognition_sface_2021dec.onnx",
}


def progress_line(done: int, total: int) -> str:
    mb = 2 ** 20
    if total > 0:
        return f"  {done / mb:.1f} / {total / mb:.1f} MB ({done * 100 // total}%)"
    return f"  {done / mb:.1f} MB"


def _fetch(url: str, dst: Path) -> None:
    tmp = dst.with_suffix(dst.suffix + ".part")
    req = urllib.request.Request(url, headers={"User-Agent": "nfphotos"})
    with urllib.request.urlopen(req, timeout=120) as r, tmp.open("wb") as f:
        total = int(r.headers.get("Content-Length") or 0)
        done = 0
        for chunk in iter(lambda: r.read(1 << 16), b""):
            f.write(chunk)
            done += len(chunk)
            print("\r" + progress_line(done, total), end="", flush=True)
        print(flush=True)
    if tmp.stat().st_size < 10_000:
        tmp.unlink()
        raise RuntimeError(f"download too small, not a model: {url}")
    tmp.replace(dst)


def ensure_models(models_dir: Path, fetch: Callable[[str, Path], None] = _fetch) -> dict[str, Path]:
    models_dir = Path(models_dir)
    models_dir.mkdir(parents=True, exist_ok=True)
    out = {}
    for name, url in FACE_MODELS.items():
        dst = models_dir / name
        if not dst.exists():
            print(f"Scarico {name}…", flush=True)
            fetch(url, dst)
        out[name] = dst
    return out


def prefetch_ml(models_dir: Path) -> None:
    """Fetch the CLIP and OCR weights now (installer), not in the middle of the first run.
    They land in the state folder's caches (index_ml sets HF_HOME/TORCH_HOME); already there -> no download."""
    from .index_ml import RealModels

    print("Modello per riconoscere i concetti (MobileCLIP-S2): scarico o verifico…", flush=True)
    RealModels(models_dir)._load_clip()
    print("Modelli per leggere il testo nelle foto (RapidOCR): scarico o verifico…", flush=True)
    from rapidocr import RapidOCR

    RapidOCR()
    print("Modelli pronti.", file=sys.stdout, flush=True)
