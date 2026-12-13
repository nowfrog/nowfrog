"""Faces: YuNet detection + SFace 128-d features (OpenCV, ONNX), stable incremental clusters.

Cluster ids are permanent: a face joins the closest existing cluster (cosine to its centroid
>= threshold) or opens a new one numbered max+1. Ids are never renumbered, so the names
Andrea gives clusters in the app stay attached when new photos arrive.
"""
from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path

import numpy as np
from PIL import Image

from .models import ensure_models

SCORE_MIN = 0.8
MIN_SIDE = 40
SFACE_COSINE = 0.363


@dataclass
class Face:
    box: tuple[float, float, float, float]  # x, y, w, h as fractions of the image (0-1)
    vec: np.ndarray  # float32[128], L2-normalised


class FaceModel:
    def __init__(self, models_dir: Path):
        import cv2

        try:  # OpenCV's DNN prints "[ WARN ] setPreferableTarget …" when loading the models: errors only
            cv2.utils.logging.setLogLevel(cv2.utils.logging.LOG_LEVEL_ERROR)
        except AttributeError:
            pass
        paths = ensure_models(models_dir)
        self.cv2 = cv2
        self.det = cv2.FaceDetectorYN.create(str(paths["face_detection_yunet_2023mar.onnx"]), "", (320, 320),
                                             SCORE_MIN, 0.3, 5000)
        self.rec = cv2.FaceRecognizerSF.create(str(paths["face_recognition_sface_2021dec.onnx"]), "")

    def detect(self, image: Image.Image) -> list[Face]:
        rgb = np.asarray(image.convert("RGB"))
        bgr = np.ascontiguousarray(rgb[:, :, ::-1])
        h, w = bgr.shape[:2]
        self.det.setInputSize((w, h))
        _, found = self.det.detect(bgr)
        out: list[Face] = []
        if found is None:
            return out
        for row in found:
            x, y, fw, fh = (float(v) for v in row[:4])
            if row[-1] < SCORE_MIN or min(fw, fh) < MIN_SIDE:
                continue
            crop = self.rec.alignCrop(bgr, row)
            feat = self.rec.feature(crop).astype(np.float32).reshape(-1)
            feat /= np.linalg.norm(feat) or 1.0
            box = (max(0.0, x / w), max(0.0, y / h), min(1.0, fw / w), min(1.0, fh / h))
            out.append(Face(box=box, vec=feat))
        return out


def detect_faces(path: Path, models_dir: Path | None = None) -> list[Face]:
    from .config import default_state_dir
    from .index_ml import load_image

    return FaceModel(models_dir or default_state_dir() / "models").detect(load_image(path))


def _unit(v: np.ndarray) -> np.ndarray:
    n = np.linalg.norm(v)
    return v / n if n else v


def assign_clusters(store, threshold: float = SFACE_COSINE) -> None:
    """Give every face without a cluster one; existing assignments are never changed."""
    ids, cents, counts = [], [], []
    for c in store.all_clusters():
        ids.append(c["cluster"])
        cents.append(np.frombuffer(c["centroid"], dtype="<f4").copy())
        counts.append(c["n"])
    C = np.array(cents, dtype=np.float32).reshape(-1, 128)
    next_id = (max(ids) if ids else 0) + 1
    for face in store.unclustered_faces():
        v = np.frombuffer(face["vec"], dtype="<f4")
        best = -1
        if len(ids):
            sims = C @ v
            best = int(np.argmax(sims))
            if sims[best] < threshold:
                best = -1
        if best >= 0:
            n = counts[best]
            C[best] = _unit(C[best] * n + v)
            counts[best] = n + 1
            cid = ids[best]
        else:
            cid = next_id
            next_id += 1
            ids.append(cid)
            counts.append(1)
            C = np.vstack([C, v[None, :]])
            best = len(ids) - 1
        store.set_face_cluster(face["face_id"], cid)
        store.put_cluster(cid, C[best], counts[best])
    store.db.commit()
