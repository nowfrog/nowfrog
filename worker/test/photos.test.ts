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
  });

  it("404 when nothing was uploaded", async () => {
    expect((await get("/photos/manifest")).status).toBe(404);
    expect((await get("/photos/embeddings")).status).toBe(404);
    expect((await get("/photos/packs/p0001.bin")).status).toBe(404);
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
