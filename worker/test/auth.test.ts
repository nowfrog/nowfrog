import { SELF } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { login, token } from "./helpers";

describe("auth", () => {
  it("logs in with the right password", async () => {
    const r = await login();
    expect(r.status).toBe(200);
    const body = (await r.json()) as { token: string; expiresAt: string };
    expect(body.token).toMatch(/^[\w-]+\.[\w-]+$/);
    const days = (Date.parse(body.expiresAt) - Date.now()) / 86_400_000;
    expect(days).toBeGreaterThan(89);
    expect(days).toBeLessThan(91);
  });

  it("refuses a wrong password", async () => {
    expect((await login("nope", "2.2.2.2")).status).toBe(401);
  });

  it("rate limits after 10 failures per IP", async () => {
    for (let i = 0; i < 10; i++) expect((await login("nope", "3.3.3.3")).status).toBe(401);
    expect((await login("nope", "3.3.3.3")).status).toBe(429);
    expect((await login(undefined, "3.3.3.3")).status).toBe(429);
    expect((await login(undefined, "4.4.4.4")).status).toBe(200);
  });

  it("requires a token everywhere else", async () => {
    expect((await SELF.fetch("https://w/backup/manifest")).status).toBe(401);
    const bad = await SELF.fetch("https://w/backup/manifest", { headers: { Authorization: "Bearer a.b" } });
    expect(bad.status).toBe(401);
    const ok = await SELF.fetch("https://w/backup/manifest", { headers: { Authorization: `Bearer ${await token()}` } });
    expect(ok.status).toBe(200);
  });
});
