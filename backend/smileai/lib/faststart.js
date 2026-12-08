// MP4/MOV "faststart" — moves the moov atom (the index) in front of mdat (the media data),
// so a player can start with a single request instead of first fetching the end of the file.
// Lossless: frames are untouched; only top-level atoms are reordered and chunk offsets
// (stco/co64) are shifted by the moov size. Output has exactly the same byte length.
// Works in both Node and Cloudflare Workers (no dependencies).

const CONTAINERS = new Set(['moov', 'trak', 'mdia', 'minf', 'stbl']);

function readAtoms(dv, start, end) {
  const atoms = [];
  let pos = start;
  while (pos + 8 <= end) {
    let size = dv.getUint32(pos);
    const type = String.fromCharCode(dv.getUint8(pos + 4), dv.getUint8(pos + 5), dv.getUint8(pos + 6), dv.getUint8(pos + 7));
    let header = 8;
    if (size === 1) {
      if (pos + 16 > end) return null;
      size = dv.getUint32(pos + 8) * 2 ** 32 + dv.getUint32(pos + 12);
      header = 16;
    } else if (size === 0) {
      size = end - pos;
    }
    if (size < header || pos + size > end) return null;
    atoms.push({ type, start: pos, size, header });
    pos += size;
  }
  return pos === end ? atoms : null;
}

// Shift every chunk offset that points into [from, to) by `shift`. Returns false if unsupported.
function patchOffsets(dv, start, end, shift, from, to) {
  const atoms = readAtoms(dv, start, end);
  if (!atoms) return false;
  for (const a of atoms) {
    const body = a.start + a.header;
    if (CONTAINERS.has(a.type)) {
      if (!patchOffsets(dv, body, a.start + a.size, shift, from, to)) return false;
    } else if (a.type === 'stco') {
      const count = dv.getUint32(body + 4);
      if (body + 8 + count * 4 > a.start + a.size) return false;
      for (let i = 0; i < count; i++) {
        const p = body + 8 + i * 4;
        const o = dv.getUint32(p);
        if (o >= from && o < to) {
          if (o + shift > 0xFFFFFFFF) return false; // would need stco -> co64 conversion
          dv.setUint32(p, o + shift);
        }
      }
    } else if (a.type === 'co64') {
      const count = dv.getUint32(body + 4);
      if (body + 8 + count * 8 > a.start + a.size) return false;
      for (let i = 0; i < count; i++) {
        const p = body + 8 + i * 8;
        const o = dv.getUint32(p) * 2 ** 32 + dv.getUint32(p + 4);
        if (o >= from && o < to) {
          const n = o + shift;
          dv.setUint32(p, Math.floor(n / 2 ** 32));
          dv.setUint32(p + 4, n >>> 0);
        }
      }
    }
  }
  return true;
}

// Returns true if the file already has moov before mdat (or is not a plain MP4/MOV).
export function needsFaststart(bytes) {
  const u8 = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  const top = readAtoms(new DataView(u8.buffer, u8.byteOffset, u8.byteLength), 0, u8.byteLength);
  if (!top) return false;
  const moov = top.findIndex(a => a.type === 'moov');
  const mdat = top.findIndex(a => a.type === 'mdat');
  return moov > mdat && mdat >= 0;
}

// Returns a new Uint8Array with moov moved before the first mdat,
// or null when no change is needed or the layout is unsupported (caller keeps the original).
export function faststart(bytes) {
  const u8 = bytes instanceof Uint8Array ? bytes : new Uint8Array(bytes);
  const top = readAtoms(new DataView(u8.buffer, u8.byteOffset, u8.byteLength), 0, u8.byteLength);
  if (!top) return null;
  if (top.some(a => a.type === 'moof')) return null; // fragmented MP4: nothing to do
  const moovs = top.filter(a => a.type === 'moov');
  const mdatIdx = top.findIndex(a => a.type === 'mdat');
  if (moovs.length !== 1 || mdatIdx < 0) return null;
  const moov = moovs[0];
  const mdat = top[mdatIdx];
  if (moov.start < mdat.start || moov.header !== 8) return null;

  // Everything between the first mdat and the old moov position moves forward by moov.size
  // Explicit copy: Node's Buffer.slice() returns a view, not a copy
  const newMoov = new Uint8Array(moov.size);
  newMoov.set(u8.subarray(moov.start, moov.start + moov.size));
  const mdv = new DataView(newMoov.buffer);
  if (!patchOffsets(mdv, 8, newMoov.byteLength, moov.size, mdat.start, moov.start)) return null;

  const out = new Uint8Array(u8.byteLength);
  out.set(u8.subarray(0, mdat.start), 0);
  out.set(newMoov, mdat.start);
  out.set(u8.subarray(mdat.start, moov.start), mdat.start + moov.size);
  out.set(u8.subarray(moov.start + moov.size), moov.start + moov.size);
  return out;
}
