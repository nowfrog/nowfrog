"""Lossless metadata edits for JPEG and PNG: only the EXIF block (and the XMP dates) change, never the pixels.

EXIF is edited append-only: the IFDs that change (IFD0, Exif, GPS) are written again at the end of the TIFF block
and the pointers to them are updated, so every other byte (MakerNote, thumbnail, unknown tags) stays where it was
and every absolute offset stays valid. JPEG: the Exif APP1 segment is replaced (or inserted) and every other
segment, the scan data included, is copied byte for byte. PNG: the eXIf chunk is replaced (or inserted before IDAT).

Standard library only.
"""
from __future__ import annotations

import re
import struct
import zlib
from datetime import datetime
from typing import NamedTuple

EXIF_IFD = 0x8769
GPS_IFD = 0x8825
ORIENTATION = 0x0112
DATETIME_ORIGINAL = 0x9003
DATETIME_DIGITIZED = 0x9004
GPS_ALTITUDE_REF, GPS_ALTITUDE, GPS_H_ERROR = 5, 6, 0x1F

_SIZES = {1: 1, 2: 1, 3: 2, 4: 4, 5: 8, 6: 1, 7: 1, 8: 2, 9: 4, 10: 8, 11: 4, 12: 8, 13: 4, 16: 8, 17: 8, 18: 8}
EMPTY_TIFF = b"II*\x00\x08\x00\x00\x00" + b"\x00\x00" + b"\x00\x00\x00\x00"
EXIF_HEADER = b"Exif\x00\x00"
XMP_HEADER = b"http://ns.adobe.com/xap/1.0/\x00"
APP1_MAX = 65533  # segment length field (65535) minus its own 2 bytes


class ExifError(ValueError):
    pass


class Value(NamedTuple):
    type: int
    count: int
    data: bytes  # already in the TIFF's byte order


# ---- orientation ------------------------------------------------------------------------------------

# EXIF orientation -> (mirrored, clockwise degrees): display = rotate_cw(deg) after mirror_horizontal(mirrored).
_ORIENT = {1: (0, 0), 2: (1, 0), 3: (0, 180), 4: (1, 180), 5: (1, 270), 6: (0, 90), 7: (1, 90), 8: (0, 270)}
_ORIENT_INV = {v: k for k, v in _ORIENT.items()}


def compose_orientation(orientation: int | None, rotate_cw: int) -> int:
    """The orientation that shows the photo turned `rotate_cw` degrees clockwise from how `orientation` shows it."""
    m, r = _ORIENT.get(orientation or 1, (0, 0))
    return _ORIENT_INV[(m, (r + rotate_cw) % 360)]


# ---- TIFF ---------------------------------------------------------------------------------------------

class Tiff:
    def __init__(self, tiff: bytes):
        if len(tiff) < 8 or tiff[:2] not in (b"II", b"MM"):
            raise ExifError("blocco EXIF non valido")
        self.bo = "<" if tiff[:2] == b"II" else ">"
        if struct.unpack(self.bo + "H", tiff[2:4])[0] != 42:
            raise ExifError("blocco EXIF non valido")
        self.buf = bytearray(tiff)
        self.ifd0 = struct.unpack(self.bo + "I", tiff[4:8])[0]

    def _u(self, fmt: str, off: int):
        size = struct.calcsize(self.bo + fmt)
        if off < 0 or off + size > len(self.buf):
            raise ExifError("blocco EXIF troncato")
        return struct.unpack(self.bo + fmt, self.buf[off:off + size])

    def read_ifd(self, off: int) -> tuple[dict[int, tuple[int, int, bytes]], int]:
        if off == 0:
            return {}, 0
        n = self._u("H", off)[0]
        entries = {}
        for i in range(n):
            tag, typ, count, raw = self._u("HHI4s", off + 2 + 12 * i)
            entries[tag] = (typ, count, raw)
        nxt = self._u("I", off + 2 + 12 * n)[0]
        return entries, nxt

    def data(self, entry: tuple[int, int, bytes]) -> bytes:
        typ, count, raw = entry
        size = _SIZES.get(typ, 1) * count
        if size <= 4:
            return raw[:size]
        off = struct.unpack(self.bo + "I", raw)[0]
        if off + size > len(self.buf):
            raise ExifError("blocco EXIF troncato")
        return bytes(self.buf[off:off + size])

    def _append(self, data: bytes) -> int:
        if len(self.buf) % 2:
            self.buf += b"\x00"  # TIFF offsets are word aligned
        off = len(self.buf)
        self.buf += data
        return off

    def _write_ifd(self, entries: dict[int, tuple[int, int, bytes] | Value], nxt: int) -> int:
        items = []
        for tag in sorted(entries):
            e = entries[tag]
            if isinstance(e, Value):
                raw = e.data.ljust(4, b"\x00") if len(e.data) <= 4 else struct.pack(self.bo + "I", self._append(e.data))
                items.append((tag, e.type, e.count, raw))
            else:
                items.append((tag, *e))
        body = struct.pack(self.bo + "H", len(items))
        body += b"".join(struct.pack(self.bo + "HHI", t, ty, c) + raw for t, ty, c, raw in items)
        body += struct.pack(self.bo + "I", nxt)
        return self._append(body)

    def _sub_offset(self, ifd0: dict, tag: int) -> int:
        e = ifd0.get(tag)
        return struct.unpack(self.bo + "I", e[2])[0] if e else 0

    def get(self, which: str, tag: int) -> bytes | None:
        """Raw value bytes of a tag in IFD0 ("0"), the Exif IFD ("exif") or the GPS IFD ("gps")."""
        ifd0, _ = self.read_ifd(self.ifd0)
        ifd = ifd0 if which == "0" else self.read_ifd(self._sub_offset(ifd0, EXIF_IFD if which == "exif" else GPS_IFD))[0]
        e = ifd.get(tag)
        return self.data(e) if e else None

    def orientation(self) -> int | None:
        v = self.get("0", ORIENTATION)
        return struct.unpack(self.bo + "H", v[:2])[0] if v and len(v) >= 2 else None

    def edit(self, ifd0: dict | None = None, exif: dict | None = None, gps: dict | None = None) -> bytes:
        """Apply {tag: Value | None (remove)} to the IFDs; returns the new TIFF bytes."""
        e0, nxt0 = self.read_ifd(self.ifd0)
        for ptr, changes in ((EXIF_IFD, exif), (GPS_IFD, gps)):
            if not changes:
                continue
            sub, subnext = self.read_ifd(self._sub_offset(e0, ptr))
            _apply(sub, changes)
            e0[ptr] = Value(4, 1, struct.pack(self.bo + "I", self._write_ifd(sub, subnext)))
        if ifd0:
            _apply(e0, ifd0)
        self.buf[4:8] = struct.pack(self.bo + "I", self._write_ifd(e0, nxt0))
        return bytes(self.buf)

    # value builders in this TIFF's byte order
    def ascii(self, s: str) -> Value:
        b = s.encode("ascii") + b"\x00"
        return Value(2, len(b), b)

    def short(self, v: int) -> Value:
        return Value(3, 1, struct.pack(self.bo + "H", v))

    def rationals(self, vals: list[tuple[int, int]]) -> Value:
        return Value(5, len(vals), b"".join(struct.pack(self.bo + "II", n, d) for n, d in vals))


def _apply(entries: dict, changes: dict) -> None:
    for tag, v in changes.items():
        if v is None:
            entries.pop(tag, None)
        else:
            entries[tag] = v


def _dms(v: float) -> list[tuple[int, int]]:
    v = abs(v)
    d = int(v)
    m = int((v - d) * 60)
    s = round(((v - d) * 60 - m) * 60 * 10000)
    if s >= 600000:  # rounding up to a full minute
        s -= 600000
        m += 1
    if m >= 60:
        m -= 60
        d += 1
    return [(d, 1), (m, 1), (s, 10000)]


def edited_tiff(tiff: bytes | None, date: datetime | None = None, gps: tuple[float, float] | None = None,
                orientation: int | None = None) -> bytes:
    """`tiff` (None: an empty one) with the capture date, GPS position and orientation set (None: left as is)."""
    t = Tiff(tiff or EMPTY_TIFF)
    ifd0, exif, g = {}, {}, {}
    if orientation is not None:
        ifd0[ORIENTATION] = t.short(orientation)
    if date is not None:
        s = date.strftime("%Y:%m:%d %H:%M:%S")
        exif[DATETIME_ORIGINAL] = t.ascii(s)
        exif[DATETIME_DIGITIZED] = t.ascii(s)
    if gps is not None:
        lat, lon = gps
        g[0] = Value(1, 4, bytes([2, 3, 0, 0]))
        g[1] = t.ascii("N" if lat >= 0 else "S")
        g[2] = t.rationals(_dms(lat))
        g[3] = t.ascii("E" if lon >= 0 else "W")
        g[4] = t.rationals(_dms(lon))
        g[GPS_ALTITUDE_REF] = g[GPS_ALTITUDE] = g[GPS_H_ERROR] = None  # they described the old place
    return t.edit(ifd0 or None, exif or None, g or None)


# ---- JPEG ---------------------------------------------------------------------------------------------

def jpeg_segments(data: bytes) -> list[tuple[int, int, int]]:
    """(marker, start, end) of each segment before the scan; the last item is the SOS marker with end = len(data)."""
    if data[:2] != b"\xff\xd8":
        raise ExifError("non è un JPEG")
    out = []
    i = 2
    while i + 4 <= len(data):
        if data[i] != 0xFF:
            raise ExifError("JPEG non valido")
        m = data[i + 1]
        if m == 0xFF:  # fill byte
            i += 1
            continue
        if m in (0xDA, 0xD9):
            out.append((m, i, len(data)))
            return out
        if 0xD0 <= m <= 0xD7 or m == 0x01:
            i += 2
            continue
        n = struct.unpack(">H", data[i + 2:i + 4])[0]
        out.append((m, i, i + 2 + n))
        i += 2 + n
    raise ExifError("JPEG senza dati immagine")


def scan_data(data: bytes) -> bytes:
    """Everything from the first SOS on: the compressed pixels (must never change)."""
    return data[jpeg_segments(data)[-1][1]:]


def jpeg_exif(data: bytes) -> bytes | None:
    for m, s, e in jpeg_segments(data):
        if m == 0xE1 and data[s + 4:s + 10] == EXIF_HEADER:
            return data[s + 10:e]
    return None


def _segment(marker: int, payload: bytes) -> bytes:
    if len(payload) + 2 > APP1_MAX + 2:
        raise ExifError("blocco EXIF troppo grande")
    return bytes([0xFF, marker]) + struct.pack(">H", len(payload) + 2) + payload


_XMP_DATE = re.compile(rb"((?:xmp:CreateDate|photoshop:DateCreated|exif:DateTimeOriginal|exif:DateTimeDigitized)"
                       rb"(?:=\"|>))(\d{4}-\d\d-\d\d(?:T\d\d:\d\d(?::\d\d(?:\.\d+)?)?)?)")


def xmp_with_date(xmp: bytes, date: datetime) -> bytes:
    """XMP packet with its capture dates set to `date` (a time zone suffix, if any, is kept)."""
    stamp = date.strftime("%Y-%m-%dT%H:%M:%S").encode()
    return _XMP_DATE.sub(lambda m: m.group(1) + stamp, xmp)


def jpeg_with(data: bytes, tiff: bytes, date: datetime | None = None) -> bytes:
    """`data` with its Exif segment replaced by `tiff` (and the XMP dates set to `date`); scan data untouched."""
    segs = jpeg_segments(data)
    exif_seg = _segment(0xE1, EXIF_HEADER + tiff)
    out = bytearray(data[:2])
    placed = False
    for m, s, e in segs[:-1]:
        if m == 0xE1 and data[s + 4:s + 10] == EXIF_HEADER:
            if not placed:
                out += exif_seg
                placed = True
            continue
        if m == 0xE1 and date is not None and data[s + 4:s + 4 + len(XMP_HEADER)] == XMP_HEADER:
            out += _segment(0xE1, XMP_HEADER + xmp_with_date(data[s + 4 + len(XMP_HEADER):e], date))
            continue
        if not placed and m not in (0xE0,):  # after JFIF APP0, before anything else
            out += exif_seg
            placed = True
        out += data[s:e]
    if not placed:
        out += exif_seg
    out += data[segs[-1][1]:]
    return bytes(out)


# ---- PNG ----------------------------------------------------------------------------------------------

PNG_SIG = b"\x89PNG\r\n\x1a\n"


def png_chunks(data: bytes) -> list[tuple[bytes, int, int]]:
    """(type, start, end) of every chunk."""
    if data[:8] != PNG_SIG:
        raise ExifError("non è un PNG")
    out, i = [], 8
    while i + 12 <= len(data):
        n = struct.unpack(">I", data[i:i + 4])[0]
        typ = data[i + 4:i + 8]
        out.append((typ, i, i + 12 + n))
        i += 12 + n
        if typ == b"IEND":
            break
    return out


def png_exif(data: bytes) -> bytes | None:
    for typ, s, e in png_chunks(data):
        if typ == b"eXIf":
            raw = data[s + 8:e - 4]
            return raw[6:] if raw.startswith(EXIF_HEADER) else raw
    return None


def png_with(data: bytes, tiff: bytes) -> bytes:
    chunk = struct.pack(">I", len(tiff)) + b"eXIf" + tiff + struct.pack(">I", zlib.crc32(b"eXIf" + tiff) & 0xFFFFFFFF)
    out = bytearray(data[:8])
    placed = False
    for typ, s, e in png_chunks(data):
        if typ == b"eXIf":
            continue
        if typ == b"IDAT" and not placed:
            out += chunk
            placed = True
        out += data[s:e]
    if not placed:
        raise ExifError("PNG senza dati immagine")
    return bytes(out)


def pixel_chunks(data: bytes) -> bytes:
    """A PNG's IHDR + IDAT chunks (must never change)."""
    return b"".join(data[s:e] for typ, s, e in png_chunks(data) if typ in (b"IHDR", b"IDAT"))


# ---- either -------------------------------------------------------------------------------------------

def read_tiff(data: bytes) -> bytes | None:
    return png_exif(data) if data[:8] == PNG_SIG else jpeg_exif(data)


def orientation_of(data: bytes) -> int | None:
    t = read_tiff(data)
    try:
        return Tiff(t).orientation() if t else None
    except ExifError:
        return None


def with_metadata(data: bytes, date: datetime | None = None, gps: tuple[float, float] | None = None,
                  orientation: int | None = None) -> bytes:
    """JPEG or PNG bytes with date/GPS/orientation set (None: left as in `data`). Pixels are never touched."""
    tiff = edited_tiff(read_tiff(data), date, gps, orientation)
    if data[:8] == PNG_SIG:
        out = png_with(data, tiff)
        if pixel_chunks(out) != pixel_chunks(data):
            raise ExifError("i dati immagine sarebbero cambiati")
        return out
    out = jpeg_with(data, tiff, date)
    if scan_data(out) != scan_data(data):
        raise ExifError("i dati immagine sarebbero cambiati")
    return out
