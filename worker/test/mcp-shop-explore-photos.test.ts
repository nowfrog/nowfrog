import { beforeEach, describe, expect, it } from "vitest";
import { contentPhotoId } from "../src/mcp/tools/server-write";
import { connect, rpc, tool } from "./mcp-helpers";
import { data, err, fake, installFake, json, share, writes, type Call } from "./mcp-fake";

/** Photos Claude has, sent straight to the server-backed sections: FrogShop item photos and ExploreIT uploads. */

installFake();

const JPEG = new Uint8Array([0xff, 0xd8, 0xff, 0xe0, 0, 0x10, 0x4a, 0x46, 0x49, 0x46, 0, 1, 2, 3]);
const JPEG2 = new Uint8Array([0xff, 0xd8, 0xff, 0xe1, 9, 9, 9]);
const PNG = new Uint8Array([0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a, 0, 0, 0, 0x0d, 0x49, 0x48, 0x44, 0x52]);
const WEBP = new TextEncoder().encode("RIFF\u0000\u0000\u0000\u0000WEBPVP8 ");
const GIF = new TextEncoder().encode("GIF89a........");

function b64(b: Uint8Array): string {
  let bin = "";
  for (let i = 0; i < b.length; i += 0x8000) bin += String.fromCharCode(...b.subarray(i, i + 0x8000));
  return btoa(bin);
}

function bigJpeg(n: number): Uint8Array {
  const b = new Uint8Array(n);
  b.set([0xff, 0xd8, 0xff, 0xe0]);
  return b;
}

async function upload(c: Call): Promise<{ fields: Record<string, string>; name: string; type: string; bytes: Uint8Array }> {
  const form = c.body as FormData;
  const fields: Record<string, string> = {};
  let file: File | undefined;
  for (const [k, v] of form.entries()) {
    if (typeof v === "string") fields[k] = v;
    else file = v as File;
  }
  return { fields, name: file!.name, type: file!.type, bytes: new Uint8Array(await file!.arrayBuffer()) };
}

describe("tools/list", () => {
  it("lists the photo tools as large-input writes", async () => {
    const t = await connect();
    const list = (await (await rpc(t.access_token, "tools/list")).json()) as any;
    const byName = new Map<string, any>(list.result.tools.map((x: any) => [x.name, x]));
    for (const n of ["shop_create_item", "shop_add_photo", "exploreit_upload_photo"]) {
      expect(byName.get(n)?.annotations, n).toMatchObject({ readOnlyHint: false, destructiveHint: false });
      expect(Object.keys(byName.get(n).inputSchema.properties), n).toEqual(expect.arrayContaining(["photo_base64", "photo_url"]));
    }
    expect(byName.get("shop_add_photo").description).toMatch(/JPEG only.*2 MB/);
    expect(byName.get("exploreit_upload_photo").description).toMatch(/JPEG, PNG or WebP.*10 MB/);
  });
});

// MARK: FrogShop

let items: Record<number, any>;
let nextPhoto: number;

function photoPosts(id?: number): Call[] {
  return fake.calls.filter((c) => c.method === "POST" && /\/api\/oggetto\/\d+\/foto$/.test(c.url) && (id === undefined || c.url === `https://fs.test/api/oggetto/${id}/foto`));
}

describe("FrogShop photos", () => {
  beforeEach(() => {
    nextPhoto = 900;
    items = {
      10: { oggetto: { id: 10, titolo: "Lego 6080 Castle", stato: "in_vendita" }, annunci: [], foto: [{ id: 700 }] },
      11: { oggetto: { id: 11, titolo: "Old lamp", stato: "non_listato" }, annunci: [], foto: [] },
    };
    fake.routes = (c) => {
      if (c.url === "https://fs.test/api/specchio") {
        return json({ completo: true, righe: { recipiente: [{ id: 1, numero: 12, nome: "Scatola" }], oggetto: [], annuncio: [], oggetto_annuncio: [] } });
      }
      const m = c.url.match(/^https:\/\/fs\.test\/api\/oggetto\/(\d+)$/);
      if (m && c.method === "GET") return items[Number(m[1])] ? json(items[Number(m[1])]) : json({ errore: "non trovato" }, 404);
      if (c.url === "https://fs.test/api/articolo") return json({ oggetto_id: 50, annuncio_id: 500 });
      const f = c.url.match(/^https:\/\/fs\.test\/api\/oggetto\/(\d+)\/foto$/);
      if (f && c.method === "POST") return json({ foto_id: nextPhoto++ });
      if (c.url === "https://img.test/lamp.jpg") return new Response(JPEG2);
      if (c.url === "https://img.test/lamp.png") return new Response(PNG);
      return undefined;
    };
  });

  it("creates an item with its cover photo: the item first, then the raw JPEG like the app", async () => {
    await share();
    const t = await connect();
    const d = data(await tool(t.access_token, "shop_create_item", { title: "Lamp", container: 12, photo_base64: b64(JPEG) }));
    expect(d).toEqual({ id: 50, listing_id: 500, title: "Lamp", photo_id: 900 });
    const w = writes();
    expect(w.map((c) => c.url)).toEqual(["https://fs.test/api/articolo", "https://fs.test/api/oggetto/50/foto"]);
    expect(w[0].body).toMatchObject({ titolo: "Lamp", recipiente_id: 1 });
    const up = w[1];
    expect(up.headers["content-type"]).toBe("image/jpeg");
    expect(up.headers.cookie).toBe("sessione=fs-cookie");
    expect([...(up.body as Uint8Array)]).toEqual([...JPEG]);
  });

  it("creates without a photo as before, and checks the photo before creating anything", async () => {
    await share();
    const t = await connect();
    expect(data(await tool(t.access_token, "shop_create_item", { title: "Lamp" }))).toEqual({ id: 50, listing_id: 500, title: "Lamp" });
    expect(photoPosts()).toHaveLength(0);
    fake.calls = [];
    expect(err(await tool(t.access_token, "shop_create_item", { title: "Lamp", photo_base64: b64(PNG) }))).toMatch(/not a JPEG image \(it is PNG\)/);
    expect(err(await tool(t.access_token, "shop_create_item", { title: "Lamp", photo_base64: b64(bigJpeg(2_000_001)) }))).toMatch(/at most 2 MB/);
    expect(err(await tool(t.access_token, "shop_create_item", { title: "Lamp", photo_base64: b64(JPEG), photo_url: "https://img.test/lamp.jpg" }))).toMatch(/not both/);
    expect(writes()).toHaveLength(0);
  });

  it("says the item exists when only its photo failed", async () => {
    await share();
    const t = await connect();
    const base = fake.routes;
    fake.routes = (c) => (c.url.endsWith("/foto") ? json({ errore: "boom" }, 500) : base(c));
    const e = err(await tool(t.access_token, "shop_create_item", { title: "Lamp", photo_base64: b64(JPEG) }));
    expect(e).toContain("The item was created (id 50)");
    expect(e).toContain("shop_add_photo");
  });

  it("adds a photo after the others, from base64 or an address", async () => {
    await share();
    const t = await connect();
    expect(data(await tool(t.access_token, "shop_add_photo", { id: 10, photo_base64: b64(JPEG) })))
      .toEqual({ id: 10, title: "Lego 6080 Castle", photo_id: 900, position: 2, cover: false, bytes: JPEG.length });
    expect(data(await tool(t.access_token, "shop_add_photo", { id: 11, photo_url: "https://img.test/lamp.jpg" })))
      .toMatchObject({ id: 11, photo_id: 901, position: 1, cover: true });
    const ups = photoPosts();
    expect(ups.map((c) => c.url)).toEqual(["https://fs.test/api/oggetto/10/foto", "https://fs.test/api/oggetto/11/foto"]);
    expect([...(ups[1].body as Uint8Array)]).toEqual([...JPEG2]);
  });

  it("reports a photo already on the item and refuses one on another item, a PNG, a big file or a missing item", async () => {
    await share();
    const t = await connect();
    const base = fake.routes;
    fake.routes = (c) => (c.url === "https://fs.test/api/oggetto/10/foto" ? json({ foto_id: 700 }) : base(c));
    expect(data(await tool(t.access_token, "shop_add_photo", { id: 10, photo_base64: b64(JPEG) }))).toMatchObject({ photo_id: 700, already_there: true });
    fake.routes = (c) => (c.url === "https://fs.test/api/oggetto/11/foto" ? json({ errore: "questa foto e' gia' su «Lego 6080 Castle»" }, 409) : base(c));
    expect(err(await tool(t.access_token, "shop_add_photo", { id: 11, photo_base64: b64(JPEG) }))).toBe("That photo is already on another FrogShop item («Lego 6080 Castle»).");
    fake.routes = base;
    fake.calls = [];
    expect(err(await tool(t.access_token, "shop_add_photo", { id: 11, photo_url: "https://img.test/lamp.png" }))).toMatch(/Convert it to JPEG/);
    expect(err(await tool(t.access_token, "shop_add_photo", { id: 11, photo_base64: b64(bigJpeg(2_100_000)) }))).toMatch(/2\.0 MB; FrogShop takes at most 2 MB/);
    expect(err(await tool(t.access_token, "shop_add_photo", { id: 11 }))).toMatch(/photo_base64 or photo_url/);
    expect(err(await tool(t.access_token, "shop_add_photo", { id: 99, photo_base64: b64(JPEG) }))).toMatch(/404/);
    expect(photoPosts()).toHaveLength(0);
  });
});

// MARK: ExploreIT

let photos: any[];
let settings: Record<string, any>;

function explorePosts(): Call[] {
  return fake.calls.filter((c) => c.method === "POST" && c.url === "https://ex.test/api/photos");
}

describe("ExploreIT upload", () => {
  beforeEach(() => {
    photos = [
      { id: "p1", filename: "a.jpg", hashtags: "#sea #sun", rating: 5, timestamp: 3000, created_at: 1 },
      { id: "p2", filename: "b.jpg", hashtags: "#sea", rating: 2, timestamp: 2000, created_at: 2 },
    ];
    settings = { row_texts: { value: '{"0":"First row"}', timestamp: 500 }, profile_photo_order: { value: "[]", timestamp: 500 } };
    fake.routes = (c) => {
      if (c.url === "https://ex.test/api/photos" && c.method === "GET") return json(photos);
      if (c.url === "https://ex.test/api/photos" && c.method === "POST") {
        const f = c.body as FormData;
        const id = String(f.get("id"));
        const file = f.get("photo") as File;
        const row = { id, filename: `${id}.${file.name.split(".").pop()}`, hashtags: String(f.get("hashtags")), rating: Number(f.get("rating")), timestamp: 9000, created_at: 9000 };
        return json(row, 201);
      }
      const s = c.url.match(/^https:\/\/ex\.test\/api\/settings\/(\w+)$/);
      if (s && c.method === "GET") return settings[s[1]] ? json(settings[s[1]]) : json({ value: null, timestamp: 0 });
      if (s && c.method === "PUT") return json({ success: true });
      if (c.url === "https://img.test/p.webp") return new Response(WEBP);
      if (c.url === "https://img.test/p.gif") return new Response(GIF);
      return undefined;
    };
  });

  it("uploads like the app: multipart photo, hashtags, rating and a client id, file named <id>.<ext>", async () => {
    await share();
    const t = await connect();
    const id = await contentPhotoId(PNG);
    expect(id).toMatch(/^[0-9a-f]{8}-[0-9a-f]{4}-8[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/);
    const d = data(await tool(t.access_token, "exploreit_upload_photo", { photo_base64: b64(PNG), hashtags: "Sea, #SUN sea", rating: 3 }));
    expect(d).toEqual({ photo: `${id}.png`, id, hashtags: "#sea #sun", rating: 3, liked: false, bytes: PNG.length });
    const ups = explorePosts();
    expect(ups).toHaveLength(1);
    expect(ups[0].headers.authorization).toBe("Bearer ex-tok");
    const u = await upload(ups[0]);
    expect(u.fields).toEqual({ hashtags: "#sea #sun", rating: "3", id });
    expect(u).toMatchObject({ name: `${id}.png`, type: "image/png" });
    expect([...u.bytes]).toEqual([...PNG]);
    // Not liked: the Profile is untouched.
    expect(fake.calls.some((c) => c.method === "PUT")).toBe(false);
  });

  it("takes WebP from an address and likes it", async () => {
    await share();
    const t = await connect();
    const id = await contentPhotoId(WEBP);
    const d = data(await tool(t.access_token, "exploreit_upload_photo", { photo_url: "https://img.test/p.webp", liked: true }));
    expect(d).toMatchObject({ photo: `${id}.webp`, rating: 5, liked: true, hashtags: "" });
    const u = await upload(explorePosts()[0]);
    expect(u).toMatchObject({ name: `${id}.webp`, type: "image/webp" });
    expect(u.fields.rating).toBe("5");
    // Like the app's upload: no settings are written (a new liked photo never moves a caption to another row).
    expect(fake.calls.some((c) => c.method === "PUT")).toBe(false);
  });

  it("reports the same image as already there and refuses formats the app would convert first", async () => {
    await share();
    const t = await connect();
    const id = await contentPhotoId(JPEG);
    photos.push({ id, filename: `${id}.jpg`, hashtags: "#old", rating: 0, timestamp: 100, created_at: 100 });
    expect(data(await tool(t.access_token, "exploreit_upload_photo", { photo_base64: b64(JPEG), hashtags: "#new" })))
      .toEqual({ photo: `${id}.jpg`, id, already_there: true, hashtags: "#old", rating: 0 });
    expect(err(await tool(t.access_token, "exploreit_upload_photo", { photo_url: "https://img.test/p.gif" }))).toMatch(/not a JPEG, PNG or WebP image/);
    expect(err(await tool(t.access_token, "exploreit_upload_photo", {}))).toMatch(/photo_base64 or photo_url/);
    expect(err(await tool(t.access_token, "exploreit_upload_photo", { photo_base64: b64(JPEG2), rating: 2, liked: true }))).toMatch(/not both/);
    expect(explorePosts()).toHaveLength(0);
  });

  it("uses the id the live Worker picked when it ignores the client's", async () => {
    await share();
    const t = await connect();
    const base = fake.routes;
    fake.routes = (c) => (c.url === "https://ex.test/api/photos" && c.method === "POST"
      ? json({ id: "server-id", filename: "server-id.jpg", hashtags: "", rating: 0, timestamp: 9000 }, 201) : base(c));
    expect(data(await tool(t.access_token, "exploreit_upload_photo", { photo_base64: b64(JPEG2) }))).toMatchObject({ id: "server-id", photo: "server-id.jpg" });
  });
});
