"""Local SQLite state (index.db in the state folder; never in the repo)."""
from __future__ import annotations

import sqlite3
from pathlib import Path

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
        self.db.execute("DELETE FROM photos WHERE id=?", (pid,))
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
