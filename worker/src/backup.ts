import { Hono } from "hono";

type Env = { Bindings: { BACKUP: R2Bucket } };
const PREFIX = "documents/";

/** Decoded relative path, or null when it could escape the backup folder. */
export function safePath(raw: string): string | null {
  let p: string;
  try {
    p = raw.split("/").map(decodeURIComponent).join("/");
  } catch {
    return null;
  }
  if (!p || p.startsWith("/") || p.includes("\\") || p.includes("\0")) return null;
  if (p.split("/").some((s) => s === "" || s === "." || s === "..")) return null;
  return p;
}

async function sha256Hex(data: ArrayBuffer): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", data);
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export const backup = new Hono<Env>();

backup.get("/manifest", async (c) => {
  const out: { path: string; sha256: string; size: number }[] = [];
  let cursor: string | undefined;
  do {
    const page = await c.env.BACKUP.list({ prefix: PREFIX, cursor, include: ["customMetadata"] });
    for (const o of page.objects) {
      out.push({ path: o.key.slice(PREFIX.length), sha256: o.customMetadata?.sha256 ?? "", size: o.size });
    }
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);
  return c.json(out);
});

function rawPath(url: string): string {
  return new URL(url).pathname.replace(/^\/backup\/(files|uploads)\//, "");
}

// Files bigger than one request can carry (the Workers limit is 100 MB) come in parts: R2 multipart uploads.
// POST /uploads/<path> (x-sha256 of the whole file) starts one; PUT …?uploadId=&part=N (x-sha256 of the part)
// sends each part; POST …?uploadId=&complete {parts} ends it; DELETE …?uploadId= drops it. Every part is checked
// against its own hash, and the whole file's hash is kept as its metadata, as for one-request files. R2 drops
// uploads never completed after a week.

backup.post("/uploads/*", async (c) => {
  const path = safePath(rawPath(c.req.url));
  if (!path) return c.json({ error: "Bad path" }, 400);
  const id = c.req.query("uploadId");
  if (id !== undefined && c.req.query("complete") !== undefined) {
    const { parts } = await c.req.json<{ parts: R2UploadedPart[] }>();
    if (!Array.isArray(parts) || !parts.length) return c.json({ error: "No parts" }, 400);
    try {
      await c.env.BACKUP.resumeMultipartUpload(PREFIX + path, id).complete(parts);
    } catch (e) {
      return c.json({ error: e instanceof Error ? e.message : "Could not complete" }, 400);
    }
    return c.body(null, 204);
  }
  const sha = (c.req.header("x-sha256") ?? "").toLowerCase();
  if (!/^[0-9a-f]{64}$/.test(sha)) return c.json({ error: "Missing hash" }, 400);
  const upload = await c.env.BACKUP.createMultipartUpload(PREFIX + path, { customMetadata: { sha256: sha } });
  return c.json({ uploadId: upload.uploadId });
});

backup.put("/uploads/*", async (c) => {
  const path = safePath(rawPath(c.req.url));
  const id = c.req.query("uploadId");
  const n = Number(c.req.query("part"));
  if (!path || !id || !Number.isInteger(n) || n < 1 || n > 10_000) return c.json({ error: "Bad request" }, 400);
  const body = await c.req.arrayBuffer();
  if ((c.req.header("x-sha256") ?? "").toLowerCase() !== await sha256Hex(body)) return c.json({ error: "Hash mismatch" }, 400);
  try {
    const part = await c.env.BACKUP.resumeMultipartUpload(PREFIX + path, id).uploadPart(n, body);
    return c.json(part);
  } catch (e) {
    return c.json({ error: e instanceof Error ? e.message : "Could not store the part" }, 400);
  }
});

backup.delete("/uploads/*", async (c) => {
  const path = safePath(rawPath(c.req.url));
  const id = c.req.query("uploadId");
  if (!path || !id) return c.json({ error: "Bad request" }, 400);
  try {
    await c.env.BACKUP.resumeMultipartUpload(PREFIX + path, id).abort();
  } catch {
    // already gone
  }
  return c.body(null, 204);
});

backup.put("/files/*", async (c) => {
  const path = safePath(rawPath(c.req.url));
  if (!path) return c.json({ error: "Bad path" }, 400);
  const expected = (c.req.header("x-sha256") ?? "").toLowerCase();
  const body = await c.req.arrayBuffer();
  const actual = await sha256Hex(body);
  if (expected !== actual) return c.json({ error: "Hash mismatch" }, 400);
  await c.env.BACKUP.put(PREFIX + path, body, { customMetadata: { sha256: actual } });
  return c.body(null, 204);
});

backup.get("/files/*", async (c) => {
  const path = safePath(rawPath(c.req.url));
  if (!path) return c.json({ error: "Bad path" }, 400);
  // ?offset=&length= reads a piece, so a big file comes back in parts the phone can write one at a time.
  const offset = c.req.query("offset"), length = c.req.query("length");
  const range = offset !== undefined && length !== undefined ? { offset: Number(offset), length: Number(length) } : undefined;
  if (range && (!Number.isSafeInteger(range.offset) || !Number.isSafeInteger(range.length) || range.offset < 0 || range.length < 1)) {
    return c.json({ error: "Bad range" }, 400);
  }
  const obj = await c.env.BACKUP.get(PREFIX + path, range ? { range } : undefined);
  if (!obj) return c.json({ error: "Not found" }, 404);
  return new Response(obj.body, {
    headers: { "Content-Type": "application/octet-stream", "x-sha256": obj.customMetadata?.sha256 ?? "", "x-size": String(obj.size) },
  });
});

backup.delete("/files/*", async (c) => {
  const path = safePath(rawPath(c.req.url));
  if (!path) return c.json({ error: "Bad path" }, 400);
  // Soft delete: keep a copy under trash/<date>/ (cleared by an R2 lifecycle rule), so a bad client can't wipe the backup.
  const obj = await c.env.BACKUP.get(PREFIX + path);
  if (obj) {
    const day = new Date().toISOString().slice(0, 10);
    // Streamed, not read whole: a big file wouldn't fit in the Worker's memory.
    const copy = new FixedLengthStream(obj.size);
    await Promise.all([
      c.env.BACKUP.put(`trash/${day}/${Date.now()}/${path}`, copy.readable, { customMetadata: obj.customMetadata }),
      obj.body.pipeTo(copy.writable),
    ]);
    await c.env.BACKUP.delete(PREFIX + path);
  }
  return c.body(null, 204);
});
