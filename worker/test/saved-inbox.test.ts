import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { admin, call } from "./mcp-helpers";

describe("Saved inbox (links Claude saved, for the app to download)", () => {
  it("lists the inbox and acknowledges what the app saved", async () => {
    expect(((await (await admin("GET", "/saved/inbox")).json()) as any).links).toEqual([]);
    await env.BACKUP.put("saved/inbox.json", JSON.stringify([
      { url: "https://a.test/1", title: "A", addedAt: "2026-12-10T10:00:00Z" },
      { url: "https://b.test/2", addedAt: "2026-12-10T10:05:00Z" },
    ]));
    const r = (await (await admin("GET", "/saved/inbox")).json()) as any;
    expect(r.links.map((l: any) => l.url)).toEqual(["https://a.test/1", "https://b.test/2"]);
    const ack = await admin("POST", "/saved/inbox/ack", { urls: ["https://a.test/1"] });
    expect(ack.status).toBe(200);
    expect(((await ack.json()) as any).links.map((l: any) => l.url)).toEqual(["https://b.test/2"]);
    expect((await admin("POST", "/saved/inbox/ack", { urls: "x" })).status).toBe(400);
  });

  it("needs the app's token", async () => {
    expect((await call("/saved/inbox")).status).toBe(401);
  });
});
