/**
 * Minimal ZIP writer, the TypeScript twin of NowfrogCore's `StoredZip.write`: uncompressed ("stored") entries,
 * UTF-8 names (flag 0x0800), date 1980-01-01 (0x21), CRC-32. Used to wrap a bare emulator save into the ZIP
 * HalfFrog stores.
 */

export interface ZipEntry {
  name: string;
  data: Uint8Array;
}

const TABLE: Uint32Array = (() => {
  const t = new Uint32Array(256);
  for (let n = 0; n < 256; n++) {
    let c = n;
    for (let k = 0; k < 8; k++) c = c & 1 ? 0xedb88320 ^ (c >>> 1) : c >>> 1;
    t[n] = c >>> 0;
  }
  return t;
})();

export function crc32(data: Uint8Array): number {
  let c = 0xffffffff;
  for (let i = 0; i < data.length; i++) c = TABLE[(c ^ data[i]) & 0xff] ^ (c >>> 8);
  return (c ^ 0xffffffff) >>> 0;
}

/** Starts with a local file header (PK\x03\x04) or is an empty archive (PK\x05\x06). */
export function isZip(b: Uint8Array): boolean {
  return b.length >= 4 && b[0] === 0x50 && b[1] === 0x4b && ((b[2] === 3 && b[3] === 4) || (b[2] === 5 && b[3] === 6));
}

export function storedZip(entries: ZipEntry[]): Uint8Array {
  const enc = new TextEncoder();
  const names = entries.map((e) => enc.encode(e.name));
  const localSize = entries.reduce((n, e, i) => n + 30 + names[i].length + e.data.length, 0);
  const centralSize = names.reduce((n, name) => n + 46 + name.length, 0);
  const out = new Uint8Array(localSize + centralSize + 22);
  const v = new DataView(out.buffer);
  let p = 0;
  const u16 = (x: number) => { v.setUint16(p, x, true); p += 2; };
  const u32 = (x: number) => { v.setUint32(p, x >>> 0, true); p += 4; };
  const bytes = (b: Uint8Array) => { out.set(b, p); p += b.length; };

  const crcs = entries.map((e) => crc32(e.data));
  const offsets: number[] = [];
  entries.forEach((e, i) => {
    offsets.push(p);
    u32(0x04034b50);
    u16(20); u16(0x0800); u16(0); // version, UTF-8 names, stored
    u16(0); u16(0x21); // time, date (1980-01-01)
    u32(crcs[i]); u32(e.data.length); u32(e.data.length);
    u16(names[i].length); u16(0);
    bytes(names[i]);
    bytes(e.data);
  });
  const centralOffset = p;
  entries.forEach((e, i) => {
    u32(0x02014b50);
    u16(20); u16(20); u16(0x0800); u16(0);
    u16(0); u16(0x21);
    u32(crcs[i]); u32(e.data.length); u32(e.data.length);
    u16(names[i].length); u16(0); u16(0);
    u16(0); u16(0); u32(0);
    u32(offsets[i]);
    bytes(names[i]);
  });
  u32(0x06054b50);
  u16(0); u16(0);
  u16(entries.length); u16(entries.length);
  u32(centralSize); u32(centralOffset);
  u16(0);
  return out;
}
