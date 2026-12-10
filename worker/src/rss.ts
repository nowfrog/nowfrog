import { Hono } from "hono";
import { readCapped } from "./http";
import type { Fetcher } from "./presence";

/**
 * RSS helper for the app: the Worker fetches the owner's feeds a few times a day and keeps each new body for two
 * weeks, so articles that roll off a busy feed while the phone is off are not lost. The app downloads the bodies
 * and parses them with its own parser (one parser, in Swift); the Worker never parses feeds.
 */
const FEEDS_KEY = "rss/feeds.json";
const STATE_KEY = "rss/state.json";
export const INBOX_KEY = "rss/inbox.json";
const CACHE_PREFIX = "rss/cache/";
const KEEP_DAYS = 14;
const MAX_FEEDS = 1000;
export const MAX_BODY = 5_000_000;
/** Free-plan Workers allow 50 subrequests per run: stay well under it and rotate through the list. */
export const PER_RUN = 40;
const TIMEOUT_MS = 15_000;

export interface FeedState {
  fetchedAt?: string;
  etag?: string;
  lastModified?: string;
  sha?: string;
  error?: string;
}

export interface CacheEntry {
  /** Path under rss/cache/: `YYYY-MM-DD/<16 hex>.xml`. */
  id: string;
  url: string;
  fetchedAt: string;
  size: number;
}

type Bucket = { BACKUP: R2Bucket };

async function readJSON<T>(bucket: R2Bucket, key: string, fallback: T): Promise<T> {
  const o = await bucket.get(key);
  if (!o) return fallback;
  try {
    return (await o.json()) as T;
  } catch {
    return fallback;
  }
}

async function sha256Hex(data: ArrayBuffer | Uint8Array): Promise<string> {
  const d = await crypto.subtle.digest("SHA-256", data);
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

export function cleanFeeds(raw: unknown): string[] | null {
  const list = (raw as { feeds?: unknown } | null)?.feeds;
  if (!Array.isArray(list)) return null;
  const out: string[] = [];
  for (const v of list) {
    if (typeof v !== "string") continue;
    try {
      const u = new URL(v.trim());
      if ((u.protocol === "https:" || u.protocol === "http:") && !out.includes(u.href)) out.push(u.href);
    } catch {
      // not a URL
    }
    if (out.length >= MAX_FEEDS) break;
  }
  return out;
}

/** The `max` feeds not fetched for the longest time (never-fetched first), in that order. */
export function pickDue(feeds: string[], state: Record<string, FeedState>, max: number): string[] {
  return [...feeds]
    .map((url, i) => ({ url, i, at: state[url]?.fetchedAt ?? "" }))
    .sort((a, b) => (a.at === b.at ? a.i - b.i : a.at < b.at ? -1 : 1))
    .slice(0, max)
    .map((x) => x.url);
}

export async function runRss(env: Bucket, fetcher: Fetcher = fetch, now = new Date()): Promise<{ fetched: number; stored: number; failed: number }> {
  const feeds = await readJSON<string[]>(env.BACKUP, FEEDS_KEY, []);
  const state = await readJSON<Record<string, FeedState>>(env.BACKUP, STATE_KEY, {});
  const due = pickDue(feeds, state, PER_RUN);
  const day = now.toISOString().slice(0, 10);
  let stored = 0;
  let failed = 0;

  // Mark the due feeds as attempted before fetching: if the run dies on one of them, the next run starts with others.
  for (const url of due) state[url] = { ...state[url], fetchedAt: now.toISOString() };
  await env.BACKUP.put(STATE_KEY, JSON.stringify(state));

  await Promise.allSettled(due.map(async (url) => {
    const prev = state[url] ?? {};
    const headers: Record<string, string> = {
      Accept: "application/rss+xml, application/atom+xml, application/feed+json, application/xml;q=0.9, */*;q=0.8",
      "User-Agent": "nowfrog-rss/1.0",
    };
    if (prev.etag) headers["If-None-Match"] = prev.etag;
    if (prev.lastModified) headers["If-Modified-Since"] = prev.lastModified;
    const next: FeedState = { ...prev, fetchedAt: now.toISOString(), error: undefined };
    try {
      const r = await fetcher(url, { headers, redirect: "follow", signal: AbortSignal.timeout(TIMEOUT_MS) });
      if (r.status === 304) {
        state[url] = next;
        return;
      }
      if (!r.ok) throw new Error(`HTTP ${r.status}`);
      const body = await readCapped(r, MAX_BODY).catch((e: unknown) => {
        throw e instanceof Error && /too large/i.test(e.message) ? new Error("Feed too large") : e;
      });
      next.etag = r.headers.get("ETag") ?? undefined;
      next.lastModified = r.headers.get("Last-Modified") ?? undefined;
      const sha = await sha256Hex(body);
      if (sha !== prev.sha) {
        const id = `${day}/${(await sha256Hex(new TextEncoder().encode(url))).slice(0, 16)}.xml`;
        await env.BACKUP.put(CACHE_PREFIX + id, body, { customMetadata: { url, fetchedAt: now.toISOString() } });
        next.sha = sha;
        stored++;
      }
      state[url] = next;
    } catch (e) {
      failed++;
      state[url] = { ...next, error: e instanceof Error ? e.message : String(e) };
    }
  }));

  // Forget feeds that were removed, and bodies past their time.
  for (const url of Object.keys(state)) if (!feeds.includes(url)) delete state[url];
  await env.BACKUP.put(STATE_KEY, JSON.stringify(state));
  const oldest = new Date(now.getTime() - KEEP_DAYS * 86_400_000).toISOString().slice(0, 10);
  let cursor: string | undefined;
  do {
    const page = await env.BACKUP.list({ prefix: CACHE_PREFIX, cursor });
    const old = page.objects.map((o) => o.key).filter((k) => k.slice(CACHE_PREFIX.length, CACHE_PREFIX.length + 10) < oldest);
    if (old.length) await env.BACKUP.delete(old);
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);

  return { fetched: due.length, stored, failed };
}

export const rss = new Hono<{ Bindings: Bucket }>();

rss.get("/feeds", async (c) => c.json({ feeds: await readJSON<string[]>(c.env.BACKUP, FEEDS_KEY, []) }));

rss.put("/feeds", async (c) => {
  let raw: unknown;
  try {
    raw = await c.req.json();
  } catch {
    return c.json({ error: "Expected JSON {feeds: [url]}" }, 400);
  }
  const sent = cleanFeeds(raw);
  if (!sent) return c.json({ error: "Expected JSON {feeds: [url]}" }, 400);
  // Feeds Claude added that the app has not merged yet stay fetched until the app acknowledges them.
  const inbox = await readJSON<{ url: string }[]>(c.env.BACKUP, INBOX_KEY, []);
  const feeds = cleanFeeds({ feeds: [...sent, ...inbox.map((f) => f.url)] }) ?? sent;
  await c.env.BACKUP.put(FEEDS_KEY, JSON.stringify(feeds), { httpMetadata: { contentType: "application/json" } });
  return c.json({ feeds });
});

/** Feeds added through the Claude connector, waiting for the app to put them in feeds.opml. */
rss.get("/inbox", async (c) => c.json({ feeds: await readJSON<unknown[]>(c.env.BACKUP, INBOX_KEY, []) }));

/** The app merged these feeds: drop them from the inbox. */
rss.post("/inbox/ack", async (c) => {
  let urls: unknown;
  try {
    urls = ((await c.req.json()) as { urls?: unknown }).urls;
  } catch {
    return c.json({ error: "Expected JSON {urls: [url]}" }, 400);
  }
  if (!Array.isArray(urls)) return c.json({ error: "Expected JSON {urls: [url]}" }, 400);
  const done = new Set(urls.filter((u): u is string => typeof u === "string"));
  const left = (await readJSON<{ url: string }[]>(c.env.BACKUP, INBOX_KEY, [])).filter((f) => !done.has(f.url));
  await c.env.BACKUP.put(INBOX_KEY, JSON.stringify(left), { httpMetadata: { contentType: "application/json" } });
  return c.json({ feeds: left });
});

/** Bodies fetched after `since` (ISO date-time), oldest first. */
rss.get("/cache", async (c) => {
  const sinceRaw = c.req.query("since");
  const since = sinceRaw ? Date.parse(sinceRaw) : 0;
  if (Number.isNaN(since)) return c.json({ error: "since must be an ISO date" }, 400);
  const out: CacheEntry[] = [];
  let cursor: string | undefined;
  do {
    const page = await c.env.BACKUP.list({ prefix: CACHE_PREFIX, cursor, include: ["customMetadata"] });
    for (const o of page.objects) {
      const fetchedAt = o.customMetadata?.fetchedAt ?? "";
      const t = Date.parse(fetchedAt);
      if (!Number.isNaN(t) && t > since) {
        out.push({ id: o.key.slice(CACHE_PREFIX.length), url: o.customMetadata?.url ?? "", fetchedAt: new Date(t).toISOString(), size: o.size });
      }
    }
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);
  out.sort((a, b) => (a.fetchedAt < b.fetchedAt ? -1 : a.fetchedAt > b.fetchedAt ? 1 : 0));
  return c.json(out);
});

rss.get("/cache/:day/:file", async (c) => {
  const id = `${c.req.param("day")}/${c.req.param("file")}`;
  if (!/^\d{4}-\d{2}-\d{2}\/[0-9a-f]{16}\.xml$/.test(id)) return c.json({ error: "Not found" }, 404);
  const o = await c.env.BACKUP.get(CACHE_PREFIX + id);
  if (!o) return c.json({ error: "Not found" }, 404);
  return new Response(o.body, { headers: { "Content-Type": "application/xml; charset=utf-8" } });
});
