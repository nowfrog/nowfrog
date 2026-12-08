import { SELF, env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { issueToken, tokenKey, verifyToken } from "../src/auth";
import { encodePath, sha256Hex, token } from "./helpers";

describe("review fixes", () => {
  // Critical 1: a delete keeps a copy in trash/ instead of destroying the file.
  it("soft-deletes into trash/", async () => {
    const t = await token();
    const bytes = new TextEncoder().encode("keep me");
    const p = encodePath("Journal/2026/12/x.md");
    await SELF.fetch(`https://w/backup/files/${p}`, {
      method: "PUT", body: bytes, headers: { Authorization: `Bearer ${t}`, "x-sha256": await sha256Hex(bytes) },
    });
    const del = await SELF.fetch(`https://w/backup/files/${p}`, { method: "DELETE", headers: { Authorization: `Bearer ${t}` } });
    expect(del.status).toBe(204);
    const trash = await env.BACKUP.list({ prefix: "trash/" });
    const kept = trash.objects.find((o) => o.key.endsWith("/Journal/2026/12/x.md"));
    expect(kept).toBeDefined();
    expect(await (await env.BACKUP.get(kept!.key))!.text()).toBe("keep me");
  });

  // Important 8: changing the password invalidates tokens issued before.
  it("tokens die with the password", async () => {
    const before = tokenKey({ NOWFROG_TOKEN_SECRET: "s", NOWFROG_PASSWORD_HASH: "pbkdf2$1$a$old" });
    const after = tokenKey({ NOWFROG_TOKEN_SECRET: "s", NOWFROG_PASSWORD_HASH: "pbkdf2$1$a$new" });
    const { token: tk } = await issueToken(before);
    expect(await verifyToken(before, tk)).toBe(true);
    expect(await verifyToken(after, tk)).toBe(false);
  });
});
