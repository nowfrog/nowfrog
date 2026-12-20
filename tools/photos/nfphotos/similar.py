"""Near duplicates: shots of the same scene taken within seconds (bursts, retries), for the app's Duplicates screen.

Not copies (see copies.py): these are different pictures, so nothing here deletes anything. The manifest lists the
groups, the proposed best first, and Andrea chooses on the phone.
"""
from __future__ import annotations

import io
from datetime import datetime

import numpy as np
from PIL import Image

from .config import Config
from .copies import _unit
from .store import Store

ALIKE = 0.94  # checked on real pairs: at 0.90 other people and other views get in
WITHIN = 30  # seconds from the shot before
# These look alike whatever they say.
NOT_SCENES = {"screenshot", "document", "receipt", "text"}


def sharpness(im: Image.Image) -> float:
    """How crisp the crispest parts are (a blurred background must not count against a sharp subject)."""
    a = np.asarray(im.convert("L"), dtype=np.float32)
    if min(a.shape) < 27:
        return 0.0
    lap = a[:-2, 1:-1] + a[2:, 1:-1] + a[1:-1, :-2] + a[1:-1, 2:] - 4 * a[1:-1, 1:-1]
    h, w = lap.shape[0] // 25, lap.shape[1] // 25
    tiles = lap[:h * 25, :w * 25].reshape(h, 25, w, 25).transpose(0, 2, 1, 3).reshape(h * w, -1)
    return float(np.percentile(tiles.var(axis=1), 90))


def _thumb_sharpness(cfg: Config, store: Store, pid: str) -> float:
    t = store.thumb(pid)
    if not t:
        return 0.0
    try:
        with open(cfg.export_dir / "packs" / t["pack"], "rb") as f:
            f.seek(t["off"])
            with Image.open(io.BytesIO(f.read(t["len"]))) as im:
                return sharpness(im)
    except (OSError, SyntaxError, ValueError):
        return 0.0


def _scene(store: Store, r: dict) -> bool:
    lab = store.labels(r["id"])
    return not (lab and NOT_SCENES & set(lab["flags"] or ()))


def groups(cfg: Config, store: Store) -> list[list[str]]:
    """Ids of each group, the proposed best first and the others in the order they were taken; newest group first."""
    rows = []
    for r in sorted(store.all_photos(), key=lambda r: (r["taken"] or "", r["rel_path"])):
        if r["kind"] != "photo" or r["indexed"] != 1 or not r["taken"] or not (r["w"] and r["h"]) or not _scene(store, r):
            continue
        v = store.embedding(r["id"])
        if v is not None:
            rows.append((r, datetime.fromisoformat(r["taken"][:19]), _unit(v)))
    found, cur = [], []
    for row in rows:
        r, at, v = row
        if cur and (at - cur[-1][1]).total_seconds() <= WITHIN and (r["w"] > r["h"]) == (cur[0][0]["w"] > cur[0][0]["h"]) \
                and all(float(v @ o[2]) >= ALIKE for o in cur):  # like every one, so a group can't drift to another scene
            cur.append(row)
            continue
        found.append(cur)
        cur = [row]
    found.append(cur)
    edited = set(store.manifest_edits())
    out = []
    for g in reversed(found):
        if len(g) < 2:
            continue
        photos = [r for r, _, _ in g]
        most = max(r["w"] * r["h"] for r in photos)

        def worth(r):  # an edited photo was already chosen once; then full size, then the sharpest
            return (r["id"] in edited, r["w"] * r["h"] >= most * 0.8, _thumb_sharpness(cfg, store, r["id"]))

        best = max(photos, key=worth)
        out.append([best["id"], *(r["id"] for r in photos if r is not best)])
    return out
