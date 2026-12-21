import { SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { encodePath, sha256Hex, token } from "./helpers";

async function call(method: string, path: string, body?: Uint8Array | string, headers: Record<string, string> = {}) {
  return SELF.fetch(`https://w${path}`, { method, headers: { Authorization: `Bearer ${await token()}`, ...headers }, body });
}

const MiB = 1024 * 1024;
function bytesOf(n: number, seed: number): Uint8Array {
  const b = new Uint8Array(n);
  for (let i = 0; i < n; i++) b[i] = (i * 31 + seed) & 0xff;
  return b;
}

describe("backup of files too big for one request", () => {
  const name = "Music/Downloads/live set 🐸.m4a";
  const p1 = bytesOf(5 * MiB, 1), p2 = bytesOf(1234, 2);
  const whole = new Uint8Array([...p1, ...p2]);

  async function start(sha: string) {
    const r = await call("POST", `/backup/uploads/${encodePath(name)}`, undefined, { "x-sha256": sha });
    expect(r.status).toBe(200);
    return ((await r.json()) as { uploadId: string }).uploadId;
  }
  async function part(id: string, n: number, b: Uint8Array, sha?: string) {
    return call("PUT", `/backup/uploads/${encodePath(name)}?uploadId=${encodeURIComponent(id)}&part=${n}`, b,
                { "x-sha256": sha ?? await sha256Hex(b) });
  }

  it("is sent in parts, then listed whole with the file's hash, and read back in pieces", async () => {
    const sha = await sha256Hex(whole);
    const id = await start(sha);
    const parts = [];
    for (const [n, b] of [[1, p1], [2, p2]] as const) {
      const r = await part(id, n, b);
      expect(r.status).toBe(200);
      parts.push(await r.json());
    }
    const done = await call("POST", `/backup/uploads/${encodePath(name)}?uploadId=${encodeURIComponent(id)}&complete`,
                            JSON.stringify({ parts }), { "Content-Type": "application/json" });
    expect(done.status).toBe(204);

    const list = (await (await call("GET", "/backup/manifest")).json()) as { path: string; sha256: string; size: number }[];
    expect(list).toContainEqual({ path: name, sha256: sha, size: whole.length });

    // a piece: offset and length
    const piece = await call("GET", `/backup/files/${encodePath(name)}?offset=${5 * MiB - 2}&length=4`);
    expect(piece.status).toBe(200);
    expect(piece.headers.get("x-size")).toBe(String(whole.length));
    expect(new Uint8Array(await piece.arrayBuffer())).toEqual(whole.slice(5 * MiB - 2, 5 * MiB + 2));
  });

  it("refuses a part whose bytes don't match its hash", async () => {
    const id = await start(await sha256Hex(whole));
    expect((await part(id, 1, p1, "0".repeat(64))).status).toBe(400);
    expect((await call("DELETE", `/backup/uploads/${encodePath(name)}?uploadId=${encodeURIComponent(id)}`)).status).toBe(204);
  });

  it("a big file deleted still goes to the trash", async () => {
    const sha = await sha256Hex(whole);
    const id = await start(sha);
    const parts = [await (await part(id, 1, p1)).json(), await (await part(id, 2, p2)).json()];
    await call("POST", `/backup/uploads/${encodePath(name)}?uploadId=${encodeURIComponent(id)}&complete`,
               JSON.stringify({ parts }), { "Content-Type": "application/json" });
    expect((await call("DELETE", `/backup/files/${encodePath(name)}`)).status).toBe(204);
    const list = (await (await call("GET", "/backup/manifest")).json()) as { path: string }[];
    expect(list.map((e) => e.path)).not.toContain(name);
  });

  it("rejects a bad path", async () => {
    expect((await call("POST", "/backup/uploads/a/..%2F..%2Fx", undefined, { "x-sha256": "0".repeat(64) })).status).toBe(400);
  });
});
