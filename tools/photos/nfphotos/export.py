"""Export for the app: immutable thumbnail packs + manifest.json + embeddings.f16.

Layout (state_dir/export/, mirrored to R2 photos/v1/):
  packs/pNNNN.bin  concatenated JPEG thumbnails (long side 400, q75). A pack holds at most
                   500 photos; every export starts a new pack for the photos it adds. The bytes of a
                   photo in use never change, so packs are cacheable forever; those of photos deleted
                   more than 30 days ago are blanked (see restored.py).
  manifest.json    every photo, newest first, with its pack/off/len byte range, and `cam`/`lens`
                   (camera "<Make> <Model>", lens model) when the file says; labels (see labels.py)
                   `tags` [{"t","s"}] best first, `colors` [name], `flags` [name], each omitted when
                   empty; top-level `categories` [{"t","n","cover","group"}] for labels on >= 2 photos.
                   `edit` {"metaVersion", "render"} on photos edited in the app (see edits.py): the metaVersion
                   applied to the file, and the render's file name in .nowfrog/edits/ when it exists (the thumbnail
                   then shows the render). Omitted for photos without an edit.
  embeddings.f16   row i = photo i of the manifest, 512 float16 little-endian.
  vocab.f16/.json  search vocabulary (see vocab.py), rewritten only when concepts.tsv changes.
"""
from __future__ import annotations

import io
import json
import os
import re
import time
from datetime import datetime, timezone
from pathlib import Path

import numpy as np

from .camera import read_camera, video_camera
from . import ui
from .config import Config
from .dates import probe
from .driveread import NotReady, Reader, readable
from .edits import render_paths
from .index_ml import load_image, video_frame
from .labels import categories, load_vocab, update_labels, update_visual
from .restored import wipe_thumbs
from .similar import groups as similar_groups
from .store import DAMAGED, Store
from .vocab import pending_vocab

THUMB_SIDE = 400
THUMB_QUALITY = 75
PACK_SIZE = 500
EMB_DIM = 512
UPLOADED = "uploaded.txt"


def make_thumb(path: Path, kind: str, reader: Reader) -> bytes:
    im = reader.video(path, video_frame)[1] if kind == "video" else load_image(reader.open(path), side=THUMB_SIDE * 2)
    im.thumbnail((THUMB_SIDE, THUMB_SIDE))
    buf = io.BytesIO()
    im.save(buf, "JPEG", quality=THUMB_QUALITY, optimize=True)
    return buf.getvalue()


def _write_atomic(path: Path, data: bytes) -> None:
    tmp = path.with_name(path.name + ".tmp")
    tmp.write_bytes(data)
    for wait in (0.5, 1, 2, 4, None):  # an antivirus or another program may hold the file for a moment
        try:
            os.replace(tmp, path)
            return
        except PermissionError:
            if wait is None:
                raise
            time.sleep(wait)


def uploaded_packs(export_dir: Path) -> set[str]:
    f = export_dir / UPLOADED
    return set(f.read_text(encoding="utf-8").split()) if f.exists() else set()


def _new_packs(cfg: Config, store: Store, pack_size: int, reader: Reader) -> None:
    todo = store.without_thumb()
    with ui.bar(len(todo)) as bar:
        _write_packs(cfg, store, pack_size, reader, todo, bar)


def _write_packs(cfg: Config, store: Store, pack_size: int, reader: Reader, todo: list[dict], bar: ui.Bar) -> None:
    if not todo:
        return
    packs_dir = cfg.export_dir / "packs"
    packs_dir.mkdir(parents=True, exist_ok=True)
    # Never a number used before (the photos of the last packs may all be deleted): the phone has those packs cached.
    n = max([store.max_pack_number(), *(int(p[1:5]) for p in {*uploaded_packs(cfg.export_dir), *(f.name for f in packs_dir.glob("p*.bin"))}
                                        if re.fullmatch(r"p\d{4}\.bin", p))])
    renders = render_paths(cfg, store)
    for start in range(0, len(todo), pack_size):
        rows = todo[start:start + pack_size]
        buf = bytearray()
        entries = []
        for r in bar.over(rows, lambda r: Path(r["rel_path"]).name):
            render = renders.get(r["id"])  # edited in the app: the thumbnail shows the edit
            try:
                t = make_thumb(render, "photo", reader) if render \
                    else make_thumb(cfg.root / r["rel_path"], r["kind"], reader)
            except NotReady as e:
                ui.note(f"thumbnail to retry: {r['rel_path']} ({e})")
                continue
            except Exception as e:
                ui.note(f"thumbnail failed: {r['rel_path']} ({e})")
                continue
            entries.append((r["id"], len(buf), len(t)))
            buf += t
        if not entries:
            continue
        n += 1
        name = f"p{n:04d}.bin"
        _write_atomic(packs_dir / name, bytes(buf))
        store.add_thumbs(name, entries)


def _new_cameras(cfg: Config, store: Store, reader: Reader) -> None:
    """Camera/lens for photos not read yet (new ones, or all of them once on a database from before).
    A file Drive does not deliver is left for the next run."""
    rows = []
    for r in ui.track(store.without_camera(), lambda r: Path(r["rel_path"]).name):
        path = cfg.root / r["rel_path"]
        if r["kind"] == "video":
            info = probe(path)
            if not readable(info) and r["indexed"] != DAMAGED:
                continue
            cam, lens = video_camera(info), None
        else:
            try:
                cam, lens = read_camera(reader.open(path), r["kind"])
            except NotReady:
                continue
        rows.append((r["id"], cam, lens))
        if len(rows) >= 500:
            store.save_cameras(rows)
            rows = []
    if rows:
        store.save_cameras(rows)


def build_manifest(store: Store, concepts=()) -> tuple[dict, list[str]]:
    photos = sorted(store.all_photos(), key=lambda r: (r["taken"] or "", r["rel_path"]), reverse=True)
    faces_by_photo: dict[str, list] = {}
    best_face: dict[int, tuple[float, str]] = {}
    for f in store.all_faces():
        if f["cluster"] is None:
            continue
        faces_by_photo.setdefault(f["photo_id"], []).append(
            {"c": f["cluster"], "b": [round(f[k], 4) for k in ("x", "y", "w", "h")]})
        area = f["w"] * f["h"]
        if f["cluster"] not in best_face or area > best_face[f["cluster"]][0]:
            best_face[f["cluster"]] = (area, f["photo_id"])
    edits = store.manifest_edits()
    out = []
    ids = []
    for r in photos:
        th = store.thumb(r["id"])
        e = {"id": r["id"], "path": r["rel_path"], "taken": r["taken"], "kind": r["kind"],
             "w": r["w"], "h": r["h"],
             "pack": th["pack"] if th else None, "off": th["off"] if th else 0, "len": th["len"] if th else 0}
        pl = store.place(r["id"])
        if pl:
            if pl["place"]:
                e["place"] = pl["place"]
            e["gps"] = [round(pl["lat"], 5), round(pl["lon"], 5)]
        cam = store.camera(r["id"])
        if cam and cam[0]:
            e["cam"] = cam[0]
        if cam and cam[1]:
            e["lens"] = cam[1]
        text = store.ocr_text(r["id"])
        if text:
            e["text"] = text
        e["faces"] = faces_by_photo.get(r["id"], [])
        lab = store.labels(r["id"])
        if lab:
            if lab["tags"]:
                e["tags"] = [{"t": t, "s": s} for t, s in lab["tags"]]
            if lab["colors"]:
                e["colors"] = lab["colors"]
            if lab["flags"]:
                e["flags"] = lab["flags"]
        if r["id"] in edits:
            e["edit"] = edits[r["id"]]
        if r["kind"] == "video":
            v = store.visual(r["id"])
            if v and v["duration"]:
                e["dur"] = round(v["duration"], 1)  # seconds: the app's Wrapped counts minutes of video
        out.append(e)
        ids.append(r["id"])
    clusters = [{"c": c["cluster"], "n": c["n"], "cover": best_face.get(c["cluster"], (0, None))[1]}
                for c in store.all_clusters() if c["n"] > 0]  # n = 0: every photo of it was deleted
    shares = {}
    for e in out:
        if e.get("colors"):
            v = store.visual(e["id"])
            shares[e["id"]] = dict(v["colors"]) if v else {}
    manifest = {"version": 1, "generated": datetime.now(timezone.utc).isoformat(timespec="seconds"),
                "photos": out, "clusters": clusters, "categories": categories(out, list(concepts), shares)}
    merged = store.merged()
    if merged:
        manifest["merged"] = merged  # deleted copy -> the photo that stands for it: the app moves favorites and albums
    return manifest, ids


def export(cfg: Config, store: Store, pack_size: int = PACK_SIZE, *, embed_texts=None,
           concepts_path: Path | None = None, stats: dict | None = None) -> list[Path]:
    """Write new packs, the manifest, embeddings and (when needed) the search vocabulary.
    Returns files to upload, in upload order: packs not yet uploaded first, then embeddings.f16,
    vocab.f16 + vocab.json (only if changed or never uploaded), manifest.json last.
    embed_texts: text encoder for the vocabulary (default: the real MobileCLIP-S2).
    stats, when given, receives "labelled" (photos with tags) and "colored" (photos with colours)."""
    cfg.export_dir.mkdir(parents=True, exist_ok=True)
    reader = Reader()
    ui.phase("Making thumbnails")
    _new_packs(cfg, store, pack_size, reader)
    ui.phase("Reading camera and lens")
    _new_cameras(cfg, store, reader)
    ui.phase("Working out colours and categories")
    try:
        vocab = pending_vocab(cfg.export_dir, embed_texts=embed_texts, concepts_path=concepts_path)
    except Exception as e:  # the photos still get published; the vocabulary is retried next run
        ui.note(f"search vocabulary not updated: {e}")
        vocab = []
    update_visual(cfg, store)
    update_labels(cfg, store, embed_texts=embed_texts, concepts_path=concepts_path)
    concepts, _ = load_vocab(cfg.export_dir, concepts_path)
    manifest, ids = build_manifest(store, concepts)
    similar = similar_groups(cfg, store)
    if similar:
        manifest["similar"] = similar  # [[best, others…]…]: the app's Duplicates screen
    if stats is not None:
        stats["labelled"] = sum(1 for p in manifest["photos"] if p.get("tags"))
        stats["colored"] = sum(1 for p in manifest["photos"] if p.get("colors"))
    mat = np.zeros((len(ids), EMB_DIM), dtype="<f2")
    for i, pid in enumerate(ids):
        v = store.embedding(pid)
        if v is not None:
            mat[i] = v
    emb = cfg.export_dir / "embeddings.f16"
    man = cfg.export_dir / "manifest.json"
    _write_atomic(emb, mat.tobytes())
    _write_atomic(man, json.dumps(manifest, ensure_ascii=False, separators=(",", ":")).encode("utf-8"))
    wipe_thumbs(cfg, store, cfg.export_dir / UPLOADED)
    done = uploaded_packs(cfg.export_dir)
    packs = sorted(p for p in (cfg.export_dir / "packs").glob("p*.bin") if p.name not in done) \
        if (cfg.export_dir / "packs").is_dir() else []
    return [*packs, emb, *vocab, man]
