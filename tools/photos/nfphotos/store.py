"""Local SQLite state (index.db in the state folder; never in the repo)."""
from __future__ import annotations

import json
import sqlite3
from datetime import datetime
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
-- Photo edits made in the app (.nowfrog/edits/<id>.json in the library), see edits.py. The photo keeps its id
-- (sha256[:16] of the file as first filed) when an edit rewrites or renames its file.
CREATE TABLE IF NOT EXISTS edits(
  id TEXT PRIMARY KEY,
  json_meta INT,                 -- metaVersion of the app's json now
  applied_meta INT DEFAULT -1,   -- metaVersion applied to the file (-1: none yet)
  rotate INT DEFAULT 0,          -- rotation applied to the file, clockwise degrees
  render TEXT,                   -- the app's full-size render in .nowfrog/edits/, when it exists
  pix_sig TEXT,                  -- what the thumbnail and index were made from (NULL: the original as filed)
  orig_rel TEXT, orig_taken TEXT,  -- path and date before the first edit
  pristine TEXT,                 -- untouched copy of the original in .nowfrog/originals/ (NULL: file never changed)
  pristine_hash TEXT,            -- its sha256[:16]
  file_hash TEXT,                -- sha256[:16] of the library file as last written (NULL: the original)
  moving_rel TEXT, moving_hash TEXT, moving_old TEXT  -- journal of a file replacement in progress
);
-- Copies deleted (see copies.py): the photo that took each one's place, and pairs compared and found different.
CREATE TABLE IF NOT EXISTS merged(old TEXT PRIMARY KEY, id TEXT);
-- Photos deleted in the app, kept 30 days in case they come back (see restored.py): the photos row and the thumbnail.
CREATE TABLE IF NOT EXISTS gone(id TEXT PRIMARY KEY, at TEXT, row TEXT, pack TEXT, off INT, len INT);
CREATE TABLE IF NOT EXISTS different(a TEXT, b TEXT, PRIMARY KEY(a, b));
-- Atlas (see atlas.py): the administrative units a photo's position falls in, assigned offline. lat/lon are the
-- position it was assigned from and build the boundaries' build (both change -> assigned again). NULL ids: not
-- found (at sea, or the country's units could not be fetched yet).
CREATE TABLE IF NOT EXISTS atlas(id TEXT PRIMARY KEY, lat REAL, lon REAL, build TEXT,
  country TEXT, region TEXT, province TEXT, unit TEXT);
"""

EDIT_COLS = ("json_meta", "applied_meta", "rotate", "render", "pix_sig", "orig_rel", "orig_taken", "pristine",
             "pristine_hash", "file_hash", "moving_rel", "moving_hash", "moving_old")

PHOTO_COLS = ("id", "src_hash", "rel_path", "taken", "kind", "w", "h")


DAMAGED = -2  # photos.indexed of a file that was read in full and does not open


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
        self.has_gone = self.db.execute(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='gone'").fetchone() is not None
        self.has_edits = self.db.execute(
            "SELECT 1 FROM sqlite_master WHERE type='table' AND name='edits'").fetchone() is not None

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
        """The photo filed from this content, or whose library file (rewritten by an edit) has this content."""
        r = self.db.execute("SELECT * FROM photos WHERE src_hash=? OR id=? LIMIT 1", (sha, sha[:16])).fetchone()
        if r is None and self.has_edits:
            r = self.db.execute("SELECT p.* FROM photos p JOIN edits e ON e.id = p.id WHERE e.file_hash=? LIMIT 1",
                                (sha[:16],)).fetchone()
        return dict(r) if r else None

    def file_ids(self, pid: str) -> set[str]:
        """sha256[:16] values the photo's library file may have: its id, or the hash of its edited file."""
        out = {pid}
        if self.has_edits:
            r = self.db.execute("SELECT file_hash FROM edits WHERE id=?", (pid,)).fetchone()
            if r and r[0]:
                out.add(r[0])
        return out

    def photo(self, pid: str) -> dict | None:
        r = self.db.execute("SELECT * FROM photos WHERE id=?", (pid,)).fetchone()
        return dict(r) if r else None

    def delete_photo(self, pid: str) -> None:
        """Forget a photo and everything indexed for it (faces keep their cluster ids elsewhere)."""
        for t in ("photos", "embeddings", "ocr", "places", "thumbs", "cameras", "visual", "labels", "atlas"):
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

    def taken_at(self, taken: str, kind: str = "photo") -> list[dict]:
        """Photos (or videos) taken in that second, the damaged ones aside."""
        return [dict(r) for r in self.db.execute(
            "SELECT * FROM photos WHERE kind=? AND indexed<>? AND substr(taken, 1, 19)=? ORDER BY rel_path",
            (kind, DAMAGED, taken[:19]))]

    # deleted in the app
    def add_gone(self, row: dict, at: datetime) -> None:
        th = self.thumb(row["id"]) or {"pack": None, "off": None, "len": None}
        self.db.execute("INSERT OR REPLACE INTO gone(id, at, row, pack, off, len) VALUES(?,?,?,?,?,?)",
                        (row["id"], at.isoformat(timespec="seconds"), json.dumps({c: row[c] for c in PHOTO_COLS}),
                         th["pack"], th["off"], th["len"]))
        self.db.commit()

    def gone(self) -> list[dict]:
        """The photos rows as they were."""
        if not self.has_gone:
            return []
        return [json.loads(r[0]) for r in self.db.execute("SELECT row FROM gone ORDER BY id")]

    def drop_gone(self, pid: str) -> None:
        self.db.execute("DELETE FROM gone WHERE id=?", (pid,))
        self.db.commit()

    def drop_gone_before(self, at: datetime) -> None:
        self.db.execute("DELETE FROM gone WHERE at<?", (at.isoformat(timespec="seconds"),))
        self.db.commit()

    def thumb_ranges(self) -> list[tuple[str, int, int]]:
        """Bytes of the packs in use, by photos of the library and by those deleted less than 30 days ago."""
        return [tuple(r) for r in self.db.execute(
            "SELECT pack, off, len FROM thumbs UNION ALL SELECT pack, off, len FROM gone WHERE pack IS NOT NULL")]

    # copies
    def add_merged(self, old: str, keep: str) -> None:
        """`keep` took the place of `old`; its position too, when `keep` has none."""
        self.db.execute("INSERT OR REPLACE INTO merged(old, id) VALUES(?,?)", (old, keep))
        self.db.execute("INSERT OR IGNORE INTO places(id, lat, lon, place) SELECT ?, lat, lon, place FROM places WHERE id=?",
                        (keep, old))
        self.db.commit()

    def drop_merged(self, old: str) -> None:
        self.db.execute("DELETE FROM merged WHERE old=?", (old,))
        self.db.commit()

    def merged(self) -> dict[str, str]:
        """Deleted copy -> the photo of the library that stands for it now (chains followed)."""
        to = {r[0]: r[1] for r in self.db.execute("SELECT old, id FROM merged")}
        here = {r[0] for r in self.db.execute("SELECT id FROM photos")}
        out = {}
        for old in to:
            cur, seen = old, set()
            while cur not in here and cur in to and cur not in seen:
                seen.add(cur)
                cur = to[cur]
            if old not in here and cur in here:
                out[old] = cur
        return out

    def add_different(self, a: str, b: str) -> None:
        self.db.execute("INSERT OR IGNORE INTO different(a, b) VALUES(?,?)", (min(a, b), max(a, b)))
        self.db.commit()

    def different_pairs(self) -> set[frozenset]:
        return {frozenset(r) for r in self.db.execute("SELECT a, b FROM different")}

    def reset_index(self, pid: str, commit: bool = True) -> None:
        """Index this photo again (its pixels changed): thumbnail, pixels, labels, embedding, text, place, faces."""
        for t in ("embeddings", "ocr", "places", "thumbs", "visual", "labels"):
            self.db.execute(f"DELETE FROM {t} WHERE id=?", (pid,))
        self.db.execute("DELETE FROM faces WHERE photo_id=?", (pid,))
        self.db.execute("UPDATE photos SET indexed=0, exported=0 WHERE id=?", (pid,))
        if commit:
            self.db.commit()

    # edits
    def edit_rows(self) -> dict[str, dict]:
        if not self.has_edits:
            return {}
        return {r["id"]: dict(r) for r in self.db.execute("SELECT * FROM edits")}

    def edit_row(self, pid: str) -> dict | None:
        if not self.has_edits:
            return None
        r = self.db.execute("SELECT * FROM edits WHERE id=?", (pid,)).fetchone()
        return dict(r) if r else None

    def add_edit_row(self, pid: str, orig_rel: str, orig_taken: str | None) -> None:
        self.db.execute("INSERT OR IGNORE INTO edits(id, orig_rel, orig_taken) VALUES(?,?,?)", (pid, orig_rel, orig_taken))
        self.db.commit()

    def update_edit(self, pid: str, **cols) -> None:
        bad = set(cols) - set(EDIT_COLS)
        if bad:
            raise KeyError(bad)
        self.db.execute(f"UPDATE edits SET {', '.join(f'{c}=?' for c in cols)} WHERE id=?", (*cols.values(), pid))
        self.db.commit()

    def delete_edit(self, pid: str) -> None:
        self.db.execute("DELETE FROM edits WHERE id=?", (pid,))
        self.db.commit()

    def update_photo_file(self, pid: str, rel_path: str, taken: str | None, w: int, h: int) -> None:
        self.db.execute("UPDATE photos SET rel_path=?, taken=?, w=?, h=? WHERE id=?", (rel_path, taken, w, h, pid))
        self.db.commit()

    def renders(self) -> dict[str, str]:
        """id -> render file name, for photos whose thumbnail and index come from the app's render."""
        if not self.has_edits:
            return {}
        return {r[0]: r[1] for r in self.db.execute("SELECT id, render FROM edits WHERE render IS NOT NULL")}

    def manifest_edits(self) -> dict[str, dict]:
        """The manifest's `edit` field of every photo that has an edits json."""
        if not self.has_edits:
            return {}
        out = {}
        for r in self.db.execute("SELECT id, applied_meta, render FROM edits WHERE json_meta IS NOT NULL"):
            e = {"metaVersion": max(r[1] if r[1] is not None else 0, 0)}
            if r[2]:
                e["render"] = r[2]
            out[r[0]] = e
        return out

    def set_place(self, pid: str, gps: tuple[float, float] | None) -> None:
        """New position read from the file (an edit): the place name is filled in by unnamed_places/name_place."""
        if gps is None:
            self.db.execute("DELETE FROM places WHERE id=?", (pid,))
        else:
            self.db.execute("INSERT OR REPLACE INTO places(id, lat, lon, place) VALUES(?,?,?,NULL)", (pid, *gps))
        self.db.commit()

    def unnamed_places(self) -> list[dict]:
        return [dict(r) for r in self.db.execute("SELECT id, lat, lon FROM places WHERE place IS NULL")]

    def name_place(self, pid: str, place: str | None) -> None:
        self.db.execute("UPDATE places SET place=? WHERE id=?", (place, pid))
        self.db.commit()

    # index (indexed: 0 = to do, 1 = done, DAMAGED = read in full but does not open, not retried)
    # atlas
    def atlas_todo(self, builds: dict[str, str]) -> list[dict]:
        """Photos with a position whose units are missing or stale: never assigned, moved since, or assigned with
        boundaries that changed (builds: ISO3 or "world" -> current build; a country not built yet is "none")."""
        rows = self.db.execute(
            "SELECT p.id, p.lat, p.lon, a.lat AS alat, a.lon AS alon, a.build, a.country "
            "FROM places p LEFT JOIN atlas a ON a.id = p.id").fetchall()
        out = []
        for r in rows:
            if r["build"] is None or abs(r["alat"] - r["lat"]) > 1e-9 or abs(r["alon"] - r["lon"]) > 1e-9:
                out.append({"id": r["id"], "lat": r["lat"], "lon": r["lon"]})
            elif r["build"] != (builds.get(r["country"], "none") if r["country"] else builds.get("world", "none")):
                out.append({"id": r["id"], "lat": r["lat"], "lon": r["lon"]})
        return out

    def save_atlas(self, rows: list[tuple]) -> None:
        """rows: (id, lat, lon, build, country, region, province, unit)."""
        self.db.executemany("INSERT OR REPLACE INTO atlas(id, lat, lon, build, country, region, province, unit) "
                            "VALUES(?,?,?,?,?,?,?,?)", rows)
        self.db.commit()

    def atlas_rows(self) -> list[dict]:
        """Assigned photos that still have their position, with their capture time."""
        return [dict(r) for r in self.db.execute(
            "SELECT a.id, a.country, a.region, a.province, a.unit, f.taken FROM atlas a "
            "JOIN places p ON p.id = a.id JOIN photos f ON f.id = a.id WHERE a.country IS NOT NULL")]

    def prune_atlas(self) -> int:
        """Rows of photos that lost their position (an edit removed it) or left the library."""
        n = self.db.execute("DELETE FROM atlas WHERE id NOT IN (SELECT id FROM places)").rowcount
        self.db.commit()
        return n

    def requeue_unread(self) -> int:
        """Photos an older version gave up on (-1), most often because Drive had not downloaded them: to do again,
        with the camera and video length that may have been missed in the same way."""
        db, old = self.db, "(SELECT id FROM photos WHERE indexed=-1)"
        db.execute(f"DELETE FROM cameras WHERE cam IS NULL AND lens IS NULL AND id IN {old}")
        db.execute("DELETE FROM visual WHERE duration IS NULL AND id IN "
                   "(SELECT id FROM photos WHERE indexed=-1 AND kind='video')")
        n = db.execute("UPDATE photos SET indexed=0 WHERE indexed=-1").rowcount
        db.commit()
        return n

    def waiting(self) -> list[str]:
        """Paths of the photos still without index or thumbnail, the damaged ones aside."""
        return [r[0] for r in self.db.execute(
            "SELECT p.rel_path FROM photos p LEFT JOIN thumbs t ON t.id = p.id "
            "WHERE p.indexed=0 OR (t.id IS NULL AND p.indexed<>?) ORDER BY p.rel_path", (DAMAGED,))]

    def damaged(self) -> list[str]:
        return [r[0] for r in self.db.execute(
            "SELECT rel_path FROM photos WHERE indexed=? ORDER BY rel_path", (DAMAGED,))]

    def damaged_rows(self) -> list[dict]:
        return [dict(r) for r in self.db.execute(
            "SELECT * FROM photos WHERE indexed=? ORDER BY rel_path", (DAMAGED,))]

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

    def mark_damaged(self, pid: str) -> None:
        self.db.execute("UPDATE photos SET indexed=? WHERE id=?", (DAMAGED, pid))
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
            "SELECT p.* FROM photos p LEFT JOIN thumbs t ON t.id = p.id "
            "WHERE t.id IS NULL AND p.indexed<>? ORDER BY p.taken IS NULL, p.taken, p.rel_path", (DAMAGED,))]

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
