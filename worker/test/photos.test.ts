import { SELF, env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { token } from "./helpers";

const PREFIX = "photos/v1/";

async function get(path: string, headers: Record<string, string> = {}, auth = true) {
  const h: Record<string, string> = { ...headers };
  if (auth) h.Authorization = `Bearer ${await token()}`;
  return SELF.fetch(`https://w${path}`, { headers: h });
}

describe("photos", () => {
  it("needs auth", async () => {
    await env.BACKUP.put(PREFIX + "manifest.json", '{"version":1}');
    expect((await get("/photos/manifest", {}, false)).status).toBe(401);
    expect((await get("/photos/packs/p0001.bin", {}, false)).status).toBe(401);
    expect((await get("/photos/embeddings", {}, false)).status).toBe(401);
    expect((await get("/photos/vocab", {}, false)).status).toBe(401);
    expect((await get("/photos/vocab-vectors", {}, false)).status).toBe(401);
  });

  it("404 when nothing was uploaded", async () => {
    expect((await get("/photos/manifest")).status).toBe(404);
    expect((await get("/photos/embeddings")).status).toBe(404);
    expect((await get("/photos/packs/p0001.bin")).status).toBe(404);
    expect((await get("/photos/vocab")).status).toBe(404);
    expect((await get("/photos/vocab-vectors")).status).toBe(404);
  });

  it("serves the vocabulary and its vectors with ETag / 304", async () => {
    const vocab = { version: 1, model: "test", hash: "h", dim: 4, entries: [{ it: ["barca"], en: ["boat"], prompt: "a photo of a boat" }] };
    await env.BACKUP.put(PREFIX + "vocab.json", JSON.stringify(vocab));
    const r = await get("/photos/vocab");
    expect(r.status).toBe(200);
    expect(r.headers.get("Content-Type")).toContain("application/json");
    expect(r.headers.get("Cache-Control")).toBe("private, no-cache");
    expect(await r.json()).toEqual(vocab);
    const again = await get("/photos/vocab", { "If-None-Match": r.headers.get("ETag")! });
    expect(again.status).toBe(304);

    const bytes = new Uint8Array(8).map((_, i) => i * 3);
    await env.BACKUP.put(PREFIX + "vocab.f16", bytes);
    const v = await get("/photos/vocab-vectors");
    expect(v.status).toBe(200);
    expect(v.headers.get("Content-Type")).toBe("application/octet-stream");
    expect(v.headers.get("Cache-Control")).toBe("private, no-cache");
    expect(new Uint8Array(await v.arrayBuffer())).toEqual(bytes);
    const v304 = await get("/photos/vocab-vectors", { "If-None-Match": v.headers.get("ETag")! });
    expect(v304.status).toBe(304);
  });

  it("serves the Atlas files with ETag / 304, behind auth", async () => {
    expect((await get("/photos/atlas")).status).toBe(404);
    const atlas = { version: 1, countries: [], regions: [], provinces: [], units: [] };
    await env.BACKUP.put(PREFIX + "atlas/atlas.json", JSON.stringify(atlas));
    await env.BACKUP.put(PREFIX + "atlas/shapes.json", '{"version":1,"q":4,"world":[],"regions":[],"units":[]}');
    await env.BACKUP.put(PREFIX + "atlas/flags/it.png", new Uint8Array([137, 80, 78, 71]));
    expect((await get("/photos/atlas", {}, false)).status).toBe(401);
    expect((await get("/photos/atlas/shapes", {}, false)).status).toBe(401);
    expect((await get("/photos/atlas/flags/it.png", {}, false)).status).toBe(401);
    const r = await get("/photos/atlas");
    expect(r.status).toBe(200);
    expect(r.headers.get("Content-Type")).toContain("application/json");
    expect(await r.json()).toEqual(atlas);
    expect((await get("/photos/atlas", { "If-None-Match": r.headers.get("ETag")! })).status).toBe(304);
    const s = await get("/photos/atlas/shapes");
    expect(s.status).toBe(200);
    expect(((await s.json()) as { q: number }).q).toBe(4);
    const f = await get("/photos/atlas/flags/it.png");
    expect(f.status).toBe(200);
    expect(f.headers.get("Content-Type")).toBe("image/png");
    expect(new Uint8Array(await f.arrayBuffer())).toEqual(new Uint8Array([137, 80, 78, 71]));
    expect((await get("/photos/atlas/flags/fr.png")).status).toBe(404);
  });

  it("serves country packs and rejects bad country codes", async () => {
    await env.BACKUP.put(PREFIX + "atlas/countries/ITA.json", '{"version":1,"units":[]}');
    expect((await get("/photos/atlas/countries/ITA", {}, false)).status).toBe(401);
    const r = await get("/photos/atlas/countries/ITA");
    expect(r.status).toBe(200);
    expect(((await r.json()) as { version: number }).version).toBe(1);
    expect((await get("/photos/atlas/countries/FRA")).status).toBe(404);
    for (const n of ["ita", "IT", "ITAL", "..%2Fatlas", "ITA.json"]) {
      expect((await get("/photos/atlas/countries/" + n)).status, n).toBe(400);
    }
  });

  it("rejects bad flag names", async () => {
    for (const n of ["ITA.png", "it.svg", "..%2Fatlas.json", "i.png"]) {
      expect((await get("/photos/atlas/flags/" + n)).status, n).toBe(400);
    }
  });

  it("has no large, video or original routes", async () => {
    for (const path of ["/photos/large/x", "/photos/video/x", "/photos/originals/x", "/photos/original/x"]) {
      expect((await get(path)).status, path).toBe(404);
    }
  });

  it("serves the manifest with an ETag and 304 on If-None-Match", async () => {
    await env.BACKUP.put(PREFIX + "manifest.json", '{"version":1,"photos":[]}');
    const r = await get("/photos/manifest");
    expect(r.status).toBe(200);
    expect(r.headers.get("Content-Type")).toContain("application/json");
    expect(await r.json()).toEqual({ version: 1, photos: [] });
    const etag = r.headers.get("ETag");
    expect(etag).toBeTruthy();
    const again = await get("/photos/manifest", { "If-None-Match": etag! });
    expect(again.status).toBe(304);
    expect(await again.text()).toBe("");
    const other = await get("/photos/manifest", { "If-None-Match": '"other"' });
    expect(other.status).toBe(200);
    await other.arrayBuffer(); // an unread R2 body keeps miniflare's storage busy on Windows
  });

  it("serves embeddings as binary", async () => {
    const bytes = new Uint8Array(2048).map((_, i) => i % 251);
    await env.BACKUP.put(PREFIX + "embeddings.f16", bytes);
    const r = await get("/photos/embeddings");
    expect(r.status).toBe(200);
    expect(r.headers.get("Content-Type")).toBe("application/octet-stream");
    expect(new Uint8Array(await r.arrayBuffer())).toEqual(bytes);
  });

  it("rejects bad pack names", async () => {
    for (const name of ["p1.bin", "p00001.bin", "p0001.bin.exe", "x0001.bin", "..%2Fmanifest.json", "P0001.BIN"]) {
      expect((await get(`/photos/packs/${name}`)).status, name).toBe(400);
    }
  });

  it("serves a pack whole and by Range with exact bytes", async () => {
    const bytes = new Uint8Array(100).map((_, i) => i);
    await env.BACKUP.put(PREFIX + "packs/p0001.bin", bytes);
    const whole = await get("/photos/packs/p0001.bin");
    expect(whole.status).toBe(200);
    expect(whole.headers.get("Cache-Control")).toBe("private, max-age=31536000, immutable");
    expect(whole.headers.get("Accept-Ranges")).toBe("bytes");
    expect(new Uint8Array(await whole.arrayBuffer())).toEqual(bytes);

    const part = await get("/photos/packs/p0001.bin", { Range: "bytes=10-19" });
    expect(part.status).toBe(206);
    expect(part.headers.get("Content-Range")).toBe("bytes 10-19/100");
    expect(part.headers.get("Content-Length")).toBe("10");
    expect(new Uint8Array(await part.arrayBuffer())).toEqual(bytes.slice(10, 20));

    const tail = await get("/photos/packs/p0001.bin", { Range: "bytes=95-" });
    expect(tail.status).toBe(206);
    expect(new Uint8Array(await tail.arrayBuffer())).toEqual(bytes.slice(95));

    const suffix = await get("/photos/packs/p0001.bin", { Range: "bytes=-3" });
    expect(new Uint8Array(await suffix.arrayBuffer())).toEqual(bytes.slice(97));

    const past = await get("/photos/packs/p0001.bin", { Range: "bytes=200-300" });
    expect(past.status).toBe(416);
    expect(past.headers.get("Content-Range")).toBe("bytes */100");
  });

  it("has no write routes", async () => {
    const auth = { Authorization: `Bearer ${await token()}` };
    for (const [method, path] of [["PUT", "/photos/manifest"], ["POST", "/photos/packs/p0001.bin"], ["DELETE", "/photos/embeddings"]]) {
      const r = await SELF.fetch(`https://w${path}`, { method, headers: auth, body: method === "DELETE" ? undefined : "x" });
      expect(r.status, `${method} ${path}`).toBe(404);
    }
    expect(await env.BACKUP.get(PREFIX + "manifest.json")).toBeNull();
  });
});
