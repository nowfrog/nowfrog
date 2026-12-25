import { Hono } from "hono";

/**
 * Read-only Photos data published by the PC pipeline (tools/photos) to R2 photos/v1/:
 * manifest.json, embeddings.f16, the search vocabulary (vocab.json + vocab.f16), immutable thumbnail packs and the
 * Atlas files (atlas/atlas.json, atlas/shapes.json, atlas/flags/<iso2>.png, atlas/countries/<ISO3>.json: places and
 * boundaries, no photo pixels).
 * Mounted behind the app token. There are deliberately no large, video or original routes: originals come from Drive.
 */
type Env = { Bindings: { BACKUP: R2Bucket } };
const PREFIX = "photos/v1/";
const PACK_NAME = /^p\d{4}\.bin$/;
const FLAG_NAME = /^[a-z]{2}\.png$/;
const COUNTRY_PACK = /^[A-Z]{3}$/;

export const photos = new Hono<Env>();

function etagMatches(header: string | undefined, etag: string): boolean {
  if (!header) return false;
  const bare = etag.replace(/^W\//, "");
  return header.split(",").some((t) => t.trim() === "*" || t.trim().replace(/^W\//, "") === bare);
}

/** Whole object with ETag / If-None-Match support. */
async function serve(bucket: R2Bucket, key: string, ifNoneMatch: string | undefined, headers: Record<string, string>) {
  const head = await bucket.head(key);
  if (!head) return Response.json({ error: "Not found" }, { status: 404 });
  const common = { ETag: head.httpEtag, ...headers };
  if (etagMatches(ifNoneMatch, head.httpEtag)) return new Response(null, { status: 304, headers: common });
  const obj = await bucket.get(key);
  if (!obj) return Response.json({ error: "Not found" }, { status: 404 });
  return new Response(obj.body, { headers: { ...common, "Content-Length": String(obj.size) } });
}

/** Parse a single `bytes=` range against a size: [start, end] inclusive, "invalid" (416) or null (ignore). */
export function parseRange(header: string | undefined, size: number): [number, number] | "invalid" | null {
  if (!header) return null;
  const m = /^bytes=(\d*)-(\d*)$/.exec(header.trim());
  if (!m || (m[1] === "" && m[2] === "")) return null;
  let start: number, end: number;
  if (m[1] === "") {
    const n = Number(m[2]);
    if (n === 0) return "invalid";
    start = Math.max(0, size - n);
    end = size - 1;
  } else {
    start = Number(m[1]);
    end = m[2] === "" ? size - 1 : Math.min(Number(m[2]), size - 1);
  }
  if (start >= size || end < start) return "invalid";
  return [start, end];
}

photos.get("/manifest", (c) =>
  serve(c.env.BACKUP, PREFIX + "manifest.json", c.req.header("If-None-Match"), {
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": "private, no-cache",
  }));

photos.get("/embeddings", (c) =>
  serve(c.env.BACKUP, PREFIX + "embeddings.f16", c.req.header("If-None-Match"), {
    "Content-Type": "application/octet-stream",
    "Cache-Control": "private, no-cache",
  }));

photos.get("/vocab", (c) =>
  serve(c.env.BACKUP, PREFIX + "vocab.json", c.req.header("If-None-Match"), {
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": "private, no-cache",
  }));

photos.get("/vocab-vectors", (c) =>
  serve(c.env.BACKUP, PREFIX + "vocab.f16", c.req.header("If-None-Match"), {
    "Content-Type": "application/octet-stream",
    "Cache-Control": "private, no-cache",
  }));

photos.get("/atlas", (c) =>
  serve(c.env.BACKUP, PREFIX + "atlas/atlas.json", c.req.header("If-None-Match"), {
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": "private, no-cache",
  }));

photos.get("/atlas/shapes", (c) =>
  serve(c.env.BACKUP, PREFIX + "atlas/shapes.json", c.req.header("If-None-Match"), {
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": "private, no-cache",
  }));

photos.get("/atlas/flags/:name", (c) => {
  const name = c.req.param("name");
  if (!FLAG_NAME.test(name)) return c.json({ error: "Bad flag name" }, 400);
  return serve(c.env.BACKUP, PREFIX + "atlas/flags/" + name, c.req.header("If-None-Match"), {
    "Content-Type": "image/png",
    "Cache-Control": "private, no-cache",
  });
});

// Every region and unit of a country (names, outlines): marking places by hand in the app.
photos.get("/atlas/countries/:iso", (c) => {
  const iso = c.req.param("iso");
  if (!COUNTRY_PACK.test(iso)) return c.json({ error: "Bad country" }, 400);
  return serve(c.env.BACKUP, PREFIX + "atlas/countries/" + iso + ".json", c.req.header("If-None-Match"), {
    "Content-Type": "application/json; charset=utf-8",
    "Cache-Control": "private, no-cache",
  });
});

photos.get("/packs/:name", async (c) => {
  const name = c.req.param("name");
  if (!PACK_NAME.test(name)) return c.json({ error: "Bad pack name" }, 400);
  const key = PREFIX + "packs/" + name;
  const headers = {
    "Content-Type": "application/octet-stream",
    "Cache-Control": "private, max-age=31536000, immutable",
    "Accept-Ranges": "bytes",
  };
  const range = c.req.header("Range");
  if (!range) return serve(c.env.BACKUP, key, c.req.header("If-None-Match"), headers);
  const head = await c.env.BACKUP.head(key);
  if (!head) return c.json({ error: "Not found" }, 404);
  const r = parseRange(range, head.size);
  if (r === null) return serve(c.env.BACKUP, key, undefined, headers);
  if (r === "invalid") return new Response(null, { status: 416, headers: { ...headers, "Content-Range": `bytes */${head.size}` } });
  const [start, end] = r;
  const obj = await c.env.BACKUP.get(key, { range: { offset: start, length: end - start + 1 } });
  if (!obj) return c.json({ error: "Not found" }, 404);
  return new Response(obj.body, {
    status: 206,
    headers: { ...headers, ETag: head.httpEtag, "Content-Range": `bytes ${start}-${end}/${head.size}`, "Content-Length": String(end - start + 1) },
  });
});
