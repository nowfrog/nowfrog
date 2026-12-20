"""Reading library files that Google Drive downloads on demand.

The library lives in a streamed Drive folder. While the network is slow or away, reading a file there fails
(`[Errno 22] Invalid argument`) or silently returns fewer bytes than the file has, which Pillow then calls
"truncated". Neither means the photo is damaged: the read is tried again, then left for the next run (NotReady).
Only a file delivered in full that still does not open is damaged.
"""
from __future__ import annotations

import hashlib
import io
import os
import time
from pathlib import Path
from typing import Callable

from . import ui
from .dates import probe

WAITS = (2, 5, 15)  # seconds before each new try
OUTAGE = 3  # files in a row not delivered: Drive is away, stop waiting on each one until a read works
_CHUNK = 1 << 20
BIG = 20 << 20  # files from this size show how much has arrived

_open = open  # tests stand in for Drive here


class NotReady(OSError):
    """Drive did not deliver the file (now)."""


class Reader:
    """Whole-file reads with retries. Keep one per run: it remembers that Drive is away."""

    def __init__(self):
        self._missed = 0

    def _chunks(self, path: Path, take: Callable[[bytes], object]) -> None:
        size, n, t0 = os.path.getsize(path), 0, time.monotonic()
        try:
            with _open(path, "rb") as f:
                while chunk := f.read(_CHUNK):
                    take(chunk)
                    n += len(chunk)
                    if size >= BIG:
                        ui.reading(n, size, time.monotonic() - t0)
        finally:
            ui.reading(1, 1, 0)
        if n != size:
            raise OSError(f"read {n} bytes of {size}")

    def _retry(self, path: Path, start: Callable[[], Callable[[bytes], object]]) -> None:
        """start() begins a try and returns what takes its chunks."""
        waits = WAITS if self._missed < OUTAGE else ()
        for wait in (*waits, None):
            try:
                self._chunks(path, start())
                self._missed = 0
                return
            except FileNotFoundError as e:
                raise NotReady(f"file not found: {path.name}") from e
            except OSError as e:
                if wait is None:
                    self._missed += 1
                    raise NotReady(f"Drive did not deliver the file: {e}") from e
                time.sleep(wait)

    def read(self, path: Path) -> bytes:
        buf = bytearray()

        def start():
            buf.clear()
            return buf.extend

        self._retry(Path(path), start)
        return bytes(buf)

    def open(self, path: Path) -> io.BytesIO:
        return io.BytesIO(self.read(path))

    def sha256(self, path: Path) -> str:
        h = None

        def start():
            nonlocal h
            h = hashlib.sha256()
            return h.update

        self._retry(Path(path), start)
        return h.hexdigest()

    def video(self, path: Path, frame: Callable[[Path], object]) -> tuple[str, object]:
        """(ffmpeg's info, frame(path)). ffmpeg reads only the parts it needs; when that fails the whole file is
        read once, which tells a download problem (NotReady) from a damaged video (frame's own error)."""
        info = probe(path)
        if readable(info):
            try:
                return info, frame(path)
            except Exception:
                pass
        self.sha256(path)
        return probe(path), frame(path)


def readable(info: str) -> bool:
    """ffmpeg could open the video (its info has a length, even `N/A`)."""
    return "Duration:" in info
