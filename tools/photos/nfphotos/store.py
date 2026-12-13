"""Local SQLite state (index.db in the state folder; never in the repo)."""
from __future__ import annotations

import json
import sqlite3
from pathlib import Path

import numpy as np

SCHEMA = """
CREATE TABLE IF NOT EXISTS photos(
  id TEXT PRIMARY KEY,          -- sha256[:16] of the final file
  src_hash TEXT UNIQUE,         -- sha256 of the file as dropped (HEIC before conversion)
  rel_path TEXT,                -- relative to the root: "YYYY/<name>" or "Senza data/<name>"
  taken TEXT,                   -- ISO local time, NULL when no capture date
  kind TEXT,                    -- photo | video
  w INT, h INT,
  indexed INT DEFAULT 0,
  exported INT DEFAULT 0
);
CREATE TABLE IF NOT EXISTS embeddings(id TEXT PRIMARY KEY, vec BLOB);  -- float16[512], L2-normalised
CREATE TABLE IF NOT EXISTS ocr(id TEXT PRIMARY KEY, text TEXT);
CREATE TABLE IF NOT EXISTS places(id TEXT PRIMARY KEY, lat REAL, lon REAL, place TEXT);
CREATE TABLE IF NOT EXISTS faces(
  face_id INTEGER PRIMARY KEY AUTOINCREMENT, photo_id TEXT,
  x REAL, y REAL, w REAL, h REAL,  -- 0-1 of the displayed image
  vec BLOB,                        -- float32[128] SFace, L2-normalised
  cluster INT                      -- NULL until assigned; never renumbered
);
CREATE INDEX IF NOT EXISTS faces_photo ON faces(photo_id);
CREATE TABLE IF NOT EXISTS clusters(cluster INTEGER PRIMARY KEY, centroid BLOB, n INT);
CREATE TABLE IF NOT EXISTS thumbs(id TEXT PRIMARY KEY, pack TEXT, off INT, len INT);
-- Camera device, read at export (a row with NULLs = read, nothing found).
CREATE TABLE IF NOT EXISTS cameras(id TEXT PRIMARY KEY, cam TEXT, lens TEXT);
-- Pixels and length, read once from the thumbnail / video (colors: JSON [[name, share]]).
CREATE TABLE IF NOT EXISTS visual(id TEXT PRIMARY KEY, colors TEXT, bw INT, luma REAL, duration REAL);
-- Labels, recomputed at every export (JSON: tags [[label, score]], colors [name], flags [name]).
CREATE TABLE IF NOT EXISTS labels(id TEXT PRIMARY KEY, tags TEXT, colors TEXT, flags TEXT);
-- Text-encoder vectors of fixed prompts (the labels' background), float16[512].
CREATE TABLE IF NOT EXISTS textvecs(prompt TEXT PRIMARY KEY, vec BLOB);
-- Journal: written before a move, cleared after the photos row is committed.
CREATE TABLE IF NOT EXISTS pending(
  src TEXT PRIMARY KEY, rel_path TEXT, src_hash TEXT, id TEXT, taken TEXT, kind TEXT,
  w INT, h INT, converted INT, live TEXT
);
"""

PHOTO_COLS = ("id", "src_hash", "rel_path", "taken", "kind", "w", "h")


class Store:
    def __init__(self, path: Path | str, readonly: bool = False):
        self.path = path
        if str(path) == ":memory:":
            self.db = sqlite3.connect(":memory:")
        elif readonly:
            self.db = sqlite3.connect(f"file:{Path(path).as_posix()}?mode=ro", uri=True)
        else:
            Path(path).parent.mkdir(parents=True, exist_ok=True)
            self.db = sqlite3.connect(str(path))
        self.db.row_factory = sqlite3.Row
        if not readonly:
            self.db.executescript(SCHEMA)
            self.db.commit()

    def __enter__(self) -> "Store":
        return self

    def __exit__(self, *exc) -> None:
        self.close()

    def close(self) -> None:
        self.db.close()

    # photos
    def known(self, sha: str) -> bool:
        r = self.db.execute("SELECT 1 FROM photos WHERE src_hash=? OR id=? LIMIT 1", (sha, sha[:16])).fetchone()
        return r is not None

    def find(self, sha: str) -> dict | None:
        r = self.db.execute("SELECT * FROM photos WHERE src_hash=? OR id=? LIMIT 1", (sha, sha[:16])).fetchone()
        return dict(r) if r else None

    def delete_photo(self, pid: str) -> None:
        """Forget a photo and everything indexed for it (faces keep their cluster ids elsewhere)."""
        for t in ("photos", "embeddings", "ocr", "places", "thumbs", "cameras", "visual", "labels"):
            self.db.execute(f"DELETE FROM {t} WHERE id=?", (pid,))
        self.db.execute("DELETE FROM faces WHERE photo_id=?", (pid,))
        self.db.commit()

    def add_photo(self, row: dict) -> None:
        self.db.execute(
            f"INSERT INTO photos({','.join(PHOTO_COLS)}) VALUES({','.join('?' * len(PHOTO_COLS))})",
            tuple(row[c] for c in PHOTO_COLS),
        )
        self.db.execute("DELETE FROM pending WHERE src=?", (row.get("src", ""),))
        self.db.commit()

    def all_photos(self) -> list[dict]:
        return [dict(r) for r in self.db.execute("SELECT * FROM photos ORDER BY rel_path")]

    def names_in(self, rel_dir: str) -> set[str]:
        like = rel_dir.rstrip("/") + "/%"
        return {r[0].rsplit("/", 1)[-1] for r in self.db.execute("SELECT rel_path FROM photos WHERE rel_path LIKE ?", (like,))}

    # index (indexed: 0 = to do, 1 = done, -1 = failed, not retried)
    def unindexed(self) -> list[dict]:
        return [dict(r) for r in self.db.execute("SELECT * FROM photos WHERE indexed=0 ORDER BY rel_path")]

    def save_index(self, pid: str, vec: np.ndarray, text: str, gps: tuple[float, float] | None,
                   place: str | None, commit: bool = True) -> None:
        db = self.db
        db.execute("INSERT OR REPLACE INTO embeddings(id, vec) VALUES(?,?)",
                   (pid, np.asarray(vec, dtype="<f2").tobytes()))
        db.execute("INSERT OR REPLACE INTO ocr(id, text) VALUES(?,?)", (pid, text or ""))
        if gps:
            db.execute("INSERT OR REPLACE INTO places(id, lat, lon, place) VALUES(?,?,?,?)", (pid, gps[0], gps[1], place))
        db.execute("UPDATE photos SET indexed=1 WHERE id=?", (pid,))
        if commit:
            db.commit()

    def mark_failed(self, pid: str) -> None:
        self.db.execute("UPDATE photos SET indexed=-1 WHERE id=?", (pid,))
        self.db.commit()

    def embedding(self, pid: str) -> np.ndarray | None:
        r = self.db.execute("SELECT vec FROM embeddings WHERE id=?", (pid,)).fetchone()
        return np.frombuffer(r[0], dtype="<f2") if r else None

    def ocr_text(self, pid: str) -> str | None:
        r = self.db.execute("SELECT text FROM ocr WHERE id=?", (pid,)).fetchone()
        return r[0] if r else None

    def place(self, pid: str) -> dict | None:
        r = self.db.execute("SELECT lat, lon, place FROM places WHERE id=?", (pid,)).fetchone()
        return dict(r) if r else None

    # faces
    def save_faces(self, photo_id: str, faces: list, commit: bool = True) -> None:
        for f in faces:
            x, y, w, h = f.box
            self.db.execute("INSERT INTO faces(photo_id, x, y, w, h, vec) VALUES(?,?,?,?,?,?)",
                            (photo_id, x, y, w, h, np.asarray(f.vec, dtype="<f4").tobytes()))
        if commit:
            self.db.commit()

    def all_faces(self) -> list[dict]:
        return [dict(r) for r in self.db.execute("SELECT * FROM faces ORDER BY face_id")]

    def unclustered_faces(self) -> list[dict]:
        return [dict(r) for r in self.db.execute("SELECT face_id, vec FROM faces WHERE cluster IS NULL ORDER BY face_id")]

    def set_face_cluster(self, face_id: int, cluster: int) -> None:
        self.db.execute("UPDATE faces SET cluster=? WHERE face_id=?", (cluster, face_id))

    def put_cluster(self, cluster: int, centroid: np.ndarray, n: int) -> None:
        self.db.execute("INSERT OR REPLACE INTO clusters(cluster, centroid, n) VALUES(?,?,?)",
                        (cluster, np.asarray(centroid, dtype="<f4").tobytes(), n))

    def recount_clusters(self) -> None:
        """Every cluster's n = its faces now (after photos left the index); ids and centroids stay."""
        self.db.execute("UPDATE clusters SET n = (SELECT COUNT(*) FROM faces f WHERE f.cluster = clusters.cluster)")
        self.db.commit()

    def all_clusters(self) -> list[dict]:
        return [dict(r) for r in self.db.execute("SELECT * FROM clusters ORDER BY cluster")]

    # thumbnails
    def without_thumb(self) -> list[dict]:
        return [dict(r) for r in self.db.execute(
            "SELECT p.* FROM photos p LEFT JOIN thumbs t ON t.id = p.id WHERE t.id IS NULL "
            "ORDER BY p.taken IS NULL, p.taken, p.rel_path")]

    def max_pack_number(self) -> int:
        r = self.db.execute("SELECT MAX(CAST(SUBSTR(pack, 2, 4) AS INTEGER)) FROM thumbs").fetchone()
        return r[0] or 0

    def add_thumbs(self, pack: str, entries: list[tuple[str, int, int]]) -> None:
        self.db.executemany("INSERT OR REPLACE INTO thumbs(id, pack, off, len) VALUES(?,?,?,?)",
                            [(pid, pack, off, n) for pid, off, n in entries])
        self.db.executemany("UPDATE photos SET exported=1 WHERE id=?", [(pid,) for pid, _, _ in entries])
        self.db.commit()

    def thumb(self, pid: str) -> dict | None:
        r = self.db.execute("SELECT pack, off, len FROM thumbs WHERE id=?", (pid,)).fetchone()
        return dict(r) if r else None

    # cameras
    def without_camera(self) -> list[dict]:
        return [dict(r) for r in self.db.execute(
            "SELECT p.* FROM photos p LEFT JOIN cameras c ON c.id = p.id WHERE c.id IS NULL ORDER BY p.rel_path")]

    def save_cameras(self, rows: list[tuple[str, str | None, str | None]]) -> None:
        self.db.executemany("INSERT OR REPLACE INTO cameras(id, cam, lens) VALUES(?,?,?)", rows)
        self.db.commit()

    def camera(self, pid: str) -> tuple[str | None, str | None] | None:
        r = self.db.execute("SELECT cam, lens FROM cameras WHERE id=?", (pid,)).fetchone()
        return (r[0], r[1]) if r else None

    # pixels (colours, black and white, brightness) and video length
    def without_visual(self) -> list[dict]:
        return [dict(r) for r in self.db.execute(
            "SELECT p.* FROM photos p LEFT JOIN visual v ON v.id = p.id WHERE v.id IS NULL ORDER BY p.rel_path")]

    def save_visual(self, rows: list[tuple[str, list, bool, float, float | None]]) -> None:
        self.db.executemany("INSERT OR REPLACE INTO visual(id, colors, bw, luma, duration) VALUES(?,?,?,?,?)",
                            [(pid, json.dumps(colors), int(bw), luma, dur) for pid, colors, bw, luma, dur in rows])
        self.db.commit()

    def visual(self, pid: str) -> dict | None:
        r = self.db.execute("SELECT colors, bw, luma, duration FROM visual WHERE id=?", (pid,)).fetchone()
        if not r:
            return None
        return {"colors": [tuple(c) for c in json.loads(r[0] or "[]")], "bw": bool(r[1]), "luma": r[2], "duration": r[3]}

    def rename_visual_colors(self, names: dict[str, str]) -> int:
        """Rename stored colour names (old -> new), keeping the shares. Returns the rows changed."""
        rows = []
        for pid, raw in self.db.execute("SELECT id, colors FROM visual").fetchall():
            colors = json.loads(raw or "[]")
            if any(c and c[0] in names for c in colors):
                rows.append((json.dumps([[names.get(c[0], c[0]), *c[1:]] for c in colors]), pid))
        if rows:
            self.db.executemany("UPDATE visual SET colors=? WHERE id=?", rows)
            self.db.commit()
        return len(rows)

    # labels
    def replace_labels(self, rows: list[tuple[str, list, list, list]]) -> None:
        self.db.execute("DELETE FROM labels")
        self.db.executemany("INSERT INTO labels(id, tags, colors, flags) VALUES(?,?,?,?)",
                            [(pid, json.dumps(t, ensure_ascii=False), json.dumps(c, ensure_ascii=False),
                              json.dumps(f, ensure_ascii=False)) for pid, t, c, f in rows])
        self.db.commit()

    def labels(self, pid: str) -> dict | None:
        r = self.db.execute("SELECT tags, colors, flags FROM labels WHERE id=?", (pid,)).fetchone()
        if not r:
            return None
        return {"tags": [tuple(t) for t in json.loads(r[0])], "colors": json.loads(r[1]), "flags": json.loads(r[2])}

    def text_vecs(self, prompts: list[str], embed_texts) -> np.ndarray:
        """Vectors of fixed prompts, embedded once and remembered (rows L2-normalised, float32)."""
        have = {r[0]: np.frombuffer(r[1], dtype="<f2") for r in self.db.execute(
            f"SELECT prompt, vec FROM textvecs WHERE prompt IN ({','.join('?' * len(prompts))})", prompts)}
        missing = [p for p in prompts if p not in have]
        if missing:
            v = np.asarray(embed_texts(missing), dtype=np.float32)
            v = v / np.where((n := np.linalg.norm(v, axis=1, keepdims=True)) == 0, 1, n)
            for p, row in zip(missing, v):
                have[p] = row.astype("<f2")
                self.db.execute("INSERT OR REPLACE INTO textvecs(prompt, vec) VALUES(?,?)", (p, row.astype("<f2").tobytes()))
            self.db.commit()
        return np.stack([have[p].astype(np.float32) for p in prompts]) if prompts else np.zeros((0, 512), np.float32)

    # journal
    def add_pending(self, row: dict) -> None:
        cols = ("src", "rel_path", "src_hash", "id", "taken", "kind", "w", "h", "converted", "live")
        self.db.execute(
            f"INSERT OR REPLACE INTO pending({','.join(cols)}) VALUES({','.join('?' * len(cols))})",
            tuple(row.get(c) for c in cols),
        )
        self.db.commit()

    def pending(self) -> list[dict]:
        return [dict(r) for r in self.db.execute("SELECT * FROM pending")]

    def drop_pending(self, src: str) -> None:
        self.db.execute("DELETE FROM pending WHERE src=?", (src,))
        self.db.commit()
