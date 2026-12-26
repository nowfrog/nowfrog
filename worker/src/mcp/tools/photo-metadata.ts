import { ToolError } from "../server";
import type { PhotoKind } from "./file-input";

/**
 * Removes the metadata a photo carries about where and how it was taken (EXIF with GPS, XMP, IPTC, text chunks)
 * before it leaves for a backend, public or not, and before it is staged for the phone. Pixels are not touched:
 * only whole segments / chunks are dropped, so nothing is re-encoded.
 *
 * - JPEG: only JFIF (APP0), the ICC profile (APP2) and Adobe (APP14) among the APPn segments stay; EXIF / XMP
 *   (APP1), IPTC (APP13), MPF, C2PA / JUMBF, maker segments and comments go. When the EXIF said the photo is rotated
 *   (Orientation ≠ 1), a minimal EXIF with only that tag takes its place, so the photo still shows upright.
 *   Scan data is copied up to the next marker; nothing after EOI is kept.
 * - PNG: eXIf, tEXt, iTXt and zTXt chunks go.
 * - WebP: EXIF and "XMP " chunks go, and VP8X's flags for them are cleared.
 * - HEIC and GIF are returned unchanged (HEIC is only ever staged for the phone, whose pipelines re-encode it
 *   without metadata; no upload takes GIF).
 * Fail closed: a file whose structure cannot be followed is refused (ToolError), never passed on with bytes that were
 * not parsed. JPEG resyncs to the next marker (stray bytes between segments are dropped) and ends at EOI; PNG ends at
 * IEND; WebP drops EXIF / XMP chunks even when truncated and refuses any other chunk it cannot read.
 */
export function stripPhotoMetadata(b: Uint8Array, kind: PhotoKind): Uint8Array {
  switch (kind) {
    case "jpeg": return stripJPEG(b);
    case "png": return stripPNG(b);
    case "webp": return stripWebP(b);
    default: return b;
  }
}

function concat(parts: Uint8Array[]): Uint8Array {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0));
  let o = 0;
  for (const p of parts) {
    out.set(p, o);
    o += p.length;
  }
  return out;
}

const ascii = (b: Uint8Array, from: number, to: number) => String.fromCharCode(...b.subarray(from, Math.min(to, b.length)));

// MARK: JPEG

/** The Orientation (tag 0x0112) of an APP1 EXIF payload ("Exif\0\0" + TIFF), or undefined. */
export function exifOrientation(seg: Uint8Array): number | undefined {
  if (seg.length < 14 || ascii(seg, 0, 6) !== "Exif\0\0") return undefined;
  const t = seg.subarray(6);
  const little = ascii(t, 0, 2) === "II";
  if (!little && ascii(t, 0, 2) !== "MM") return undefined;
  const dv = new DataView(t.buffer, t.byteOffset, t.byteLength);
  const u16 = (o: number) => dv.getUint16(o, little);
  const u32 = (o: number) => dv.getUint32(o, little);
  if (t.length < 8 || u16(2) !== 42) return undefined;
  const ifd = u32(4);
  if (ifd + 2 > t.length) return undefined;
  const n = u16(ifd);
  for (let i = 0; i < n; i++) {
    const e = ifd + 2 + i * 12;
    if (e + 12 > t.length) return undefined;
    if (u16(e) === 0x0112 && u16(e + 2) === 3) {
      const v = u16(e + 8);
      return v >= 1 && v <= 8 ? v : undefined;
    }
  }
  return undefined;
}

/** An APP1 segment (marker included) holding an EXIF with only the Orientation tag. */
export function orientationOnlyAPP1(orientation: number): Uint8Array {
  const payload = new Uint8Array(6 + 8 + 2 + 12 + 4);
  payload.set([0x45, 0x78, 0x69, 0x66, 0, 0], 0); // "Exif\0\0"
  const dv = new DataView(payload.buffer, 6);
  dv.setUint16(0, 0x4d4d); // "MM"
  dv.setUint16(2, 42);
  dv.setUint32(4, 8); // IFD0 right after the header
  dv.setUint16(8, 1); // one entry
  dv.setUint16(10, 0x0112);
  dv.setUint16(12, 3); // SHORT
  dv.setUint32(14, 1);
  dv.setUint16(18, orientation);
  dv.setUint32(22, 0); // no next IFD
  const len = payload.length + 2;
  return concat([new Uint8Array([0xff, 0xe1, len >> 8, len & 0xff]), payload]);
}

/** A photo whose structure cannot be followed: refused rather than sent with what might be metadata inside. */
function unreadable(what: string): ToolError {
  return new ToolError(`That ${what} cannot be read to the end (damaged or truncated), so its metadata cannot be removed. Send it again, or re-save it first.`);
}

/** The end of the entropy-coded data that starts at `i`: the next marker that is not a stuffed byte or a restart. */
function scanEnd(b: Uint8Array, i: number): number {
  while (i < b.length) {
    if (b[i] !== 0xff) {
      i++;
      continue;
    }
    let j = i + 1;
    while (j < b.length && b[j] === 0xff) j++;
    if (j >= b.length) return b.length;
    if (b[j] === 0x00 || (b[j] >= 0xd0 && b[j] <= 0xd7)) {
      i = j + 1;
      continue;
    }
    return i;
  }
  return b.length;
}

/** APPn segments kept: JFIF (APP0), the ICC colour profile (APP2) and Adobe's colour transform (APP14). Every other one goes. */
function keptAPP(marker: number, payload: Uint8Array): boolean {
  if (marker === 0xe0) return ascii(payload, 0, 5) === "JFIF\0";
  if (marker === 0xe2) return ascii(payload, 0, 12) === "ICC_PROFILE\0";
  if (marker === 0xee) return ascii(payload, 0, 5) === "Adobe";
  return false;
}

function stripJPEG(b: Uint8Array): Uint8Array {
  if (b.length < 4 || b[0] !== 0xff || b[1] !== 0xd8) throw unreadable("JPEG");
  const parts: Uint8Array[] = [b.subarray(0, 2)];
  let i = 2;
  let orientation: number | undefined;
  let orientationAt = -1;
  let scanned = false;
  let ended = false;
  while (i < b.length) {
    // Resync: anything before the next marker is not kept.
    if (b[i] !== 0xff) {
      i++;
      continue;
    }
    let m = i + 1;
    while (m < b.length && b[m] === 0xff) m++;
    if (m >= b.length) break;
    const marker = b[m];
    if (marker === 0x00) {
      i = m + 1;
      continue;
    }
    if (marker === 0xd9) {
      parts.push(new Uint8Array([0xff, 0xd9]));
      ended = true;
      break;
    }
    // Standalone markers have no length.
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd8)) {
      if (marker !== 0xd8) parts.push(new Uint8Array([0xff, marker]));
      i = m + 1;
      continue;
    }
    if (m + 2 >= b.length) throw unreadable("JPEG");
    const len = (b[m + 1] << 8) | b[m + 2];
    const end = m + 1 + len;
    if (len < 2 || end > b.length) throw unreadable("JPEG");
    const payload = b.subarray(m + 3, end);
    if (marker === 0xfe || (marker >= 0xe0 && marker <= 0xef && !keptAPP(marker, payload))) {
      if (marker === 0xe1 && orientation === undefined) {
        const o = exifOrientation(payload);
        if (o !== undefined) {
          orientation = o;
          orientationAt = parts.length;
        }
      }
      i = end;
      continue;
    }
    parts.push(new Uint8Array([0xff, marker]), b.subarray(m + 1, end));
    i = end;
    if (marker === 0xda) {
      // The entropy-coded data, up to the next real marker (another table, scan or the end).
      scanned = true;
      const e = scanEnd(b, i);
      parts.push(b.subarray(i, e));
      i = e;
    }
  }
  if (!scanned) throw unreadable("JPEG");
  // Nothing after the end of the image is kept; a file cut short in its last scan is closed.
  if (!ended) parts.push(new Uint8Array([0xff, 0xd9]));
  if (orientation !== undefined && orientation !== 1) parts.splice(orientationAt, 0, orientationOnlyAPP1(orientation));
  return concat(parts);
}

// MARK: PNG

const PNG_DROP = new Set(["eXIf", "tEXt", "iTXt", "zTXt"]);
const PNG_SIGNATURE = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

function stripPNG(b: Uint8Array): Uint8Array {
  if (b.length < 8 || PNG_SIGNATURE.some((x, k) => b[k] !== x)) throw unreadable("PNG");
  const parts: Uint8Array[] = [b.subarray(0, 8)];
  let i = 8;
  for (;;) {
    if (i + 12 > b.length) throw unreadable("PNG");
    const len = ((b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3]) >>> 0;
    const end = i + 12 + len;
    if (end > b.length) throw unreadable("PNG");
    const type = ascii(b, i + 4, i + 8);
    if (!PNG_DROP.has(type)) parts.push(b.subarray(i, end));
    i = end;
    // Nothing after IEND is kept.
    if (type === "IEND") break;
  }
  return concat(parts);
}

// MARK: WebP

function stripWebP(b: Uint8Array): Uint8Array {
  if (b.length < 12 || ascii(b, 0, 4) !== "RIFF" || ascii(b, 8, 12) !== "WEBP") throw unreadable("WebP");
  const parts: Uint8Array[] = [];
  let i = 12;
  let vp8x: Uint8Array | null = null;
  let image = false;
  while (i < b.length) {
    if (i + 8 > b.length) throw unreadable("WebP");
    const type = ascii(b, i, i + 4);
    const size = (b[i + 4] | (b[i + 5] << 8) | (b[i + 6] << 16) | (b[i + 7] << 24)) >>> 0;
    const dataEnd = i + 8 + size;
    // Metadata goes whatever its declared size: a truncated EXIF is dropped with everything after it.
    if (type === "EXIF" || type === "XMP ") {
      if (dataEnd >= b.length) break;
      i = Math.min(b.length, dataEnd + (size & 1));
      continue;
    }
    if (dataEnd > b.length) throw unreadable("WebP");
    // A missing pad byte at the very end is tolerated.
    const end = Math.min(b.length, dataEnd + (size & 1));
    const chunk = b.slice(i, end);
    if (type === "VP8X" && chunk.length > 8) vp8x = chunk;
    if (type === "VP8 " || type === "VP8L" || type === "ANMF") image = true;
    parts.push(chunk);
    i = end;
  }
  if (!image) throw unreadable("WebP");
  // VP8X flags: 0x08 EXIF, 0x04 XMP.
  if (vp8x) vp8x[8] &= ~0x0c;
  const body = concat(parts);
  const size = body.length + 4;
  const head = new Uint8Array(12);
  head.set(b.subarray(0, 12));
  head[4] = size & 0xff;
  head[5] = (size >> 8) & 0xff;
  head[6] = (size >> 16) & 0xff;
  head[7] = (size >>> 24) & 0xff;
  return concat([head, body]);
}
