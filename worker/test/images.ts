/**
 * Minimal but well-formed images for the photo tools' tests: the metadata stripper refuses files it cannot read to
 * the end, so fixtures have a real structure (and no metadata, so they come out unchanged).
 */

function cat(...parts: (Uint8Array | number[])[]): Uint8Array {
  const arr = parts.map((p) => (p instanceof Uint8Array ? p : new Uint8Array(p)));
  const out = new Uint8Array(arr.reduce((n, p) => n + p.length, 0));
  let o = 0;
  for (const p of arr) {
    out.set(p, o);
    o += p.length;
  }
  return out;
}

const APP0 = [0xff, 0xe0, 0x00, 0x10, 0x4a, 0x46, 0x49, 0x46, 0x00, 1, 1, 0, 0, 1, 0, 1, 0, 0];
const SOF0 = [0xff, 0xc0, 0x00, 0x0b, 0x08, 0x00, 0x10, 0x00, 0x10, 0x01, 0x01, 0x11, 0x00];
const SOS = [0xff, 0xda, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3f, 0x00];

/** SOI, APP0 (JFIF), SOF0 16×16, one scan whose data is `scan` (no 0xFF in it), EOI. */
export function jpeg(scan: number[] = [1, 2, 3]): Uint8Array {
  return cat([0xff, 0xd8], APP0, SOF0, SOS, scan, [0xff, 0xd9]);
}

/** A well-formed JPEG of exactly `n` bytes (its scan padded with zeros). */
export function bigJPEG(n: number): Uint8Array {
  const head = jpeg([]);
  const b = new Uint8Array(n);
  b.set(head.subarray(0, head.length - 2));
  b.set([0xff, 0xd9], n - 2);
  return b;
}

function pngChunk(type: string, payload: number[]): number[] {
  const n = payload.length;
  return [n >>> 24, (n >> 16) & 0xff, (n >> 8) & 0xff, n & 0xff, ...new TextEncoder().encode(type), ...payload, 0, 0, 0, 0];
}

/** Signature, IHDR 16×16, one IDAT carrying `data`, IEND. */
export function png(data: number[] = [1, 2, 3, 4]): Uint8Array {
  return new Uint8Array([
    0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a,
    ...pngChunk("IHDR", [0, 0, 0, 16, 0, 0, 0, 16, 8, 6, 0, 0, 0]),
    ...pngChunk("IDAT", data),
    ...pngChunk("IEND", []),
  ]);
}

/** RIFF / WEBP with one "VP8 " chunk carrying `data` (even length), its sizes right. */
export function webp(data: number[] = [9, 9, 9, 9]): Uint8Array {
  const chunk = [...new TextEncoder().encode("VP8 "), data.length & 0xff, (data.length >> 8) & 0xff, 0, 0, ...data, ...(data.length & 1 ? [0] : [])];
  const size = 4 + chunk.length;
  return new Uint8Array([...new TextEncoder().encode("RIFF"), size & 0xff, (size >> 8) & 0xff, 0, 0, ...new TextEncoder().encode("WEBP"), ...chunk]);
}

export const JPEG = jpeg();
export const PNG = png();
export const WEBP = webp();
