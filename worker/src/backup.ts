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
  return new URL(url).pathname.replace(/^\/backup\/files\//, "");
}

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
  const obj = await c.env.BACKUP.get(PREFIX + path);
  if (!obj) return c.json({ error: "Not found" }, 404);
  return new Response(obj.body, { headers: { "Content-Type": "application/octet-stream", "x-sha256": obj.customMetadata?.sha256 ?? "" } });
});

backup.delete("/files/*", async (c) => {
  const path = safePath(rawPath(c.req.url));
  if (!path) return c.json({ error: "Bad path" }, 400);
  // Soft delete: keep a copy under trash/<date>/ (cleared by an R2 lifecycle rule), so a bad client can't wipe the backup.
  const obj = await c.env.BACKUP.get(PREFIX + path);
  if (obj) {
    const day = new Date().toISOString().slice(0, 10);
    await c.env.BACKUP.put(`trash/${day}/${Date.now()}/${path}`, await obj.arrayBuffer(), { customMetadata: obj.customMetadata });
    await c.env.BACKUP.delete(PREFIX + path);
  }
  return c.body(null, 204);
});
