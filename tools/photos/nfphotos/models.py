"""Model files fetched once into state_dir/models (never committed)."""
from __future__ import annotations

import shutil
import urllib.request
from pathlib import Path
from typing import Callable

_ZOO = "https://github.com/opencv/opencv_zoo/raw/main/models"
FACE_MODELS = {
    "face_detection_yunet_2023mar.onnx": f"{_ZOO}/face_detection_yunet/face_detection_yunet_2023mar.onnx",
    "face_recognition_sface_2021dec.onnx": f"{_ZOO}/face_recognition_sface/face_recognition_sface_2021dec.onnx",
}


def _fetch(url: str, dst: Path) -> None:
    tmp = dst.with_suffix(dst.suffix + ".part")
    req = urllib.request.Request(url, headers={"User-Agent": "nfphotos"})
    with urllib.request.urlopen(req, timeout=120) as r, tmp.open("wb") as f:
        shutil.copyfileobj(r, f)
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
