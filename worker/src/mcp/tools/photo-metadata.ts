import type { PhotoKind } from "./file-input";

/**
 * Removes the metadata a photo carries about where and how it was taken (EXIF with GPS, XMP, IPTC, text chunks)
 * before it leaves for a backend, public or not, and before it is staged for the phone. Pixels are not touched:
 * only whole segments / chunks are dropped, so nothing is re-encoded.
 *
 * - JPEG: APP1 (EXIF, XMP), APP13 (Photoshop / IPTC) and COM segments go. When the EXIF said the photo is rotated
 *   (Orientation ≠ 1), a minimal EXIF with only that tag takes its place, so the photo still shows upright.
 *   Everything from the start of the scan (SOS) on is copied as is.
 * - PNG: eXIf, tEXt, iTXt and zTXt chunks go.
 * - WebP: EXIF and "XMP " chunks go, and VP8X's flags for them are cleared.
 * - HEIC and GIF are returned unchanged (HEIC is only ever staged for the phone, whose pipelines re-encode it
 *   without metadata; no upload takes GIF).
 * A structure that cannot be followed is copied as is from that point: what was recognised before is still removed.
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

function stripJPEG(b: Uint8Array): Uint8Array {
  if (b.length < 4 || b[0] !== 0xff || b[1] !== 0xd8) return b;
  const parts: Uint8Array[] = [b.subarray(0, 2)];
  let i = 2;
  let orientation: number | undefined;
  let orientationAt = -1;
  while (i < b.length) {
    if (b[i] !== 0xff) break;
    let m = i + 1;
    while (m < b.length && b[m] === 0xff) m++;
    if (m >= b.length) break;
    const marker = b[m];
    // Standalone markers have no length.
    if (marker === 0x01 || (marker >= 0xd0 && marker <= 0xd8)) {
      parts.push(b.subarray(i, m + 1));
      i = m + 1;
      continue;
    }
    if (marker === 0xd9 || marker === 0xda || m + 2 >= b.length) break;
    const len = (b[m + 1] << 8) | b[m + 2];
    const end = m + 1 + len;
    if (len < 2 || end > b.length) break;
    const payload = b.subarray(m + 3, end);
    if (marker === 0xe1 || marker === 0xed || marker === 0xfe) {
      if (marker === 0xe1 && orientation === undefined) {
        const o = exifOrientation(payload);
        if (o !== undefined) {
          orientation = o;
          orientationAt = parts.length;
        }
      }
    } else {
      parts.push(b.subarray(i, end));
    }
    i = end;
  }
  // The scan, the image data and anything not followed: as is.
  if (i < b.length) parts.push(b.subarray(i));
  if (orientation !== undefined && orientation !== 1) parts.splice(orientationAt, 0, orientationOnlyAPP1(orientation));
  return concat(parts);
}

// MARK: PNG

const PNG_DROP = new Set(["eXIf", "tEXt", "iTXt", "zTXt"]);

function stripPNG(b: Uint8Array): Uint8Array {
  if (b.length < 8) return b;
  const parts: Uint8Array[] = [b.subarray(0, 8)];
  let i = 8;
  while (i + 12 <= b.length) {
    const len = ((b[i] << 24) | (b[i + 1] << 16) | (b[i + 2] << 8) | b[i + 3]) >>> 0;
    const end = i + 12 + len;
    if (end > b.length) break;
    const type = ascii(b, i + 4, i + 8);
    if (!PNG_DROP.has(type)) parts.push(b.subarray(i, end));
    i = end;
    if (type === "IEND") break;
  }
  if (i < b.length) parts.push(b.subarray(i));
  return concat(parts);
}

// MARK: WebP

function stripWebP(b: Uint8Array): Uint8Array {
  if (b.length < 12 || ascii(b, 0, 4) !== "RIFF" || ascii(b, 8, 12) !== "WEBP") return b;
  const parts: Uint8Array[] = [];
  let i = 12;
  let vp8x: Uint8Array | null = null;
  let dropped = false;
  while (i + 8 <= b.length) {
    const size = (b[i + 4] | (b[i + 5] << 8) | (b[i + 6] << 16) | (b[i + 7] << 24)) >>> 0;
    const end = i + 8 + size + (size & 1);
    if (end > b.length) break;
    const type = ascii(b, i, i + 4);
    if (type !== "EXIF" && type !== "XMP ") {
      const chunk = b.slice(i, end);
      if (type === "VP8X" && chunk.length > 8) vp8x = chunk;
      parts.push(chunk);
    } else {
      dropped = true;
    }
    i = end;
  }
  // Nothing to remove: the file as it came (its RIFF size is not rewritten).
  if (!dropped) return b;
  if (i < b.length) parts.push(b.subarray(i));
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
