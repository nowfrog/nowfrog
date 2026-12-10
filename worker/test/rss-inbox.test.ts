import { env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { admin } from "./mcp-helpers";

describe("RSS inbox (feeds Claude added, for the app to merge into feeds.opml)", () => {
  it("lists the inbox and acknowledges merged feeds", async () => {
    expect(((await (await admin("GET", "/rss/inbox")).json()) as any).feeds).toEqual([]);
    await env.BACKUP.put("rss/inbox.json", JSON.stringify([
      { url: "https://a.test/feed", title: "A", addedAt: "2026-12-10T10:00:00Z" },
      { url: "https://b.test/feed", addedAt: "2026-12-10T10:05:00Z" },
    ]));
    const r = (await (await admin("GET", "/rss/inbox")).json()) as any;
    expect(r.feeds.map((f: any) => f.url)).toEqual(["https://a.test/feed", "https://b.test/feed"]);
    const ack = await admin("POST", "/rss/inbox/ack", { urls: ["https://a.test/feed"] });
    expect(ack.status).toBe(200);
    expect(((await ack.json()) as any).feeds.map((f: any) => f.url)).toEqual(["https://b.test/feed"]);
    expect((await admin("POST", "/rss/inbox/ack", { urls: "x" })).status).toBe(400);
  });

  it("keeps inbox feeds when an older app pushes its list without them", async () => {
    await env.BACKUP.put("rss/inbox.json", JSON.stringify([{ url: "https://c.test/feed", addedAt: "2026-12-10T10:00:00Z" }]));
    const r = (await (await admin("PUT", "/rss/feeds", { feeds: ["https://d.test/feed"] })).json()) as any;
    expect(r.feeds).toEqual(["https://d.test/feed", "https://c.test/feed"]);
  });
});
