import { beforeEach, describe, expect, it } from "vitest";
import { connect, tool } from "./mcp-helpers";
import { data, err, fake, installFake, json, share, writes, type Call } from "./mcp-fake";

/** Cover photos through the connector: books_add / books_update (BookFrog uploadCover) and games_add / games_update (HalfFrog api/covers). */

installFake();

const JPEG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0, 0x10, 0x4a, 0x46, 0x49, 0x46, 0, 1, 2, 3]);
const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 0x0d, 0x49, 0x48, 0x44, 0x52]);
const GIF = new TextEncoder().encode("GIF89a........");

function heic(): Uint8Array {
  const compatible = ["mif1", "heic"];
  const size = 16 + compatible.length * 4;
  const b = new Uint8Array(size + 8);
  new DataView(b.buffer).setUint32(0, size);
  b.set(new TextEncoder().encode("ftyp" + "heic" + "\0\0\0\0" + compatible.join("")), 4);
  return b;
}

function b64(b: Uint8Array): string {
  let bin = "";
  for (let i = 0; i < b.length; i += 0x8000) bin += String.fromCharCode(...b.subarray(i, i + 0x8000));
  return btoa(bin);
}

/** Image addresses the tools may fetch. */
function images(c: Call): Response | undefined {
  if (c.url === "https://img.test/cover.png") return new Response(PNG);
  if (c.url === "https://img.test/cover.jpg") return new Response(JPEG);
  if (c.url === "https://img.test/cover.heic") return new Response(heic());
  if (c.url === "https://img.test/huge.jpg") {
    const big = new Uint8Array(8 * 1024 * 1024 + 10);
    big.set(JPEG);
    return new Response(big);
  }
  return undefined;
}

// MARK: Books

let books: any;

function bridge(action: string): Call[] {
  return fake.calls.filter((c) => c.url.startsWith("https://bk.test/") && c.method === "POST" && new URL(c.url).searchParams.get("action") === action);
}

function bridgeIndex(action: string): number {
  return fake.calls.findIndex((c) => c.url.startsWith("https://bk.test/") && new URL(c.url).searchParams.get("action") === action);
}

describe("Books: cover photos", () => {
  beforeEach(() => {
    books = {
      rev: 1,
      books: [
        { id: "b1", title: "Dune", authors: ["Frank Herbert"], status: "reading", cover: "cover_b1_1.jpg", coverUrl: "", updatedAt: 5 },
        { id: "b2", title: "Emma", authors: ["Jane Austen"], status: "read", cover: "", coverUrl: "https://covers.test/emma.jpg", updatedAt: 3 },
      ],
      lists: [],
    };
    fake.routes = (c) => {
      const img = images(c);
      if (img) return img;
      if (c.url.includes("action=library")) return json(books);
      if (c.url.includes("action=lookupISBN")) {
        return json({ items: [{ volumeInfo: { title: "Neuromancer", authors: ["William Gibson"], imageLinks: { thumbnail: "http://books.google/x.jpg" },
          industryIdentifiers: [{ type: "ISBN_13", identifier: "9780441569595" }] } }] });
      }
      if (c.url.includes("action=uploadCover")) return json({ success: true, cover: `cover_${c.body.bookId}_1767000000000.jpg`, rev: 2 });
      if (c.url.includes("bridge.php")) return json({ success: true });
      return undefined;
    };
  });

  it("books_update uploads the photo as a data URL like BookFrogAPI, replacing the uploaded cover", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "books_update", { book: "Dune", photo_base64: b64(JPEG) }));
    expect(bridge("uploadCover").map((c) => c.body)).toEqual([{ bookId: "b1", dataUrl: `data:image/jpeg;base64,${b64(JPEG)}` }]);
    // The link was already empty: nothing else is patched.
    expect(bridge("patchBook")).toHaveLength(0);
    expect(d).toMatchObject({ cover: "cover_b1_1767000000000.jpg", cover_bytes: JPEG.length, replaced_cover: "cover_b1_1.jpg", changed: ["cover"] });
  });

  it("books_update clears the cover link first, as the editor's photo picker does, and keeps PNG as it is", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "books_update", { book: "Emma", notes: "Re-read", photo_url: "https://img.test/cover.png" }));
    expect(bridge("patchBook").map((c) => c.body)).toEqual([{ id: "b2", fields: { notes: "Re-read", coverUrl: null } }]);
    expect(bridge("uploadCover")[0].body).toEqual({ bookId: "b2", dataUrl: `data:image/png;base64,${b64(PNG)}` });
    expect(bridgeIndex("patchBook")).toBeLessThan(bridgeIndex("uploadCover"));
    expect(d.changed).toEqual(["notes", "coverUrl", "cover"]);
    expect(d.replaced_cover).toBeUndefined();
  });

  it("books_add creates the book without the lookup's link, then uploads the photo for its new id", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "books_add", { isbn: "9780441569595", photo_base64: b64(JPEG) }));
    const book = bridge("createBook")[0].body.book;
    expect(book.title).toBe("Neuromancer");
    expect(book.coverUrl).toBeUndefined();
    expect(bridge("uploadCover")[0].body).toEqual({ bookId: book.id, dataUrl: `data:image/jpeg;base64,${b64(JPEG)}` });
    expect(bridgeIndex("createBook")).toBeLessThan(bridgeIndex("uploadCover"));
    expect(d).toMatchObject({ added: { id: book.id }, cover: `cover_${book.id}_1767000000000.jpg`, cover_bytes: JPEG.length });

    fake.calls = [];
    data(await tool(t.access_token, "books_add", { title: "No photo" }));
    expect(bridge("uploadCover")).toHaveLength(0);
  });

  it("refuses HEIC, GIF, over 8 MB, two sources or a link with a photo, before writing anything", async () => {
    await share();
    const t = await connect();
    expect(err(await tool(t.access_token, "books_update", { book: "Dune", photo_base64: b64(heic()) }))).toMatch(/JPEG, PNG or WebP.*HEIC.*Convert/);
    expect(err(await tool(t.access_token, "books_update", { book: "Dune", photo_url: "https://img.test/cover.heic" }))).toMatch(/Convert it to JPEG/);
    expect(err(await tool(t.access_token, "books_add", { title: "X", photo_base64: b64(GIF) }))).toMatch(/not a JPEG, PNG or WebP/);
    expect(err(await tool(t.access_token, "books_update", { book: "Dune", photo_url: "https://img.test/huge.jpg" }))).toMatch(/8 MB/);
    expect(err(await tool(t.access_token, "books_update", { book: "Dune", photo_base64: b64(JPEG), photo_url: "https://img.test/cover.jpg" }))).toMatch(/not both/);
    expect(err(await tool(t.access_token, "books_add", { title: "X", cover_url: "https://covers.test/x.jpg", photo_base64: b64(JPEG) }))).toMatch(/cover photo or a cover_url/);
    expect(writes().filter((c) => c.url.startsWith("https://bk.test/") && !c.url.includes("action=library"))).toHaveLength(0);
  });

  it("books_add says the book was added when only the cover upload fails", async () => {
    await share();
    const t = await connect();
    const base = fake.routes;
    fake.routes = (c) => (c.url.includes("action=uploadCover") ? json({ success: false, error: "Not a JPEG, PNG, WebP or GIF image" }, 400) : base(c));
    const e = err(await tool(t.access_token, "books_add", { title: "Solaris", photo_base64: b64(JPEG) }));
    const id = bridge("createBook")[0].body.book.id;
    expect(e).toContain(`"Solaris" was added (id ${id}) but its cover was not`);
    expect(e).toContain("Not a JPEG");
    expect(e).toContain("books_update");
  });
});

// MARK: Games

let games: Record<string, any>[] = [];

const IGDB = { id: 1942, name: "The Witcher 3", cover: { image_id: "co1wyy" }, platforms: [{ abbreviation: "PC" }] };

function gamePuts(): any[] {
  return fake.calls.filter((c) => c.url === "https://hf.test/api/games" && c.method === "POST").map((c) => c.body.game);
}

const coverUploads = () => fake.calls.filter((c) => c.url === "https://hf.test/api/covers" && c.method === "POST");

async function upload(c: Call) {
  const form = c.body as FormData;
  const fields: Record<string, string> = {};
  form.forEach((v, k) => {
    if (typeof v === "string") fields[k] = v;
  });
  const file = form.get("file") as File;
  return { fields, bytes: new Uint8Array(await file.arrayBuffer()), name: file.name, type: file.type };
}

describe("Games: cover photos", () => {
  beforeEach(() => {
    games = [
      { id: "g1", title: "Hades", platform: "Switch", status: "playing", tags: [], cover: "", coverUrl: "https://images.igdb.com/igdb/image/upload/t_cover_big/x.jpg", _ts: 1000 },
    ];
    fake.routes = (c) => {
      const img = images(c);
      if (img) return img;
      if (c.url === "https://hf.test/api/sync/state?since=0") {
        return json({ games: games.map((g) => ({ id: g.id, timestamp: g._ts, data: g })), tags: [], screenshots: [], deletedGames: [], cursor: 1, full: true });
      }
      if (c.url === "https://hf.test/api/games" && c.method === "POST") return json({ success: true, timestamp: c.body.game._ts, accepted: true });
      if (c.url === "https://hf.test/api/covers" && c.method === "POST") return json({ success: true, filename: (c.body as FormData).get("filename") });
      if (c.url === "https://hf.test/api/igdb/details") return json(IGDB);
      if (c.url === "https://hf.test/api/activity/batch") return json({ error: "Not found" }, 404);
      return undefined;
    };
  });

  it("games_update uploads a custom cover like GamesStore.setCustomCover, then points the record at it", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "games_update", { game: "Hades", photo_base64: b64(PNG) }));
    const ups = coverUploads();
    expect(ups).toHaveLength(1);
    expect(ups[0].headers.authorization).toBe("Bearer hf-tok");
    const u = await upload(ups[0]);
    expect(u.name).toMatch(/^cover_g1_[0-9a-z]+\.png$/);
    expect(u.fields).toEqual({ filename: u.name });
    expect(u.type).toBe("image/png");
    expect([...u.bytes]).toEqual([...PNG]);
    const [g] = gamePuts();
    expect(g).toMatchObject({ id: "g1", cover: u.name, coverUrl: "", title: "Hades" });
    expect(g._ts).toBeGreaterThan(1000);
    const callIndex = (url: string) => fake.calls.findIndex((c) => c.url === url && c.method === "POST");
    expect(callIndex("https://hf.test/api/covers")).toBeLessThan(callIndex("https://hf.test/api/games"));
    expect(fake.calls.some((c) => c.url.startsWith("https://hf.test/api/thumbs"))).toBe(false);
    expect(d).toMatchObject({ cover: u.name, cover_bytes: PNG.length });

    fake.calls = [];
    data(await tool(t.access_token, "games_update", { game: "Hades", notes: "x" }));
    expect(coverUploads()).toHaveLength(0);
  });

  it("games_add with IGDB and a photo keeps the custom cover and drops IGDB's link", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "games_add", { igdb_id: 1942, photo_url: "https://img.test/cover.jpg" }));
    const u = await upload(coverUploads()[0]);
    const [g] = gamePuts();
    expect(u.name).toBe(`cover_${g.id}_${u.name.split("_").pop()}`);
    expect(u.name).toMatch(/\.jpg$/);
    expect(u.type).toBe("image/jpeg");
    expect(g).toMatchObject({ title: "The Witcher 3", cover: u.name, coverUrl: "" });
    expect(d).toMatchObject({ added: { id: g.id }, cover: u.name });
  });

  it("refuses HEIC, GIF and a link with a photo before writing anything", async () => {
    await share();
    const t = await connect();
    expect(err(await tool(t.access_token, "games_update", { game: "Hades", photo_url: "https://img.test/cover.heic" }))).toMatch(/JPEG, PNG or WebP.*HEIC.*Convert/);
    expect(err(await tool(t.access_token, "games_add", { title: "X", photo_base64: b64(GIF) }))).toMatch(/not a JPEG, PNG or WebP/);
    expect(err(await tool(t.access_token, "games_update", { game: "Hades", cover_url: "https://x.test/c.jpg", photo_base64: b64(JPEG) }))).toMatch(/cover photo or a cover_url/);
    expect(writes().filter((c) => c.url.startsWith("https://hf.test/"))).toHaveLength(0);
  });
});
