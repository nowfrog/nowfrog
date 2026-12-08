import { SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { encodePath, sha256Hex, token } from "./helpers";

async function call(method: string, path: string, body?: Uint8Array, sha?: string) {
  const headers: Record<string, string> = { Authorization: `Bearer ${await token()}` };
  if (sha) headers["x-sha256"] = sha;
  return SELF.fetch(`https://w${path}`, { method, headers, body });
}

async function manifest() {
  return (await (await call("GET", "/backup/manifest")).json()) as { path: string; sha256: string; size: number }[];
}

describe("backup", () => {
  const name = "Voice Memos/Idea città 🐸.m4a";
  const bytes = new TextEncoder().encode("memo bytes");

  it("stores a file with a unicode path and lists it", async () => {
    const sha = await sha256Hex(bytes);
    expect((await call("PUT", `/backup/files/${encodePath(name)}`, bytes, sha)).status).toBe(204);
    expect(await manifest()).toContainEqual({ path: name, sha256: sha, size: bytes.length });
    const back = await call("GET", `/backup/files/${encodePath(name)}`);
    expect(back.status).toBe(200);
    expect(new Uint8Array(await back.arrayBuffer())).toEqual(bytes);
  });

  it("rejects a hash mismatch", async () => {
    const r = await call("PUT", `/backup/files/${encodePath("Journal/x.md")}`, bytes, "0".repeat(64));
    expect(r.status).toBe(400);
  });

  it("rejects path traversal and backslashes", async () => {
    const sha = await sha256Hex(bytes);
    for (const p of ["..%2Fx", "a/..%2F..%2Fx", "a%5Cb", "%2Fabs"]) {
      expect((await call("PUT", `/backup/files/${p}`, bytes, sha)).status, p).toBe(400);
    }
  });

  it("deletes a file", async () => {
    const sha = await sha256Hex(bytes);
    await call("PUT", `/backup/files/${encodePath("RSS/feeds.opml")}`, bytes, sha);
    expect((await call("DELETE", `/backup/files/${encodePath("RSS/feeds.opml")}`)).status).toBe(204);
    expect((await manifest()).map((e) => e.path)).not.toContain("RSS/feeds.opml");
    expect((await call("GET", `/backup/files/${encodePath("RSS/feeds.opml")}`)).status).toBe(404);
  });
});
