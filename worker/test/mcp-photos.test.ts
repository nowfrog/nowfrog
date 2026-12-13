import { env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { COMMANDS_INBOX_KEY, readCommands } from "../src/commands";
import { resetBursts } from "../src/mcp/store";
import { admin, call, connect, putBackupFile, rpc, tool } from "./mcp-helpers";

const PREFIX = "photos/v1/";
const DIM = 512;
const P1 = "a1b2c3d4e5f60001";
const P2 = "a1b2c3d4e5f60002";
const P3 = "a1b2c3d4e5f60003";
const P4 = "a1b2c3d4e5f60004";
const AL1 = "0a000000-0000-4000-8000-000000000001";
const AL2 = "0a000000-0000-4000-8000-000000000002";
const PACK = new Uint8Array(30).map((_, i) => (i * 7 + 3) & 0xff);
const ONE = 0x3c00; // 1.0 in float16

let access = "";

const manifest = {
  version: 1,
  generated: "2026-12-12T10:00:00+00:00",
  photos: [
    { id: P1, path: "2024/2024-08-10_183000.jpg", taken: "2024-08-10T18:30:00", kind: "photo", w: 4032, h: 3024, pack: "p0001.bin", off: 0, len: 10, place: "Taormina, IT", gps: [37.85, 15.28], faces: [{ c: 1, b: [0.1, 0.1, 0.2, 0.2] }], cam: "Apple iPhone 15 Pro", lens: "iPhone 15 Pro back camera", tags: [{ t: "sunset", s: 0.81 }, { t: "beach", s: 0.62 }], colors: ["orange", "blue"], flags: ["landscape"] },
    { id: P2, path: "2023/2023-12-25_100000.jpg", taken: "2023-12-25T10:00:00", kind: "photo", w: 3000, h: 2000, pack: "p0001.bin", off: 10, len: 12, place: "Messina, IT", text: "BUON NATALE", faces: [{ c: 2, b: [0.3, 0.3, 0.2, 0.2] }], cam: "LG Electronics LG-H870", tags: [{ t: "Christmas tree", s: 0.7 }], colors: ["red", "white"], flags: ["text"] },
    { id: P3, path: "2022/2022-07-01_120000.mov", taken: "2022-07-01T12:00:00", kind: "video", w: 1920, h: 1080, pack: "p0001.bin", off: 22, len: 8, faces: [], tags: [{ t: "beach", s: 0.55 }], colors: ["blue"], flags: ["short video"] },
    { id: P4, path: "2021/2021-01-01_090000.jpg", taken: "2021-01-01T09:00:00", kind: "photo", w: 100, h: 100, pack: null, off: 0, len: 0, faces: [{ c: 3, b: [0.5, 0.5, 0.1, 0.1] }] },
  ],
  clusters: [{ c: 1, n: 1, cover: P1 }, { c: 2, n: 1, cover: P2 }, { c: 3, n: 1, cover: P4 }],
  categories: [{ t: "beach", n: 2, cover: P1, group: "places" }, { t: "blue", n: 2, cover: P1, group: "colors" }],
};

const library = {
  version: 1,
  favorites: [P2],
  meta: { [P1]: { title: "Tramonto" } },
  albums: [
    { id: AL1, name: "Sicilia", photos: [P1, P2], cover: P2, createdAt: "2026-12-01T10:00:00Z" },
    { id: AL2, name: "Sicilia estate", photos: [P3], createdAt: "2026-12-02T10:00:00Z" },
  ],
  people: { "1": "Maria" },
  merges: { "3": 1 },
};

/** Row i = unit vector on axis `axes[i]` (or zero), float16. */
function rows(axes: (number | null)[], scale: number[] = []): Uint8Array {
  const a = new Uint16Array(axes.length * DIM);
  axes.forEach((ax, i) => {
    if (ax !== null) a[i * DIM + ax] = scale[i] === undefined ? ONE : scale[i];
  });
  return new Uint8Array(a.buffer);
}

async function seed() {
  await env.BACKUP.put(PREFIX + "manifest.json", JSON.stringify(manifest));
  // P1 boat, P2 sea, P3 a little boat (0.1 < 0.2), P4 nothing.
  await env.BACKUP.put(PREFIX + "embeddings.f16", rows([0, 1, 0, null], [ONE, ONE, 0x2e66, 0]));
  await env.BACKUP.put(PREFIX + "vocab.json", JSON.stringify({
    version: 1, model: "test", hash: "h1", dim: DIM,
    entries: [{ it: ["barca"], en: ["boat"], prompt: "a photo of a boat" }, { it: ["mare"], en: ["sea"], prompt: "a photo of the sea" },
      { it: ["spiaggia", "spiagge"], en: ["beach", "beaches"], prompt: "a photo of a beach", group: "places" },
      { it: ["tramonto", "tramonti"], en: ["sunset", "sunsets"], prompt: "a photo of a sunset", group: "nature" }],
  }));
  await env.BACKUP.put(PREFIX + "vocab.f16", rows([0, 1, 2, 3]));
  await env.BACKUP.put(PREFIX + "packs/p0001.bin", PACK);
  await putBackupFile("Photos/library.json", JSON.stringify(library));
}

function data(r: { content: { text: string }[]; isError?: boolean }): any {
  if (r.isError) throw new Error(`tool error: ${r.content[0].text}`);
  return JSON.parse(r.content[0].text);
}

function err(r: { content: { text: string }[]; isError?: boolean }): string {
  expect(r.isError).toBe(true);
  return r.content[0].text;
}

async function last() {
  const list = await readCommands(env.BACKUP);
  return list[list.length - 1];
}

async function share(on: boolean) {
  expect((await admin("PUT", "/connector/settings", { sections: { photos: on } })).status).toBe(200);
}

const ids = (r: any) => r.items.map((x: any) => x.id);

function b64(bytes: Uint8Array): string {
  return btoa(String.fromCharCode(...bytes));
}

beforeEach(async () => {
  resetBursts();
  await env.BACKUP.delete(COMMANDS_INBOX_KEY);
  await seed();
  await share(true);
  access = (await connect()).access_token;
});

describe("Photos switch", () => {
  it("needs a token", async () => {
    const r = await call("/mcp", { method: "POST", body: JSON.stringify({ jsonrpc: "2.0", id: 1, method: "tools/call", params: { name: "photos_search", arguments: {} } }) });
    expect(r.status).toBe(401);
  });

  it("every Photos tool refuses while Photos is off", async () => {
    await share(false);
    const calls: [string, Record<string, unknown>][] = [
      ["photos_search", {}], ["photos_get", { photo: P1 }], ["photos_people", {}], ["photos_albums", {}], ["photos_categories", {}],
      ["photos_set_title", { photo: P1, title: "x" }], ["photos_favorite", { photos: [P1] }], ["photos_create_album", { name: "x" }],
      ["photos_rename_album", { album: AL1, name: "x" }], ["photos_set_album_cover", { album: AL1, photo: P1 }],
      ["photos_delete_album", { album: AL1 }], ["photos_add_to_album", { album: AL1, photos: [P3] }],
      ["photos_remove_from_album", { album: AL1, photos: [P1] }], ["photos_name_person", { person: "1", name: "x" }],
      ["photos_send_to", { photos: [P1], target: "exploreit" }], ["photos_delete", { photos: [P1] }],
      ["photos_set_date", { photo: P1, date: "2024-08-10T18:30" }], ["photos_set_location", { photo: P1, lat: 37.85, lon: 15.28 }],
      ["photos_rotate", { photo: P1, degrees: 90 }], ["photos_revert", { photo: P1 }],
    ];
    for (const [name, args] of calls) expect(err(await tool(access, name, args)), name).toMatch(/Photos is not shared with Claude.*Settings → Claude/);
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
  });

  it("re-reads the manifest when a new version is published", async () => {
    expect(data(await tool(access, "photos_search", {})).total).toBe(4);
    const P5 = "a1b2c3d4e5f60005";
    const next = { ...manifest, photos: [{ id: P5, path: "2025/x.jpg", taken: "2025-01-01T10:00:00", kind: "photo", w: 1, h: 1, pack: null, off: 0, len: 0, faces: [] }, ...manifest.photos] };
    await env.BACKUP.put(PREFIX + "manifest.json", JSON.stringify(next));
    expect(ids(data(await tool(access, "photos_search", { limit: 1 })))).toEqual([P5]);
  });

  it("says so when the archive was never published", async () => {
    await env.BACKUP.delete(PREFIX + "manifest.json");
    expect(err(await tool(access, "photos_search", {}))).toMatch(/not been published|no photo archive/i);
  });
});

describe("photos_search", () => {
  it("concept words use the vocabulary vectors", async () => {
    const r = data(await tool(access, "photos_search", { query: "barche" }));
    expect(ids(r)).toEqual([P1]);
    expect(r.items[0].score).toBeCloseTo(1, 3);
    expect(ids(data(await tool(access, "photos_search", { query: "sea" })))).toEqual([P2]);
    expect(ids(data(await tool(access, "photos_search", { query: "barca e mare" })))).toEqual([]); // AND: no photo has both
  });

  it("words also match the PC labels (English): tags, colours (any gender/number) and flags, in English or Italian", async () => {
    for (const q of ["spiagge", "beaches"]) expect(ids(data(await tool(access, "photos_search", { query: q }))), q).toEqual([P1, P3]);
    for (const q of ["rossa", "red"]) expect(ids(data(await tool(access, "photos_search", { query: q }))), q).toEqual([P2]);
    for (const q of ["spiaggia blu", "beach blue"]) expect(ids(data(await tool(access, "photos_search", { query: q }))), q).toEqual([P1, P3]);
    for (const q of ["video brevi", "short videos"]) expect(ids(data(await tool(access, "photos_search", { query: q }))), q).toEqual([P3]);
    expect(ids(data(await tool(access, "photos_search", { query: "barca spiaggia" })))).toEqual([P1]);
    expect(ids(data(await tool(access, "photos_search", { query: "tramonto" })))).toEqual([P1]);
    for (const q of ["paesaggio", "landscape"]) {
      const r = data(await tool(access, "photos_search", { query: q }));
      expect(r.items[0]).toMatchObject({ id: P1, tags: ["sunset", "beach"], colors: ["orange", "blue"], flags: ["landscape"] });
    }
  });

  it("category filter: photos carrying a tag, colour or flag; Italian names map to the English labels", async () => {
    expect(ids(data(await tool(access, "photos_search", { category: "Beach" })))).toEqual([P1, P3]);
    expect(ids(data(await tool(access, "photos_search", { category: "Spiaggia" })))).toEqual([P1, P3]);
    expect(ids(data(await tool(access, "photos_search", { category: "blue", kind: "video" })))).toEqual([P3]);
    expect(ids(data(await tool(access, "photos_search", { category: "blu", kind: "video" })))).toEqual([P3]);
    expect(ids(data(await tool(access, "photos_search", { category: "rossa" })))).toEqual([P2]);
    expect(ids(data(await tool(access, "photos_search", { category: "testo" })))).toEqual([P2]);
    expect(ids(data(await tool(access, "photos_search", { category: "christmas trees" })))).toEqual([P2]);
    expect(data(await tool(access, "photos_search", { category: "giraffa" })).total).toBe(0);
  });

  it("dates, text, people (merges followed) and albums", async () => {
    expect(ids(data(await tool(access, "photos_search", { query: "dicembre" })))).toEqual([P2]);
    expect(ids(data(await tool(access, "photos_search", { query: "natale" })))).toEqual([P2]);
    expect(ids(data(await tool(access, "photos_search", { query: "maria" })))).toEqual([P1, P4]);
    expect(ids(data(await tool(access, "photos_search", { query: "sicilia" })))).toEqual([P1, P2, P3]);
    expect(data(await tool(access, "photos_search", { query: "di" })).total).toBe(0);
  });

  it("filters only: newest first; filters AND on top of the query", async () => {
    expect(ids(data(await tool(access, "photos_search", {})))).toEqual([P1, P2, P3, P4]);
    expect(ids(data(await tool(access, "photos_search", { favorites: true })))).toEqual([P2]);
    expect(ids(data(await tool(access, "photos_search", { kind: "video" })))).toEqual([P3]);
    expect(ids(data(await tool(access, "photos_search", { album: "Sicilia" })))).toEqual([P1, P2]);
    expect(ids(data(await tool(access, "photos_search", { album: AL2 })))).toEqual([P3]);
    expect(ids(data(await tool(access, "photos_search", { person: "Maria" })))).toEqual([P1, P4]);
    expect(ids(data(await tool(access, "photos_search", { person: "2" })))).toEqual([P2]);
    expect(ids(data(await tool(access, "photos_search", { place: "taormina" })))).toEqual([P1]);
    expect(ids(data(await tool(access, "photos_search", { title: "tramonto" })))).toEqual([P1]);
    expect(ids(data(await tool(access, "photos_search", { from: "2022-01-01", to: "2023-12-31" })))).toEqual([P2, P3]);
    expect(ids(data(await tool(access, "photos_search", { query: "sicilia", kind: "photo" })))).toEqual([P1, P2]);
    expect(data(await tool(access, "photos_search", { limit: 2 }))).toMatchObject({ total: 4, items: [{ id: P1 }, { id: P2 }] });
  });

  it("camera, year and no-date filters", async () => {
    expect(ids(data(await tool(access, "photos_search", { camera: "iPhone 15" })))).toEqual([P1]);
    expect(ids(data(await tool(access, "photos_search", { camera: "lg-h870" })))).toEqual([P2]);
    expect(ids(data(await tool(access, "photos_search", { camera: "apple", query: "sicilia" })))).toEqual([P1]);
    expect(ids(data(await tool(access, "photos_search", { year: 2023 })))).toEqual([P2]);
    expect(ids(data(await tool(access, "photos_search", { undated: true })))).toEqual([]);
    const next = { ...manifest, photos: [...manifest.photos, { id: "a1b2c3d4e5f60009", path: "Senza data/x.png", taken: null, kind: "photo", pack: null, off: 0, len: 0, faces: [] }] };
    await env.BACKUP.put(PREFIX + "manifest.json", JSON.stringify(next));
    expect(ids(data(await tool(access, "photos_search", { undated: true })))).toEqual(["a1b2c3d4e5f60009"]);
    const r = data(await tool(access, "photos_search", { camera: "iphone" }));
    expect(r.items[0]).toMatchObject({ id: P1, camera: "Apple iPhone 15 Pro" });
    expect(r.cameras).toBeUndefined();
    expect(data(await tool(access, "photos_search", { camera: "nikon" }))).toMatchObject({ total: 0, cameras: ["Apple iPhone 15 Pro", "LG Electronics LG-H870"] });
  });

  it("returns the photo details Claude needs", async () => {
    const r = data(await tool(access, "photos_search", { query: "taormina" }));
    expect(r.items[0]).toMatchObject({ id: P1, taken: "2024-08-10T18:30:00", kind: "photo", place: "Taormina, IT", title: "Tramonto", people: ["Maria"], albums: ["Sicilia"], favorite: false });
    const p2 = data(await tool(access, "photos_search", { favorites: true })).items[0];
    expect(p2).toMatchObject({ id: P2, favorite: true, people: ["person 2"], albums: ["Sicilia"] });
  });

  it("notes when the vocabulary is missing (concept words then only match text)", async () => {
    await env.BACKUP.delete(PREFIX + "vocab.json");
    const r = data(await tool(access, "photos_search", { query: "barca" }));
    expect(r.total).toBe(0);
    expect(r.note).toMatch(/vocabulary/i);
  });

  it("unknown album or person: clear errors", async () => {
    expect(err(await tool(access, "photos_search", { album: "Nowhere" }))).toMatch(/No album matching/);
    expect(err(await tool(access, "photos_search", { person: "Giovanni" }))).toMatch(/No person/);
  });
});

describe("photos_get", () => {
  it("returns the thumbnail as an image block with the exact pack bytes, and the info", async () => {
    const r = (await tool(access, "photos_get", { photo: P2 })) as any;
    expect(r.isError).toBe(false);
    expect(r.content[0]).toEqual({ type: "image", data: b64(PACK.slice(10, 22)), mimeType: "image/jpeg" });
    expect(r.content[1].type).toBe("text");
    const info = JSON.parse(r.content[1].text);
    expect(info).toMatchObject({
      id: P2, taken: "2023-12-25T10:00:00", kind: "photo", size: "3000×2000", place: "Messina, IT", text: "BUON NATALE",
      people: ["person 2"], albums: ["Sicilia"], favorite: true, path: "2023/2023-12-25_100000.jpg", camera: "LG Electronics LG-H870",
    });
    const p1 = JSON.parse(((await tool(access, "photos_get", { photo: P1 })) as any).content[1].text);
    expect(p1).toMatchObject({ camera: "Apple iPhone 15 Pro", lens: "iPhone 15 Pro back camera" });
  });

  it("a photo without a thumbnail: info only; an unknown id: error", async () => {
    const r = (await tool(access, "photos_get", { photo: P4 })) as any;
    expect(r.content).toHaveLength(1);
    expect(JSON.parse(r.content[0].text)).toMatchObject({ id: P4, people: ["Maria"] });
    expect(err(await tool(access, "photos_get", { photo: "ffff000000000000" }))).toContain("ffff000000000000");
  });
});

describe("people and albums", () => {
  it("photos_categories lists the manifest's categories, by group", async () => {
    const r = data(await tool(access, "photos_categories", {}));
    expect(r.categories).toEqual([{ t: "beach", n: 2, cover: P1, group: "places" }, { t: "blue", n: 2, cover: P1, group: "colors" }]);
    expect(data(await tool(access, "photos_categories", { group: "places" })).categories.map((c: any) => c.t)).toEqual(["beach"]);
  });

  it("photos_categories counts the photos' labels when the manifest has no list", async () => {
    const { categories: _c, ...old } = manifest;
    await env.BACKUP.put(PREFIX + "manifest.json", JSON.stringify(old));
    const r = data(await tool(access, "photos_categories", {}));
    expect(r.categories.map((c: any) => [c.t, c.n])).toEqual([["beach", 2], ["blue", 2]]);
    const all = data(await tool(access, "photos_categories", { min: 1 })).categories;
    expect(all.length).toBe(10);
    expect(all.find((c: any) => c.t === "beach").group).toBe("places"); // the vocabulary's group of the English label
    expect(all.find((c: any) => c.t === "landscape").group).toBe("nature");
    expect(all.find((c: any) => c.t === "short video").group).toBe("types");
  });

  it("photos_people folds merged clusters into their target", async () => {
    const r = data(await tool(access, "photos_people", {}));
    expect(r.people).toEqual([
      { cluster: 1, name: "Maria", photos: 2, cover: P1, merged: [3] },
      { cluster: 2, photos: 1, cover: P2 },
    ]);
  });

  it("photos_albums lists albums, queued ones too", async () => {
    let r = data(await tool(access, "photos_albums", {}));
    expect(r.albums).toEqual([
      { id: AL1, name: "Sicilia", count: 2, cover: P2, created: "2026-12-01T10:00:00Z" },
      { id: AL2, name: "Sicilia estate", count: 1, created: "2026-12-02T10:00:00Z" },
    ]);
    const made = data(await tool(access, "photos_create_album", { name: "Viaggio", photos: [P3] }));
    r = data(await tool(access, "photos_albums", {}));
    expect(r.albums[2]).toMatchObject({ id: made.album_id, name: "Viaggio", count: 1, pending: true });
  });
});

describe("write tools queue the documented commands", () => {
  it("photos_set_title", async () => {
    data(await tool(access, "photos_set_title", { photo: P1, title: "Tramonto rosso" }));
    expect(await last()).toMatchObject({ type: "photos.set_title", args: { photoId: P1, title: "Tramonto rosso" } });
    data(await tool(access, "photos_set_title", { photo: P2, caption: "" }));
    expect((await last()).args).toEqual({ photoId: P2, caption: "" });
    expect(err(await tool(access, "photos_set_title", { photo: P1 }))).toMatch(/Nothing to change/);
    // queued titles show in the reads at once
    expect(ids(data(await tool(access, "photos_search", { title: "rosso" })))).toEqual([P1]);
  });

  it("photos_favorite", async () => {
    data(await tool(access, "photos_favorite", { photos: [P1, P3, P1] }));
    expect((await last())).toMatchObject({ type: "photos.favorite", args: { photoIds: [P1, P3], favorite: true } });
    data(await tool(access, "photos_favorite", { photos: [P2], favorite: false }));
    expect((await last()).args).toEqual({ photoIds: [P2], favorite: false });
    expect(ids(data(await tool(access, "photos_search", { favorites: true })))).toEqual([P1, P3]);
    const msg = err(await tool(access, "photos_favorite", { photos: [P1, "bad0000000000001", "bad0000000000002"] }));
    expect(msg).toContain("bad0000000000001");
    expect(msg).toContain("bad0000000000002");
    expect(await readCommands(env.BACKUP)).toHaveLength(2);
  });

  it("photos_create_album, then add to it by name before the phone applied it", async () => {
    const made = data(await tool(access, "photos_create_album", { name: "Viaggio", photos: [P1] }));
    expect(made.album_id).toMatch(/^[0-9a-f-]{36}$/);
    expect(await last()).toMatchObject({ type: "photos.album_create", args: { albumId: made.album_id, name: "Viaggio", photoIds: [P1] } });
    data(await tool(access, "photos_add_to_album", { album: "viaggio", photos: [P2] }));
    expect(await last()).toMatchObject({ type: "photos.album_add", args: { albumId: made.album_id, photoIds: [P2] } });
    expect(ids(data(await tool(access, "photos_search", { album: "Viaggio" })))).toEqual([P1, P2]);
    data(await tool(access, "photos_create_album", { name: "Vuoto" }));
    expect((await last()).args).toEqual({ albumId: expect.any(String), name: "Vuoto" });
  });

  it("rename, cover, add, remove", async () => {
    data(await tool(access, "photos_rename_album", { album: "Sicilia", name: "Sicilia 2024" }));
    expect(await last()).toMatchObject({ type: "photos.album_rename", args: { albumId: AL1, name: "Sicilia 2024" } });
    data(await tool(access, "photos_set_album_cover", { album: AL1, photo: P1 }));
    expect(await last()).toMatchObject({ type: "photos.album_cover", args: { albumId: AL1, photoId: P1 } });
    data(await tool(access, "photos_add_to_album", { album: AL2, photos: [P4] }));
    expect(await last()).toMatchObject({ type: "photos.album_add", args: { albumId: AL2, photoIds: [P4] } });
    data(await tool(access, "photos_remove_from_album", { album: AL1, photos: [P2] }));
    expect(await last()).toMatchObject({ type: "photos.album_remove", args: { albumId: AL1, photoIds: [P2] } });
    expect(ids(data(await tool(access, "photos_search", { album: AL1 })))).toEqual([P1]);
  });

  it("an ambiguous album name lists the candidates", async () => {
    const msg = err(await tool(access, "photos_rename_album", { album: "sicil", name: "x" }));
    expect(msg).toContain(AL1);
    expect(msg).toContain(AL2);
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
  });

  it("photos_name_person names the merge target; \"\" clears", async () => {
    data(await tool(access, "photos_name_person", { person: "3", name: "Maria Rossi" }));
    expect(await last()).toMatchObject({ type: "photos.person_name", args: { cluster: 1, name: "Maria Rossi" } });
    data(await tool(access, "photos_name_person", { person: "2", name: "Luca" }));
    expect((await last()).args).toEqual({ cluster: 2, name: "Luca" });
    expect(ids(data(await tool(access, "photos_search", { person: "Luca" })))).toEqual([P2]);
    data(await tool(access, "photos_name_person", { person: "Maria Rossi", name: "" }));
    expect((await last()).args).toEqual({ cluster: 1, name: "" });
    expect(err(await tool(access, "photos_name_person", { person: "99", name: "x" }))).toMatch(/No person/);
  });

  it("photos_send_to", async () => {
    const r = data(await tool(access, "photos_send_to", { photos: [P1, P2], target: "social", text: "Estate!" }));
    expect(r.note).toBeTruthy();
    expect(await last()).toMatchObject({ type: "photos.send", args: { target: "social", photoIds: [P1, P2], text: "Estate!" } });
    data(await tool(access, "photos_send_to", { photos: [P3], target: "smileai" }));
    expect((await last()).args).toEqual({ target: "smileai", photoIds: [P3] });
    const toSaved = data(await tool(access, "photos_send_to", { photos: [P1, P3], target: "saved" }));
    expect(toSaved.note).toBeTruthy();
    expect(await last()).toMatchObject({ type: "photos.send", args: { target: "saved", photoIds: [P1, P3] } });
    expect(err(await tool(access, "photos_send_to", { photos: [P1], target: "saved", text: "x" }))).toMatch(/social/i);
    expect(err(await tool(access, "photos_send_to", { photos: [P1], target: "exploreit", text: "x" }))).toMatch(/social/i);
    const many = Array.from({ length: 21 }, () => P1);
    expect(err(await tool(access, "photos_send_to", { photos: many, target: "exploreit" }))).toMatch(/too many/);
  });
});

describe("photos_delete_album", () => {
  it("needs confirm, never deletes photos, and fails if the album changed", async () => {
    const p = data(await tool(access, "photos_delete_album", { album: "Sicilia" }));
    expect(p.pending).toBe(true);
    expect(p.will_do).toContain("Sicilia");
    expect(p.will_do).toMatch(/photos themselves/i);
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
    data(await tool(access, "confirm_action", { action_id: p.action_id }));
    expect(await last()).toMatchObject({ type: "photos.album_delete", args: { albumId: AL1 } });

    const q = data(await tool(access, "photos_delete_album", { album: AL2 }));
    await putBackupFile("Photos/library.json", JSON.stringify({ ...library, albums: [library.albums[0], { ...library.albums[1], photos: [P3, P4] }] }));
    expect(err(await tool(access, "confirm_action", { action_id: q.action_id }))).toMatch(/changed or no longer exists/);
    expect(await readCommands(env.BACKUP)).toHaveLength(1);
  });
});

describe("photos_delete", () => {
  it("needs confirm, then queues photos.delete for the phone", async () => {
    const p = data(await tool(access, "photos_delete", { photos: [P1, P3.toUpperCase(), P1] }));
    expect(p.pending).toBe(true);
    expect(p.will_do).toMatch(/2 photos/);
    expect(p.will_do).toMatch(/Google Drive trash/);
    expect(p.will_do).toMatch(/30 days/);
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
    const done = data(await tool(access, "confirm_action", { action_id: p.action_id }));
    expect(done.result.queued).toBe(true);
    expect(await last()).toMatchObject({ type: "photos.delete", args: { photoIds: [P1, P3] } });
  });

  it("takes 1 to 50 known photos", async () => {
    expect(err(await tool(access, "photos_delete", { photos: [] }))).toMatch(/at least one/i);
    const many = Array.from({ length: 51 }, (_, i) => `a1b2c3d4e5f6${String(i).padStart(4, "0")}`);
    expect(err(await tool(access, "photos_delete", { photos: many }))).toMatch(/too many/);
    expect(err(await tool(access, "photos_delete", { photos: [P1, "ffff000000000000"] }))).toMatch(/Unknown photo id: ffff000000000000/);
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
  });

  it("fails at confirm if a photo was deleted meanwhile", async () => {
    const p = data(await tool(access, "photos_delete", { photos: [P1, P2] }));
    await putBackupFile("Photos/library.json", JSON.stringify({ ...library, deleted: [P2] }));
    expect(err(await tool(access, "confirm_action", { action_id: p.action_id }))).toMatch(/changed or no longer exists/);
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
  });

  it("deleted photos disappear from search, people, categories and albums at once", async () => {
    const p = data(await tool(access, "photos_delete", { photos: [P1] }));
    data(await tool(access, "confirm_action", { action_id: p.action_id }));
    // Queued, not yet applied by the phone: already hidden.
    expect(ids(data(await tool(access, "photos_search", {})))).toEqual([P2, P3, P4]);
    expect(ids(data(await tool(access, "photos_search", { query: "barca" })))).toEqual([]);
    expect(err(await tool(access, "photos_get", { photo: P1 }))).toMatch(/Unknown photo id/);
    const people = data(await tool(access, "photos_people", {})).people;
    expect(people.find((x: any) => x.cluster === 1)).toMatchObject({ photos: 1, cover: P4 });
    const cats = data(await tool(access, "photos_categories", { min: 1 })).categories;
    expect(cats.find((c: any) => c.t === "blue")).toMatchObject({ n: 1, cover: P3 });
    expect(data(await tool(access, "photos_categories", {})).categories, "the manifest's list, recounted: both now under 2").toEqual([]);
    const albums = data(await tool(access, "photos_albums", {})).albums;
    expect(albums[0]).toMatchObject({ name: "Sicilia", count: 1 });
    // Applied by the phone (library.json deleted), the manifest still lists it: still hidden.
    await env.BACKUP.delete(COMMANDS_INBOX_KEY);
    await putBackupFile("Photos/library.json", JSON.stringify({ ...library, favorites: [], deleted: [P2] }));
    expect(ids(data(await tool(access, "photos_search", {})))).toEqual([P1, P3, P4]);
    expect(data(await tool(access, "photos_categories", { min: 1 })).categories.find((c: any) => c.t === "red")).toBeUndefined();
  });
});

describe("photo edits (non-destructive, applied by the phone)", () => {
  const editFile = (id: string, x: Record<string, unknown>) => putBackupFile(`Photos/edits/${id}.json`, JSON.stringify({
    v: 1, id, path: "x.jpg", updated: "2026-12-12T10:00:00Z", metaVersion: 1, date: null, location: null, rotate: 0, render: null, recipe: {}, videoTrim: null, ...x,
  }));
  const info = async (id: string) => {
    const r = (await tool(access, "photos_get", { photo: id })) as any;
    expect(r.isError).toBe(false);
    return JSON.parse(r.content[r.content.length - 1].text);
  };

  it("are listed with their kinds: three writes, revert confirmed", async () => {
    const list = (await (await rpc(access, "tools/list")).json()) as any;
    const byName = new Map<string, any>(list.result.tools.map((x: any) => [x.name, x]));
    for (const n of ["photos_set_date", "photos_set_location", "photos_rotate"]) {
      expect(byName.get(n)?.annotations, n).toMatchObject({ readOnlyHint: false, destructiveHint: false });
    }
    expect(byName.get("photos_revert")?.annotations.destructiveHint).toBe(true);
  });

  it("photos_set_date queues the local time, normalised to seconds", async () => {
    const r = data(await tool(access, "photos_set_date", { photo: P1.toUpperCase(), date: "2019-08-15T21:30" }));
    expect(r.will_do).toBe(`Photo ${P1}: date and time 2019-08-15T21:30:00`);
    expect(await last()).toMatchObject({ type: "photos.set_date", args: { photoId: P1, date: "2019-08-15T21:30:00" } });
    data(await tool(access, "photos_set_date", { photo: P3, date: "2024-02-29T23:59:59" }));
    expect((await last()).args).toEqual({ photoId: P3, date: "2024-02-29T23:59:59" });
    data(await tool(access, "photos_set_date", { photo: P2, date: "2000-02-29T00:00" }));
    expect((await last()).args).toEqual({ photoId: P2, date: "2000-02-29T00:00:00" });
  });

  it("photos_set_date refuses impossible dates, a bare date and unknown photos", async () => {
    for (const d of ["2023-02-29T10:00:00", "1900-02-29T10:00", "2024-04-31T10:00", "2024-13-01T10:00", "2024-00-10T10:00", "2024-01-01T24:00", "2024-01-01T10:60", "2024-01-01T10:00:60"]) {
      expect(err(await tool(access, "photos_set_date", { photo: P1, date: d })), d).toMatch(/not a real date/);
    }
    expect(err(await tool(access, "photos_set_date", { photo: P1, date: "2024-08-10" }))).toMatch(/time too/);
    for (const d of ["yesterday", "10/08/2024 18:30", "2024-08-10T18", "2024-8-10T18:30"]) {
      expect(err(await tool(access, "photos_set_date", { photo: P1, date: d })), d).toMatch(/not a date and time/);
    }
    expect(err(await tool(access, "photos_set_date", { photo: P1, date: "1825-12-31T10:00" }))).toMatch(/1826 and 2100/);
    expect(err(await tool(access, "photos_set_date", { photo: P1, date: "2101-01-01T10:00" }))).toMatch(/1826 and 2100/);
    expect(err(await tool(access, "photos_set_date", { photo: "ffff000000000000", date: "2024-08-10T18:30" }))).toMatch(/Unknown photo id/);
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
  });

  it("photos_set_location queues coordinates rounded to 6 decimals; out of range is refused", async () => {
    const r = data(await tool(access, "photos_set_location", { photo: P2, lat: 38.19381374, lon: -15.55401526 }));
    expect(r.will_do).toBe(`Photo ${P2}: location 38.193814, -15.554015`);
    expect(await last()).toMatchObject({ type: "photos.set_location", args: { photoId: P2, lat: 38.193814, lon: -15.554015 } });
    data(await tool(access, "photos_set_location", { photo: P3, lat: -90, lon: 180 }));
    expect((await last()).args).toEqual({ photoId: P3, lat: -90, lon: 180 });
    const before = (await readCommands(env.BACKUP)).length;
    expect(err(await tool(access, "photos_set_location", { photo: P1, lat: 90.5, lon: 10 }))).toMatch(/lat.*at most 90/);
    expect(err(await tool(access, "photos_set_location", { photo: P1, lat: 10, lon: -181 }))).toMatch(/lon.*at least -180/);
    expect(err(await tool(access, "photos_set_location", { photo: P1, lat: "45", lon: 10 }))).toMatch(/lat.*number/);
    expect(err(await tool(access, "photos_set_location", { photo: P1, lat: 45 }))).toMatch(/lon/);
    expect(err(await tool(access, "photos_set_location", { photo: "ffff000000000000", lat: 45, lon: 10 }))).toMatch(/Unknown photo id/);
    expect(await readCommands(env.BACKUP)).toHaveLength(before);
  });

  it("photos_rotate queues clockwise quarter turns (-90 becomes 270) and refuses videos", async () => {
    data(await tool(access, "photos_rotate", { photo: P1, degrees: 90 }));
    expect(await last()).toMatchObject({ type: "photos.rotate", args: { photoId: P1, degrees: 90 } });
    const r = data(await tool(access, "photos_rotate", { photo: P2, degrees: -90 }));
    expect(r.will_do).toBe(`Photo ${P2}: rotate 270° clockwise`);
    expect((await last()).args).toEqual({ photoId: P2, degrees: 270 });
    data(await tool(access, "photos_rotate", { photo: P4, degrees: 180 }));
    expect((await last()).args).toEqual({ photoId: P4, degrees: 180 });
    for (const d of [45, 0, -180, 360]) expect(err(await tool(access, "photos_rotate", { photo: P1, degrees: d })), String(d)).toMatch(/degrees/);
    expect(err(await tool(access, "photos_rotate", { photo: P3, degrees: 90 }))).toMatch(/video/);
    expect(err(await tool(access, "photos_rotate", { photo: "ffff000000000000", degrees: 90 }))).toMatch(/Unknown photo id/);
    expect(await readCommands(env.BACKUP)).toHaveLength(3);
  });

  it("photos_revert needs confirm, then queues photos.revert for the pinned photo", async () => {
    const p = data(await tool(access, "photos_revert", { photo: P1.toUpperCase() }));
    expect(p.pending).toBe(true);
    expect(p.will_do).toBe(`Revert photo ${P1} to the original: removes all edits (crop, adjustments, filters, markup, trim, rotation) and restores the original date and location`);
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
    const done = data(await tool(access, "confirm_action", { action_id: p.action_id }));
    expect(done.result.queued).toBe(true);
    expect(await last()).toMatchObject({ type: "photos.revert", args: { photoId: P1 } });
    expect((await last()).args).toEqual({ photoId: P1 });
    expect(err(await tool(access, "photos_revert", { photo: "ffff000000000000" }))).toMatch(/Unknown photo id/);
  });

  it("photos_revert fails at confirm if the photo was deleted or changed meanwhile", async () => {
    const gone = data(await tool(access, "photos_revert", { photo: P4 }));
    const moved = data(await tool(access, "photos_revert", { photo: P2 }));
    await putBackupFile("Photos/library.json", JSON.stringify({ ...library, deleted: [P4] }));
    expect(err(await tool(access, "confirm_action", { action_id: gone.action_id }))).toMatch(/changed or no longer exists/);
    const next = { ...manifest, photos: manifest.photos.map((x) => (x.id === P2 ? { ...x, path: "2023/renamed.jpg" } : x)) };
    await env.BACKUP.put(PREFIX + "manifest.json", JSON.stringify(next));
    expect(err(await tool(access, "confirm_action", { action_id: moved.action_id }))).toMatch(/changed or no longer exists/);
    expect(await readCommands(env.BACKUP)).toHaveLength(0);
  });

  it("photos_get shows the backed-up edit recipe; unedited photos have no `edited`", async () => {
    await editFile(P1, { date: "2019-08-15T21:30:00", location: { lat: 38.1, lon: 15.5 }, rotate: 90, render: `${P1}.jpg`, recipe: { exposure: 0.3 }, originalDate: "2024-08-10T18:30:00" });
    await editFile(P3, { videoTrim: { start: 1.5, end: 8 } });
    expect((await info(P1)).edited).toEqual({ date: "2019-08-15T21:30:00", location: { lat: 38.1, lon: 15.5 }, rotate: 90, pixels: true });
    expect((await info(P3)).edited).toEqual({ videoTrim: { start: 1.5, end: 8 } });
    expect((await info(P2)).edited).toBeUndefined();
    // A recipe that edits nothing, one for another id, or a broken file: no edits.
    await editFile(P2, {});
    expect((await info(P2)).edited).toBeUndefined();
    await editFile(P4, { id: P2, rotate: 180 });
    expect((await info(P4)).edited).toBeUndefined();
    await putBackupFile(`Photos/edits/${P4}.json`, "{nope");
    expect((await info(P4)).edited).toBeUndefined();
    await editFile(P4, { rotate: 45, date: "yesterday", location: { lat: 200, lon: 0 } });
    expect((await info(P4)).edited).toBeUndefined();
  });

  it("photos_get applies the queued edit commands on top, oldest first", async () => {
    await editFile(P1, { date: "2019-08-15T21:30:00", rotate: 90, render: `${P1}.jpg` });
    data(await tool(access, "photos_rotate", { photo: P1, degrees: 270 }));
    expect((await info(P1)).edited).toEqual({ date: "2019-08-15T21:30:00", pixels: true, pending: true });
    data(await tool(access, "photos_set_date", { photo: P1, date: "2020-01-01T08:00" }));
    data(await tool(access, "photos_set_location", { photo: P1, lat: 45, lon: 9 }));
    data(await tool(access, "photos_rotate", { photo: P1, degrees: -90 }));
    expect((await info(P1)).edited).toEqual({ date: "2020-01-01T08:00:00", location: { lat: 45, lon: 9 }, rotate: 270, pixels: true, pending: true });
    // Revert clears everything, later edits count again.
    const p = data(await tool(access, "photos_revert", { photo: P1 }));
    data(await tool(access, "confirm_action", { action_id: p.action_id }));
    expect((await info(P1)).edited).toBeUndefined();
    data(await tool(access, "photos_rotate", { photo: P1, degrees: 180 }));
    expect((await info(P1)).edited).toEqual({ rotate: 180, pending: true });
    // Other photos are untouched; a queued edit alone shows too.
    expect((await info(P2)).edited).toBeUndefined();
    data(await tool(access, "photos_set_location", { photo: P4, lat: -33.8688, lon: 151.2093 }));
    expect((await info(P4)).edited).toEqual({ location: { lat: -33.8688, lon: 151.2093 }, pending: true });
    // Applied by the phone: the inbox is empty, the backup has the recipe.
    await env.BACKUP.delete(COMMANDS_INBOX_KEY);
    await editFile(P4, { location: { lat: -33.8688, lon: 151.2093 } });
    expect((await info(P4)).edited).toEqual({ location: { lat: -33.8688, lon: 151.2093 } });
  });
});
