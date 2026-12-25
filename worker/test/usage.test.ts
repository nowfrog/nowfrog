import { SELF, env } from "cloudflare:test";
import { beforeEach, describe, expect, it } from "vitest";
import { componentOf, measureBucket, resetUsageCache, DEFAULT_LIMIT_BYTES } from "../src/usage";
import { token } from "./helpers";

async function put(key: string, bytes: number) {
  await env.BACKUP.put(key, new Uint8Array(bytes));
}

async function clear() {
  let cursor: string | undefined;
  do {
    const page = await env.BACKUP.list({ cursor });
    if (page.objects.length) await env.BACKUP.delete(page.objects.map((o) => o.key));
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);
}

async function usage(): Promise<Response> {
  return SELF.fetch("https://w/usage", { headers: { Authorization: `Bearer ${await token()}` } });
}

describe("what each part of nowfrog keeps on R2", () => {
  beforeEach(async () => {
    await clear();
    resetUsageCache();
  });

  it("maps every known prefix to its component", () => {
    expect(componentOf("documents/Journal/2026/12/a.md")).toBe("backup");
    expect(componentOf("documents/Wardrobe/Items/x.json")).toBe("backup");
    expect(componentOf("trash/2026-12-20/1700000000000/Journal/a.md")).toBe("backup");
    expect(componentOf("documents/Music/library.json")).toBe("music");
    expect(componentOf("documents/Saved/abc/item.json")).toBe("saved");
    expect(componentOf("saved/files/123")).toBe("saved");
    expect(componentOf("saved/inbox.json")).toBe("saved");
    expect(componentOf("photos/v1/packs/p0001.bin")).toBe("photos");
    expect(componentOf("photos/v1/manifest.json")).toBe("photos");
    expect(componentOf("presence/snapshots/2026-12-20.json")).toBe("presence");
    expect(componentOf("rss/cache/abc")).toBe("social");
    expect(componentOf("mcp/settings.json")).toBe("other");
    expect(componentOf("commands/inbox.json")).toBe("other");
    expect(componentOf("weird")).toBe("other");
  });

  it("sums sizes and counts per component, across every page of the list", async () => {
    // 14 objects in pages of 5 (R2 gives at most 1000 a page)
    for (let i = 0; i < 12; i++) await put(`documents/Journal/${i}.md`, 10);
    await put("documents/Music/song.m4a", 5000);
    await put("trash/2026-12-20/1/Journal/old.md", 7);
    const u = await measureBucket(env.BACKUP, 1000, new Date("2026-12-25T10:00:00Z"), 5);
    expect(u.objects).toBe(14);
    expect(u.usedBytes).toBe(12 * 10 + 5000 + 7);
    expect(u.limitBytes).toBe(1000);
    expect(u.measuredAt).toBe("2026-12-25T10:00:00.000Z");
    const backup = u.components.find((c) => c.id === "backup")!;
    expect(backup).toEqual({ id: "backup", bytes: 127, objects: 13 });
    expect(u.components.find((c) => c.id === "music")).toEqual({ id: "music", bytes: 5000, objects: 1 });
  });

  it("tells the older copies (trash) apart: how many and from how many days", async () => {
    await put("documents/a.md", 100);
    await put("trash/2026-12-20/1/a.md", 40);
    await put("trash/2026-12-20/2/b.md", 2);
    await put("trash/2026-12-23/3/a.md", 30);
    const u = await measureBucket(env.BACKUP, DEFAULT_LIMIT_BYTES);
    expect(u.backup).toEqual({ files: 1, bytes: 100, versions: { objects: 3, bytes: 72, days: 2 } });
    expect(u.components.find((c) => c.id === "backup")!.bytes).toBe(172);
  });

  it("splits Photos into thumbnail packs and the index", async () => {
    await put("photos/v1/packs/p0001.bin", 900);
    await put("photos/v1/packs/p0002.bin", 800);
    await put("photos/v1/manifest.json", 50);
    await put("photos/v1/embeddings.f16", 70);
    const u = await measureBucket(env.BACKUP, DEFAULT_LIMIT_BYTES);
    expect(u.photos).toEqual({ packs: { bytes: 1700, objects: 2 }, index: { bytes: 120, objects: 2 } });
  });

  it("lists every component, in a fixed order, even the empty ones", async () => {
    const u = await measureBucket(env.BACKUP, DEFAULT_LIMIT_BYTES);
    expect(u.components.map((c) => c.id)).toEqual(["backup", "photos", "music", "saved", "presence", "social", "other"]);
    expect(u.usedBytes).toBe(0);
  });

  it("needs the app's token", async () => {
    expect((await SELF.fetch("https://w/usage")).status).toBe(401);
  });

  it("answers with the default limit (the 10 GB free tier) and keeps the answer for a while", async () => {
    await put("rss/cache/x", 11);
    const r = await usage();
    expect(r.status).toBe(200);
    const u = (await r.json()) as { usedBytes: number; limitBytes: number };
    expect(u.usedBytes).toBe(11);
    expect(u.limitBytes).toBe(DEFAULT_LIMIT_BYTES);
    // listing is paid for in operations: a second ask within minutes is answered from memory
    await put("rss/cache/y", 1000);
    expect(((await (await usage()).json()) as { usedBytes: number }).usedBytes).toBe(11);
  });
});
