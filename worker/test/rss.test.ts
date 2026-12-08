import { SELF, env } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { MAX_BODY, pickDue, runRss, type CacheEntry } from "../src/rss";
import { readCapped } from "../src/http";
import { token } from "./helpers";

async function call(method: string, path: string, body?: unknown) {
  const headers: Record<string, string> = { Authorization: `Bearer ${await token()}` };
  if (body !== undefined) headers["Content-Type"] = "application/json";
  return SELF.fetch(`https://w${path}`, { method, headers, body: body === undefined ? undefined : JSON.stringify(body) });
}

const FEED = `<?xml version="1.0"?><rss version="2.0"><channel><title>T</title><item><guid>1</guid><title>A</title></item></channel></rss>`;

describe("rss feed list", () => {
  it("stores http(s) feeds only, without duplicates", async () => {
    const r = await call("PUT", "/rss/feeds", { feeds: ["https://a.example/feed", "https://a.example/feed", "http://b.example/rss", "ftp://x", "nope"] });
    expect(r.status).toBe(200);
    expect(await r.json()).toEqual({ feeds: ["https://a.example/feed", "http://b.example/rss"] });
    expect(await (await call("GET", "/rss/feeds")).json()).toEqual({ feeds: ["https://a.example/feed", "http://b.example/rss"] });
    expect((await call("PUT", "/rss/feeds", { feeds: "x" })).status).toBe(400);
  });
});

describe("rss refresh job", () => {
  it("fetches the feeds that waited longest, at most N per run", () => {
    const feeds = ["a", "b", "c", "d"];
    const state = { a: { fetchedAt: "2026-12-08T04:00:00Z" }, b: { fetchedAt: "2026-12-07T04:00:00Z" }, d: { fetchedAt: "2026-12-08T01:00:00Z" } };
    expect(pickDue(feeds, state, 2)).toEqual(["c", "b"]);
  });

  it("caches each feed body once, skips unchanged ones, and lists them for the app", async () => {
    await call("PUT", "/rss/feeds", { feeds: ["https://a.example/feed", "https://b.example/feed"] });
    const fetcher = async (input: RequestInfo | URL): Promise<Response> => {
      if (String(input).startsWith("https://a.example")) return new Response(FEED, { headers: { ETag: "\"v1\"" } });
      return new Response("down", { status: 503 });
    };
    const first = await runRss(env, fetcher, new Date("2026-12-08T06:30:00Z"));
    expect(first).toEqual({ fetched: 2, stored: 1, failed: 1 });
    const second = await runRss(env, fetcher, new Date("2026-12-08T10:30:00Z"));
    expect(second.stored).toBe(0);

    const list = (await (await call("GET", "/rss/cache?since=2026-12-08T00:00:00Z")).json()) as CacheEntry[];
    expect(list).toHaveLength(1);
    expect(list[0]).toMatchObject({ url: "https://a.example/feed", fetchedAt: "2026-12-08T06:30:00.000Z" });
    const body = await call("GET", `/rss/cache/${list[0].id}`);
    expect(body.status).toBe(200);
    expect(await body.text()).toBe(FEED);
    expect((await (await call("GET", "/rss/cache?since=2026-12-08T07:00:00Z")).json()) as CacheEntry[]).toHaveLength(0);
    expect((await call("GET", "/rss/cache/..%2Fpresence%2Fconfig.json")).status).toBe(404);
  });

  it("sends the stored validators and treats 304 as unchanged", async () => {
    await call("PUT", "/rss/feeds", { feeds: ["https://a.example/feed"] });
    let seen: string | null = null;
    await runRss(env, async () => new Response(FEED, { headers: { ETag: "\"v1\"" } }), new Date("2026-12-08T06:30:00Z"));
    const r = await runRss(env, async (_i, init) => {
      seen = new Headers(init?.headers).get("If-None-Match");
      return new Response(null, { status: 304 });
    }, new Date("2026-12-08T10:30:00Z"));
    expect(seen).toBe("\"v1\"");
    expect(r).toEqual({ fetched: 1, stored: 0, failed: 0 });
  });

  it("drops cached bodies older than two weeks", async () => {
    await env.BACKUP.put("rss/cache/2026-11-01/0123456789abcdef.xml", "old", { customMetadata: { url: "u", fetchedAt: "2026-11-01T00:00:00Z" } });
    await call("PUT", "/rss/feeds", { feeds: [] });
    await runRss(env, async () => new Response(""), new Date("2026-12-08T06:30:00Z"));
    expect(await env.BACKUP.get("rss/cache/2026-11-01/0123456789abcdef.xml")).toBeNull();
  });
});

describe("rss refresh job, hostile feeds", () => {
  it("refuses a body announced as too large without reading it", async () => {
    let pulled = 0;
    const stream = new ReadableStream<Uint8Array>({ pull(c) { pulled++; c.enqueue(new Uint8Array(1024)); } });
    const big = new Response(stream, { headers: { "Content-Length": String(MAX_BODY + 1) } });
    await expect(readCapped(big, MAX_BODY)).rejects.toThrow(/too large/i);
    expect(pulled).toBeLessThanOrEqual(1);
  });

  it("stops reading an endless body without Content-Length and cancels it", async () => {
    let cancelled = false;
    const endless = new ReadableStream<Uint8Array>({
      pull(c) { c.enqueue(new Uint8Array(64 * 1024)); },
      cancel() { cancelled = true; },
    });
    await call("PUT", "/rss/feeds", { feeds: ["https://endless.example/feed", "https://a.example/feed"] });
    const r = await runRss(env, async (input) =>
      String(input).startsWith("https://endless") ? new Response(endless) : new Response(FEED), new Date("2026-12-08T06:30:00Z"));
    expect(r).toEqual({ fetched: 2, stored: 1, failed: 1 });
    expect(cancelled).toBe(true);
    const state = (await (await env.BACKUP.get("rss/state.json"))!.json()) as Record<string, { error?: string }>;
    expect(state["https://endless.example/feed"].error).toMatch(/too large/i);
  });

  it("a crashing feed does not block the others, and is marked before fetching so it rotates even if the run dies", async () => {
    await call("PUT", "/rss/feeds", { feeds: ["https://crash.example/feed", "https://a.example/feed"] });
    let markedFirst = false;
    const r = await runRss(env, async (input) => {
      if (String(input).startsWith("https://crash")) {
        const s = (await (await env.BACKUP.get("rss/state.json"))!.json()) as Record<string, { fetchedAt?: string }>;
        markedFirst = s["https://crash.example/feed"]?.fetchedAt === "2026-12-08T06:30:00.000Z";
        throw new TypeError("boom");
      }
      return new Response(FEED);
    }, new Date("2026-12-08T06:30:00Z"));
    expect(markedFirst).toBe(true);
    expect(r).toEqual({ fetched: 2, stored: 1, failed: 1 });
    // Next run: the crashed feed is not first in line any more than the healthy one.
    const state = (await (await env.BACKUP.get("rss/state.json"))!.json()) as Record<string, { fetchedAt?: string }>;
    expect(state["https://crash.example/feed"].fetchedAt).toBe("2026-12-08T06:30:00.000Z");
  });
});
