import { Hono } from "hono";
import { readCappedText } from "./http";

/** The owner's online presence, one snapshot a day (design §6 Presence). Stored in R2 under `presence/`. */
export const PLATFORMS = ["youtube", "scopus", "linkedin", "tiktok", "instagram", "scholar"] as const;
export type PlatformId = (typeof PLATFORMS)[number];

export type Metrics = Record<string, number>;

export interface Reading {
  platform: PlatformId;
  /** ok: metrics read; unavailable: tried and failed (fragile source, missing key…); skipped: no handle set. */
  status: "ok" | "unavailable" | "skipped";
  metrics: Metrics;
  error?: string;
}

export interface Snapshot {
  /** UTC day, YYYY-MM-DD. One snapshot per day; a later run the same day replaces it (keeping good readings). */
  date: string;
  takenAt: string;
  readings: Reading[];
}

/** Handle or id per platform, set by the owner in the app. */
export type PresenceConfig = Partial<Record<PlatformId, string>>;

export interface PresenceKeys {
  YOUTUBE_API_KEY?: string;
  SCOPUS_API_KEY?: string;
  /** Elsevier institutional token: needed when the API key is only valid with university access. */
  SCOPUS_INSTTOKEN?: string;
}

export type Fetcher = (input: RequestInfo | URL, init?: RequestInit) => Promise<Response>;

const CONFIG_KEY = "presence/config.json";
const SNAPSHOT_PREFIX = "presence/snapshots/";
const TIMEOUT_MS = 15_000;
/** Public profile pages are a few MB at most; anything bigger is cut off. */
const MAX_PAGE = 5_000_000;
/** Public pages answer a browser better than a bot; we only read the owner's own public profile. */
const BROWSER_HEADERS: Record<string, string> = {
  "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15",
  "Accept-Language": "en-US,en;q=0.9",
  Accept: "text/html,application/xhtml+xml,application/json;q=0.9,*/*;q=0.8",
};
/**
 * Instagram gives a browser only the app shell (no counts) and rate-limits its JSON endpoint (429); a link-preview
 * crawler still gets the page with `og:description` = "N Followers, N Following, N Posts" (checked 2026-12-09).
 */
const PREVIEW_HEADERS: Record<string, string> = {
  "User-Agent": "facebookexternalhit/1.1 (+http://www.facebook.com/externalhit_uatext.php)",
  "Accept-Language": "en-US,en;q=0.9",
  Accept: "text/html,application/xhtml+xml,*/*;q=0.8",
};
const MOBILE_HEADERS: Record<string, string> = {
  ...BROWSER_HEADERS,
  "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148",
};
/** Skips YouTube's EU cookie-consent interstitial. */
const YOUTUBE_PAGE_HEADERS: Record<string, string> = { ...BROWSER_HEADERS, Cookie: "CONSENT=YES+cb; SOCS=CAI" };

// MARK: Parsing (pure, defensive)

/** "1,234" · "1.2K" · "3,4M" · "1 234" · "500+" → number. */
export function parseCount(raw: string): number | undefined {
  const s = raw.trim().replace(/\+$/, "").replace(/[\s  ]/g, "");
  const m = /^([\d.,]+)([kKmMbB]?)$/.exec(s);
  if (!m) return undefined;
  let digits = m[1];
  const suffix = m[2].toLowerCase();
  if (suffix) {
    digits = digits.replace(",", ".");
  } else {
    digits = digits.replace(/[.,](?=\d{3}(\D|$))/g, "");
  }
  const n = Number(digits);
  if (!Number.isFinite(n)) return undefined;
  const mult = suffix === "k" ? 1e3 : suffix === "m" ? 1e6 : suffix === "b" ? 1e9 : 1;
  return Math.round(n * mult);
}

function num(v: unknown): number | undefined {
  if (typeof v === "number" && Number.isFinite(v)) return v;
  if (typeof v === "string" && v.trim() !== "") {
    const n = Number(v);
    if (Number.isFinite(n)) return n;
  }
  return undefined;
}

function put(m: Metrics, key: string, v: unknown) {
  const n = num(v);
  if (n !== undefined) m[key] = n;
}

function nonEmpty(m: Metrics, what: string): Metrics {
  if (Object.keys(m).length === 0) throw new Error(`No ${what} found (the page layout may have changed)`);
  return m;
}

function obj(v: unknown): Record<string, unknown> | undefined {
  return v && typeof v === "object" && !Array.isArray(v) ? (v as Record<string, unknown>) : undefined;
}

export function parseYouTubeJSON(json: unknown): Metrics {
  const items = obj(json)?.items;
  const stats = Array.isArray(items) ? obj(obj(items[0])?.statistics) : undefined;
  if (!stats) throw new Error("Channel not found");
  const m: Metrics = {};
  if (stats.hiddenSubscriberCount !== true) put(m, "subscribers", stats.subscriberCount);
  put(m, "views", stats.viewCount);
  put(m, "videos", stats.videoCount);
  return nonEmpty(m, "statistics");
}

/**
 * The channel page without an API key: the counts in the page header ("202 subscribers", "54 videos"). Featured
 * channels further down carry their own subscriber counts, so only the header is read.
 */
export function parseYouTubeHTML(html: string): Metrics {
  const starts = [...html.matchAll(/"pageHeaderViewModel"/g)].map((x) => x.index ?? 0);
  if (starts.length === 0) {
    if (/consent\.youtube\.com|Before you continue to YouTube/i.test(html)) throw new Error("YouTube showed its cookie consent page");
    throw new Error("Channel header not found (the page layout may have changed)");
  }
  // The name also appears in the page's settings, far from any data: the first mention followed closely by counts wins.
  for (const at of starts) {
    const header = html.slice(at, at + 8_000);
    // Either `"content":"202 subscribers"` or, in another variant, `"accessibilityLabel":"202 subscribers, 54 videos"`.
    const count = (word: string) => new RegExp(String.raw`(?:^|[^\w.,])(\d[\d.,]*[KkMmBb]?)\s+${word}s?\b`).exec(header)?.[1];
    const m: Metrics = {};
    const subs = count("subscriber");
    const videos = count("video");
    if (subs !== undefined) put(m, "subscribers", parseCount(subs));
    if (videos !== undefined) put(m, "videos", parseCount(videos));
    if (Object.keys(m).length > 0) return m;
  }
  throw new Error("No subscriber or video count in the channel header (the page layout may have changed)");
}

export function parseScopusJSON(json: unknown): Metrics {
  const r = obj(json)?.["author-retrieval-response"];
  const item = obj(Array.isArray(r) ? r[0] : r);
  if (!item) throw new Error("Author not found");
  const core = obj(item.coredata) ?? {};
  const m: Metrics = {};
  put(m, "documents", core["document-count"]);
  put(m, "citations", core["citation-count"]);
  put(m, "citedBy", core["cited-by-count"]);
  put(m, "hIndex", item["h-index"]);
  put(m, "coauthors", item["coauthor-count"]);
  return nonEmpty(m, "metrics");
}

/** The id alone, also when a whole profile link (or its "citations?user=…&hl=…" tail) was pasted. */
export function profileId(handle: string, param: string): string {
  const h = handle.trim();
  const m = h.match(new RegExp(String.raw`[?&]${param}=([^&#\s]+)`));
  return m ? decodeURIComponent(m[1]) : h;
}

export function parseScholarHTML(html: string): Metrics {
  if (/gs_captcha|unusual traffic|not a robot/i.test(html)) throw new Error("Blocked by Google (captcha)");
  const cells = [...html.matchAll(/class="gsc_rsb_std"[^>]*>\s*([\d.,]+)\s*</g)].map((x) => parseCount(x[1]));
  // A profile with no citations yet has no "Cited by" table at all: report zeros and the listed papers.
  if (cells.length === 0 && /id="gsc_prf_in"/.test(html)) {
    const publications = (html.match(/class="gsc_a_tr"/g) ?? []).length;
    return { citations: 0, hIndex: 0, i10Index: 0, publications };
  }
  if (cells.length < 6 || cells.some((c) => c === undefined)) throw new Error("Citation table not found (the page layout may have changed)");
  const [citations, citations5y, hIndex, hIndex5y, i10Index, i10Index5y] = cells as number[];
  return { citations, citations5y, hIndex, hIndex5y, i10Index, i10Index5y };
}

export function parseInstagramJSON(json: unknown): Metrics {
  const user = obj(obj(obj(json)?.data)?.user);
  if (!user) throw new Error("Profile not found");
  const m: Metrics = {};
  put(m, "followers", obj(user.edge_followed_by)?.count);
  put(m, "following", obj(user.edge_follow)?.count);
  put(m, "posts", obj(user.edge_owner_to_timeline_media)?.count);
  return nonEmpty(m, "counts");
}

export function parseInstagramHTML(html: string): Metrics {
  const n = String.raw`([\d.,\s]+[KkMm]?)`;
  const re = new RegExp(`${n}\\s*Followers,\\s*${n}\\s*Following,\\s*${n}\\s*Posts`, "i");
  const m = re.exec(html);
  if (!m) throw new Error("Counts not found (login wall or layout change)");
  const out: Metrics = {};
  put(out, "followers", parseCount(m[1]));
  put(out, "following", parseCount(m[2]));
  put(out, "posts", parseCount(m[3]));
  return nonEmpty(out, "counts");
}

/** The profile embed (`/<user>/embed/`): `followers_count` and `posts_count`, possibly JSON-escaped in a script. */
export function parseInstagramEmbed(html: string): Metrics {
  const grab = (k: string) => new RegExp(String.raw`\\*"${k}\\*":(\d+)`).exec(html)?.[1];
  const out: Metrics = {};
  put(out, "followers", grab("followers_count"));
  put(out, "posts", grab("posts_count"));
  if (Object.keys(out).length === 0) throw new Error("Counts not found in the embed");
  return out;
}

export function parseTikTokHTML(html: string): Metrics {
  const out: Metrics = {};
  const script = /<script[^>]*id="__UNIVERSAL_DATA_FOR_REHYDRATION__"[^>]*>([\s\S]*?)<\/script>/.exec(html);
  if (script) {
    try {
      const data = JSON.parse(script[1]);
      const stats = obj(obj(obj(obj(data?.__DEFAULT_SCOPE__)?.["webapp.user-detail"])?.userInfo)?.stats);
      if (stats) {
        put(out, "followers", stats.followerCount);
        put(out, "following", stats.followingCount);
        put(out, "likes", stats.heartCount);
        put(out, "videos", stats.videoCount);
      }
    } catch {
      // fall through to the raw search
    }
  }
  if (Object.keys(out).length === 0) {
    const grab = (k: string) => new RegExp(`"${k}":(\\d+)`).exec(html)?.[1];
    put(out, "followers", grab("followerCount"));
    put(out, "following", grab("followingCount"));
    put(out, "likes", grab("heartCount"));
    put(out, "videos", grab("videoCount"));
  }
  return nonEmpty(out, "stats");
}

export function parseLinkedInHTML(html: string): Metrics {
  const out: Metrics = {};
  const f = /([\d.,]+[KkMm]?\+?)\s+followers/i.exec(html);
  const c = /([\d.,]+[KkMm]?\+?)\s+connections/i.exec(html);
  if (f) put(out, "followers", parseCount(f[1]));
  if (c) put(out, "connections", parseCount(c[1]));
  return nonEmpty(out, "followers or connections (LinkedIn often shows a login wall)");
}

// MARK: Fetching

async function get(fetcher: Fetcher, url: string, headers: Record<string, string>): Promise<Response> {
  const r = await fetcher(url, { headers, redirect: "follow", signal: AbortSignal.timeout(TIMEOUT_MS) });
  if (!r.ok) throw new Error(`HTTP ${r.status}`);
  return r;
}

const enc = encodeURIComponent;
const reason = (e: unknown) => (e instanceof Error ? e.message : String(e));
const bare = (h: string) => h.trim().replace(/^@/, "");

async function readPlatform(p: PlatformId, handle: string, keys: PresenceKeys, fetcher: Fetcher): Promise<Metrics> {
  switch (p) {
    case "youtube": {
      const h = handle.trim();
      if (!keys.YOUTUBE_API_KEY) {
        // No key: the public channel page header has subscribers and videos (not views).
        const page = /^UC[\w-]{22}$/.test(h) ? `https://www.youtube.com/channel/${enc(h)}` : `https://www.youtube.com/@${enc(bare(h))}`;
        try {
          const r = await get(fetcher, page, YOUTUBE_PAGE_HEADERS);
          return parseYouTubeHTML(await readCappedText(r, MAX_PAGE));
        } catch (e) {
          throw new Error(`Channel page: ${reason(e)} · set YOUTUBE_API_KEY on the Worker for the official API`);
        }
      }
      const which = /^UC[\w-]{22}$/.test(h) ? `id=${enc(h)}` : `forHandle=${enc("@" + bare(h))}`;
      const r = await get(fetcher, `https://www.googleapis.com/youtube/v3/channels?part=statistics&${which}&key=${enc(keys.YOUTUBE_API_KEY)}`,
        { Accept: "application/json" });
      return parseYouTubeJSON(JSON.parse(await readCappedText(r, MAX_PAGE)));
    }
    case "scopus": {
      if (!keys.SCOPUS_API_KEY) throw new Error("SCOPUS_API_KEY is not set on the Worker");
      const headers: Record<string, string> = { Accept: "application/json", "X-ELS-APIKey": keys.SCOPUS_API_KEY };
      if (keys.SCOPUS_INSTTOKEN) headers["X-ELS-Insttoken"] = keys.SCOPUS_INSTTOKEN;
      const r = await get(fetcher, `https://api.elsevier.com/content/author/author_id/${enc(profileId(handle, "authorId"))}?view=METRICS`,
        headers);
      return parseScopusJSON(JSON.parse(await readCappedText(r, MAX_PAGE)));
    }
    case "scholar": {
      const r = await get(fetcher, `https://scholar.google.com/citations?user=${enc(profileId(handle, "user"))}&hl=en`, BROWSER_HEADERS);
      return parseScholarHTML(await readCappedText(r, MAX_PAGE));
    }
    case "instagram": {
      const user = bare(handle);
      // From Cloudflare's addresses (checked 2026-12-09) the profile page and the JSON API answer 429/404, the embed
      // still has followers and posts; elsewhere the link-preview page also has "Following".
      let embedError: string;
      try {
        const r = await get(fetcher, `https://www.instagram.com/${enc(user)}/embed/`, MOBILE_HEADERS);
        return parseInstagramEmbed(await readCappedText(r, MAX_PAGE));
      } catch (e) {
        embedError = reason(e);
      }
      try {
        const r = await get(fetcher, `https://www.instagram.com/${enc(user)}/`, PREVIEW_HEADERS);
        return parseInstagramHTML(await readCappedText(r, MAX_PAGE));
      } catch (e) {
        throw new Error(`Embed: ${embedError} · Profile page: ${reason(e)}`);
      }
    }
    case "tiktok": {
      const r = await get(fetcher, `https://www.tiktok.com/@${enc(bare(handle))}`, BROWSER_HEADERS);
      return parseTikTokHTML(await readCappedText(r, MAX_PAGE));
    }
    case "linkedin": {
      const r = await get(fetcher, `https://www.linkedin.com/in/${enc(bare(handle))}/`, BROWSER_HEADERS);
      return parseLinkedInHTML(await readCappedText(r, MAX_PAGE));
    }
  }
}

/** Reads every platform; a failing one is recorded as unavailable, never fails the snapshot. */
export async function takeSnapshot(config: PresenceConfig, keys: PresenceKeys, fetcher: Fetcher, now = new Date()): Promise<Snapshot> {
  const readings = await Promise.all(PLATFORMS.map(async (platform): Promise<Reading> => {
    const handle = config[platform]?.trim();
    if (!handle) return { platform, status: "skipped", metrics: {} };
    try {
      return { platform, status: "ok", metrics: await readPlatform(platform, handle, keys, fetcher) };
    } catch (e) {
      return { platform, status: "unavailable", metrics: {}, error: reason(e) };
    }
  }));
  return { date: now.toISOString().slice(0, 10), takenAt: now.toISOString(), readings };
}

/** Same-day rerun: new readings win, except a platform that worked earlier and failed now keeps the earlier reading. */
export function mergeReadings(old: Snapshot, fresh: Snapshot): Snapshot {
  const before = new Map(old.readings.map((r) => [r.platform, r]));
  return {
    ...fresh,
    readings: fresh.readings.map((r) => {
      const prev = before.get(r.platform);
      return r.status === "unavailable" && prev?.status === "ok" ? prev : r;
    }),
  };
}

// MARK: Storage

export async function readConfig(bucket: R2Bucket): Promise<PresenceConfig> {
  const o = await bucket.get(CONFIG_KEY);
  if (!o) return {};
  try {
    return cleanConfig(await o.json()) ?? {};
  } catch {
    return {};
  }
}

/** Known platforms with a non-empty string handle; null when the input is not an object of strings. */
export function cleanConfig(raw: unknown): PresenceConfig | null {
  const o = obj(raw);
  if (!o) return null;
  const out: PresenceConfig = {};
  for (const [k, v] of Object.entries(o)) {
    if (v === null || v === undefined) continue;
    if (typeof v !== "string" || v.length > 200) return null;
    if ((PLATFORMS as readonly string[]).includes(k) && v.trim()) out[k as PlatformId] = v.trim();
  }
  return out;
}

/** Takes today's snapshot and stores it, merged with an earlier one from the same day. */
export async function runPresence(env: PresenceKeys & { BACKUP: R2Bucket }, fetcher: Fetcher = fetch, now = new Date()): Promise<Snapshot> {
  let snap = await takeSnapshot(await readConfig(env.BACKUP), env, fetcher, now);
  const key = `${SNAPSHOT_PREFIX}${snap.date}.json`;
  const existing = await env.BACKUP.get(key);
  if (existing) {
    try {
      snap = mergeReadings((await existing.json()) as Snapshot, snap);
    } catch {
      // a damaged file is simply replaced
    }
  }
  await env.BACKUP.put(key, JSON.stringify(snap), { httpMetadata: { contentType: "application/json" } });
  return snap;
}

// MARK: Routes

type Env = { Bindings: PresenceKeys & { BACKUP: R2Bucket } };
export const presence = new Hono<Env>();

presence.get("/config", async (c) => c.json(await readConfig(c.env.BACKUP)));

presence.put("/config", async (c) => {
  let raw: unknown;
  try {
    raw = await c.req.json();
  } catch {
    return c.json({ error: "Expected a JSON object" }, 400);
  }
  const config = cleanConfig(raw);
  if (!config) return c.json({ error: "Expected {platform: handle} with string values" }, 400);
  await c.env.BACKUP.put(CONFIG_KEY, JSON.stringify(config), { httpMetadata: { contentType: "application/json" } });
  return c.json(config);
});

presence.get("/snapshots", async (c) => {
  const since = c.req.query("since");
  if (since !== undefined && !/^\d{4}-\d{2}-\d{2}$/.test(since)) return c.json({ error: "since must be YYYY-MM-DD" }, 400);
  const keys: string[] = [];
  let cursor: string | undefined;
  do {
    const page = await c.env.BACKUP.list({ prefix: SNAPSHOT_PREFIX, cursor });
    for (const o of page.objects) {
      const date = o.key.slice(SNAPSHOT_PREFIX.length, SNAPSHOT_PREFIX.length + 10);
      if (!since || date >= since) keys.push(o.key);
    }
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);
  keys.sort();
  const out: Snapshot[] = [];
  for (const k of keys) {
    const o = await c.env.BACKUP.get(k);
    if (!o) continue;
    try {
      out.push((await o.json()) as Snapshot);
    } catch {
      // skip a damaged day
    }
  }
  return c.json(out);
});

presence.post("/snapshot", async (c) => c.json(await runPresence(c.env)));
