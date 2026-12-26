import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { COMMANDS_INBOX_KEY, readCommands } from "../src/commands";
import { exifOrientation, stripPhotoMetadata } from "../src/mcp/tools/photo-metadata";
import { STAGED_PREFIX } from "../src/staged-files";
import { data, fake, installFake, json, share } from "./mcp-fake";
import { admin, connect, putBackupFile, tool } from "./mcp-helpers";

/** Location and camera metadata never leave with a photo: stripped before any upload and before staging for the phone. */

installFake();

const enc = (s: string) => new TextEncoder().encode(s);
const has = (b: Uint8Array, s: string) => new TextDecoder("latin1").decode(b).includes(s);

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

function seg(marker: number, payload: Uint8Array): Uint8Array {
  const len = payload.length + 2;
  return cat([0xff, marker, len >> 8, len & 0xff], payload);
}

/** EXIF (big-endian TIFF): IFD0 with Orientation, an ImageDescription naming the place and a GPS IFD with latitude. */
function exif(orientation: number): Uint8Array {
  const t = new Uint8Array(200);
  const dv = new DataView(t.buffer);
  t.set(enc("MM"), 0);
  dv.setUint16(2, 42);
  dv.setUint32(4, 8);
  dv.setUint16(8, 3); // 3 entries
  const entry = (at: number, tag: number, type: number, count: number, value: number) => {
    dv.setUint16(at, tag);
    dv.setUint16(at + 2, type);
    dv.setUint32(at + 4, count);
    dv.setUint32(at + 8, value);
  };
  entry(10, 0x010e, 2, 16, 120); // ImageDescription → "SECRET-PLACE-GPS"
  entry(22, 0x0112, 3, 1, orientation << 16);
  entry(34, 0x8825, 4, 1, 60); // GPS IFD at 60
  dv.setUint32(46, 0);
  dv.setUint16(60, 1);
  entry(62, 0x0002, 5, 3, 140); // GPSLatitude rationals at 140
  dv.setUint32(74, 0);
  t.set(enc("SECRET-PLACE-GPS"), 120);
  dv.setUint32(140, 38);
  dv.setUint32(144, 1);
  dv.setUint32(148, 11);
  dv.setUint32(152, 1);
  return cat(enc("Exif\0\0"), t);
}

const SOF0 = seg(0xc0, new Uint8Array([8, 0, 16, 0, 16, 1, 1, 0x11, 0]));
const SCAN = cat(seg(0xda, new Uint8Array([1, 1, 0, 0, 0x3f, 0])), [0x12, 0x34, 0xff, 0x00, 0x56], [0xff, 0xd9]);
const ICC = seg(0xe2, cat(enc("ICC_PROFILE\0"), [1, 1, 9, 9]));

function gpsJPEG(orientation = 6): Uint8Array {
  return cat(
    [0xff, 0xd8],
    seg(0xe0, cat(enc("JFIF\0"), [1, 1, 0, 0, 1, 0, 1, 0, 0])),
    seg(0xe1, exif(orientation)),
    seg(0xe1, enc("http://ns.adobe.com/xap/1.0/\0<x:xmpmeta><exif:GPSLatitude>SECRET-XMP</exif:GPSLatitude></x:xmpmeta>")),
    seg(0xed, enc("Photoshop 3.0\x008BIM SECRET-IPTC")),
    seg(0xfe, enc("SECRET-COMMENT")),
    ICC,
    SOF0,
    SCAN,
  );
}

function chunk(type: string, payload: Uint8Array): Uint8Array {
  const len = payload.length;
  return cat([len >>> 24, (len >> 16) & 0xff, (len >> 8) & 0xff, len & 0xff], enc(type), payload, [0xde, 0xad, 0xbe, 0xef]);
}

const PNG_SIG = [0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];
const IHDR = chunk("IHDR", new Uint8Array([0, 0, 0, 16, 0, 0, 0, 16, 8, 6, 0, 0, 0]));
const IDAT = chunk("IDAT", new Uint8Array([1, 2, 3, 4]));
const IEND = chunk("IEND", new Uint8Array());

function gpsPNG(): Uint8Array {
  return cat(
    PNG_SIG, IHDR,
    chunk("eXIf", exif(1).subarray(6)),
    chunk("tEXt", enc("GPS\0SECRET-TEXT")),
    chunk("iTXt", enc("XML:com.adobe.xmp\0\0\0\0\0SECRET-ITXT")),
    chunk("zTXt", enc("Comment\0\0SECRET-ZTXT")),
    IDAT, IEND,
  );
}

function pngChunks(b: Uint8Array): string[] {
  const out: string[] = [];
  let i = 8;
  while (i + 12 <= b.length) {
    const len = new DataView(b.buffer, b.byteOffset).getUint32(i);
    out.push(new TextDecoder().decode(b.subarray(i + 4, i + 8)));
    i += 12 + len;
  }
  return out;
}

function riffChunk(type: string, payload: Uint8Array): Uint8Array {
  const n = payload.length;
  return cat(enc(type), [n & 0xff, (n >> 8) & 0xff, (n >> 16) & 0xff, n >>> 24], payload, n & 1 ? [0] : []);
}

function gpsWebP(): Uint8Array {
  const body = cat(
    enc("WEBP"),
    riffChunk("VP8X", new Uint8Array([0x0c, 0, 0, 0, 15, 0, 0, 15, 0, 0])),
    riffChunk("VP8 ", new Uint8Array([9, 9, 9, 9])),
    riffChunk("EXIF", exif(1).subarray(6)),
    riffChunk("XMP ", enc("<x>SECRET-WEBP-XMP</x>")),
  );
  const n = body.length;
  return cat(enc("RIFF"), [n & 0xff, (n >> 8) & 0xff, (n >> 16) & 0xff, n >>> 24], body);
}

function b64(b: Uint8Array): string {
  let s = "";
  for (const x of b) s += String.fromCharCode(x);
  return btoa(s);
}

describe("stripPhotoMetadata", () => {
  it("drops EXIF/GPS, XMP, IPTC and comments from a JPEG, keeping its orientation and its image data", () => {
    const src = gpsJPEG(6);
    expect(has(src, "SECRET")).toBe(true);
    const out = stripPhotoMetadata(src, "jpeg");
    expect(has(out, "SECRET")).toBe(false);
    expect(has(out, "GPS")).toBe(false);
    expect(has(out, "http://ns.adobe.com/xap")).toBe(false);
    expect(has(out, "Photoshop")).toBe(false);
    expect(has(out, "ICC_PROFILE")).toBe(true);
    expect(has(out, "JFIF")).toBe(true);
    // Upright: a minimal EXIF with only the orientation took the old one's place.
    const app1 = out.findIndex((x, i) => x === 0xff && out[i + 1] === 0xe1);
    expect(app1).toBeGreaterThan(0);
    const len = (out[app1 + 2] << 8) | out[app1 + 3];
    expect(exifOrientation(out.subarray(app1 + 4, app1 + 2 + len))).toBe(6);
    // The frame header and the scan are byte for byte the same.
    expect(Array.from(out.subarray(out.length - SCAN.length - SOF0.length))).toEqual(Array.from(cat(SOF0, SCAN)));
  });

  it("writes no EXIF at all for an upright JPEG, and leaves a clean one as it is", () => {
    const out = stripPhotoMetadata(gpsJPEG(1), "jpeg");
    expect(out.some((x, i) => x === 0xff && out[i + 1] === 0xe1)).toBe(false);
    expect(stripPhotoMetadata(out, "jpeg")).toEqual(out);
  });

  it("fails closed on damaged JPEGs: refuses what it cannot follow, drops stray bytes and anything after the end", () => {
    const head = gpsJPEG(1).subarray(0, 2);
    const exifSeg = seg(0xe1, exif(6));
    // A metadata segment cut short before the scan: refused, never passed on.
    expect(() => stripPhotoMetadata(cat(head, exifSeg.subarray(0, 40)), "jpeg")).toThrow(/cannot be read/);
    // A segment claiming more bytes than there are, before the scan.
    expect(() => stripPhotoMetadata(cat(head, [0xff, 0xe2, 0xff, 0xff, 1, 2, 3]), "jpeg")).toThrow(/cannot be read/);
    // No scan at all.
    expect(() => stripPhotoMetadata(cat(head, SOF0, [0xff, 0xd9]), "jpeg")).toThrow(/cannot be read/);
    expect(() => stripPhotoMetadata(enc("not a jpeg"), "jpeg")).toThrow(/cannot be read/);
    // Stray bytes between segments, metadata between scans and after the end: all gone.
    const messy = cat(
      head, enc("SECRET-STRAY GPS"), ICC, SOF0,
      seg(0xda, new Uint8Array([1, 1, 0, 0, 0x3f, 0])), [0x11, 0x22],
      seg(0xe1, exif(1)), seg(0xfe, enc("SECRET-BETWEEN")),
      seg(0xda, new Uint8Array([1, 1, 0, 0, 0x3f, 0])), [0x33],
      [0xff, 0xd9], seg(0xe1, exif(1)), enc("SECRET-AFTER-EOI"),
    );
    const out = stripPhotoMetadata(messy, "jpeg");
    expect(has(out, "SECRET")).toBe(false);
    expect(has(out, "Exif")).toBe(false);
    expect(Array.from(out.subarray(out.length - 2))).toEqual([0xff, 0xd9]);
    // Cut short inside the scan: what there is of the image, closed, with no metadata.
    const cut = gpsJPEG(1);
    const shortScan = stripPhotoMetadata(cut.subarray(0, cut.length - 3), "jpeg");
    expect(has(shortScan, "SECRET")).toBe(false);
    expect(Array.from(shortScan.subarray(shortScan.length - 2))).toEqual([0xff, 0xd9]);
  });

  it("keeps only JFIF, ICC and Adobe among the APP segments", () => {
    const jfif = seg(0xe0, cat(enc("JFIF\0"), [1, 1, 0, 0, 1, 0, 1, 0, 0]));
    const adobe = seg(0xee, cat(enc("Adobe"), [0, 100, 0, 0, 0, 0, 1]));
    const scan = cat(seg(0xda, new Uint8Array([1, 1, 0, 0, 0x3f, 0])), [7, 7], [0xff, 0xd9]);
    const others = [
      seg(0xe2, enc("MPF\0SECRET-MPF")), seg(0xeb, enc("JP\0\0SECRET-JUMBF-C2PA")), seg(0xec, enc("Ducky SECRET")),
      seg(0xe0, enc("JFXX\0SECRET-THUMB")), seg(0xe5, enc("SECRET-MAKER")),
    ];
    const out = stripPhotoMetadata(cat([0xff, 0xd8], jfif, ...others, ICC, adobe, SOF0, scan), "jpeg");
    expect(has(out, "SECRET")).toBe(false);
    expect(out).toEqual(cat([0xff, 0xd8], jfif, ICC, adobe, SOF0, scan));
  });

  it("fails closed on damaged PNGs and drops what follows IEND", () => {
    const full = gpsPNG();
    expect(() => stripPhotoMetadata(full.subarray(0, full.length - 20), "png")).toThrow(/cannot be read/);
    expect(() => stripPhotoMetadata(cat(PNG_SIG, IHDR, chunk("tEXt", enc("GPS\0SECRET")).subarray(0, 12)), "png")).toThrow(/cannot be read/);
    expect(() => stripPhotoMetadata(cat(PNG_SIG, IHDR, IDAT), "png")).toThrow(/cannot be read/);
    const after = stripPhotoMetadata(cat(full, chunk("tEXt", enc("GPS\0SECRET-AFTER")), enc("SECRET-TAIL")), "png");
    expect(has(after, "SECRET")).toBe(false);
    expect(pngChunks(after)).toEqual(["IHDR", "IDAT", "IEND"]);
  });

  it("fails closed on damaged WebPs, dropping truncated metadata", () => {
    const riff = (body: Uint8Array) => cat(enc("RIFF"), [body.length & 0xff, (body.length >> 8) & 0xff, 0, 0], body);
    const vp8 = riffChunk("VP8 ", new Uint8Array([9, 9, 9, 9]));
    // EXIF cut short at the end: dropped, the image kept.
    const cutExif = riffChunk("EXIF", exif(1).subarray(6)).subarray(0, 30);
    const out = stripPhotoMetadata(riff(cat(enc("WEBP"), vp8, cutExif)), "webp");
    expect(has(out, "SECRET")).toBe(false);
    expect(has(out, "EXIF")).toBe(false);
    expect(has(out, "VP8 ")).toBe(true);
    // A missing pad byte on the last chunk is tolerated.
    const odd = riffChunk("VP8 ", new Uint8Array([9, 9, 9]));
    expect(has(stripPhotoMetadata(riff(cat(enc("WEBP"), odd.subarray(0, odd.length - 1))), "webp"), "VP8 ")).toBe(true);
    // Trailing bytes that are not a chunk, an image chunk cut short, or no image at all: refused.
    expect(() => stripPhotoMetadata(riff(cat(enc("WEBP"), vp8, enc("GPS"))), "webp")).toThrow(/cannot be read/);
    expect(() => stripPhotoMetadata(riff(cat(enc("WEBP"), vp8.subarray(0, 10))), "webp")).toThrow(/cannot be read/);
    expect(() => stripPhotoMetadata(riff(cat(enc("WEBP"), riffChunk("XMP ", enc("<x>SECRET</x>")))), "webp")).toThrow(/cannot be read/);
  });

  it("drops eXIf and text chunks from a PNG", () => {
    const out = stripPhotoMetadata(gpsPNG(), "png");
    expect(has(out, "SECRET")).toBe(false);
    expect(pngChunks(out)).toEqual(["IHDR", "IDAT", "IEND"]);
    expect(Array.from(out.subarray(0, 8))).toEqual(PNG_SIG);
  });

  it("drops EXIF and XMP chunks from a WebP and clears their flags", () => {
    const out = stripPhotoMetadata(gpsWebP(), "webp");
    expect(has(out, "SECRET")).toBe(false);
    expect(new DataView(out.buffer, out.byteOffset).getUint32(4, true)).toBe(out.length - 8);
    expect(out[20] & 0x0c).toBe(0);
    expect(has(out, "VP8 ")).toBe(true);
  });
});

describe("every photo tool strips it", () => {
  let access = "";
  const ITEM = "1a000000-0000-4000-8000-000000000001";

  beforeEach(async () => {
    await env.BACKUP.delete(COMMANDS_INBOX_KEY);
    await share();
    await putBackupFile(`Wardrobe/Items/${ITEM}.json`, JSON.stringify({ id: ITEM, name: "Blue jeans", category: "bottoms" }));
    expect((await admin("PUT", "/connector/settings", { sections: { wardrobe: true } })).status).toBe(200);
    access = (await connect()).access_token;
  });

  it("before staging a photo for the phone", async () => {
    data(await tool(access, "wardrobe_update_item", { item: ITEM, photo_base64: b64(gpsJPEG(3)) }));
    const c = (await readCommands(env.BACKUP)).at(-1)!;
    const obj = await env.BACKUP.get(STAGED_PREFIX + (c.args.photo as any).fileId);
    const staged = new Uint8Array(await obj!.arrayBuffer());
    expect(has(staged, "SECRET")).toBe(false);
    expect((c.args.photo as any).bytes).toBe(staged.length);
  });

  it("before uploading to a public site (TVfrog by address, NowMovies by content)", async () => {
    fake.routes = (c) => {
      if (c.url === "https://img.test/shot.jpg") return new Response(gpsJPEG());
      if (c.url.startsWith("https://tv.test/tvfrog/admin/api/data_handler.php")) {
        return json({ showData: { "82": { name: "Game of Thrones" } }, userLists: { Seen: [82] }, watchedEpisodes: {} });
      }
      if (c.url === "https://tv.test/tvfrog/admin/api/screenshots.php") return json({ success: true, file: "screenshots/82/x.jpg" });
      if (c.url.includes("action=upload_screenshots")) return json({ ok: true, uploaded: ["screenshots/603/a.png"], screenshots: ["a"] });
      return undefined;
    };
    data(await tool(access, "tv_add_screenshot", { show: "82", photo_url: "https://img.test/shot.jpg" }));
    const tv = fake.calls.find((c) => c.url.endsWith("screenshots.php"))!;
    const shot = new Uint8Array(await ((tv.body as FormData).get("file") as File).arrayBuffer());
    expect(has(shot, "SECRET")).toBe(false);
    expect(exifOrientation(shot.subarray(shot.findIndex((x, i) => x === 0xff && shot[i + 1] === 0xe1) + 4))).toBe(6);

    data(await tool(access, "movies_add_screenshot", { tmdb_id: 603, photo_base64: b64(gpsPNG()) }));
    const mv = fake.calls.find((c) => c.url.includes("action=upload_screenshots"))!;
    const png = new Uint8Array(await ((mv.body as FormData).get("screenshots[]") as File).arrayBuffer());
    expect(has(png, "SECRET")).toBe(false);
    expect(pngChunks(png)).toEqual(["IHDR", "IDAT", "IEND"]);
  });
});
