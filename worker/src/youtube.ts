import { Hono } from "hono";
import { readCappedText } from "./http";

/**
 * YouTube & Shorts for the Life Clock's Time Spent, from the Google Takeout watch history.
 *
 * The PC script (`scripts/youtube_takeout.py`, a scheduled task on the PC) reads only the watch-history file of each
 * new Takeout export from Google Drive for Desktop's local folder and POSTs the views (video id, watched-at second, a Shorts hint) to `/youtube/history`; every export holds the whole
 * history, so the merge dedupes on (id, second). Durations come from the YouTube Data API `videos.list` (50 ids a
 * call, the Presence key `YOUTUBE_API_KEY`) and are cached, so each video is looked up once. The phone reads only
 * daily totals (`GET /youtube/daily?tz=`), never the list.
 *
 * ESTIMATE RULE (also in the app's ⓘ sheet): a view counts the video's full duration, capped at 60 minutes per view
 * so a livestream does not explode the total. A view is a Short when its URL was a /shorts/ link or the video
 * lasts 60 seconds or less (the API does not say whether a video is vertical). Unknown or unavailable durations
 * (deleted, private, upcoming live) count 0.
 *
 * R2 layout under `youtube/v1/`, sharded so that every request stays small (free plan CPU):
 * - `months/YYYY-MM.json`  {e: [[id, tSec, flags, dur]]} sorted by time; dur = seconds, -1 unavailable, null unknown
 * - `durations/<first char>.json`  {id: seconds | -1}: the lookup cache
 * - `pending.json`  {month: [ids still without a duration]}
 * - `meta.json`  {rev, updatedAt, months, views, pending}
 * - `daily.json`  the last answer of GET /youtube/daily, reused while rev and tz are the same
 * - `import.json`  the last import that brought new views (`GET /youtube/import-status`, the app's Today card)
 */

type Bindings = { BACKUP: R2Bucket; YOUTUBE_API_KEY?: string };

export const YT_PREFIX = "youtube/v1/";
/** Per view, at most this many seconds (livestreams). */
export const CAP_SECONDS = 3600;
/** A Short lasts at most this long (when the URL did not already say so). */
export const SHORT_MAX_SECONDS = 60;
export const FLAG_SHORTS_URL = 1;
/** Entries per POST, and the body cap. */
export const MAX_ENTRIES = 5000;
const MAX_BODY = 1_000_000;
/** videos.list calls per request: the free plan allows 50 outgoing fetches per invocation. */
export const MAX_API_CALLS = 20;
const IDS_PER_CALL = 50;
/** YouTube launched in 2005; anything earlier is a parsing error. */
const MIN_T = Date.UTC(2005, 0, 1) / 1000;
const VIDEO_ID = /^[A-Za-z0-9_-]{11}$/;

export type Entry = [id: string, t: number, flags: number, dur: number | null];
type Month = { e: Entry[] };
type Pending = Record<string, string[]>;
type Durations = Record<string, number>;
export type Meta = { rev: number; updatedAt: string | null; months: string[]; views: number; pending: number };
export type DailyDay = { seconds: number; shorts: number; normal: number; views: number };
export type Daily = {
  version: 1;
  tz: string;
  updatedAt: string | null;
  videos: number;
  views: number;
  pending: number;
  capMinutes: number;
  rule: string;
  days: Record<string, DailyDay>;
};

export const RULE = "Each view counts the video's full duration, capped at 60 minutes per view; Shorts are /shorts/ links or videos of 60 seconds or less.";

// MARK: Pure rules

/** Seconds a view counts: the full duration, capped at 60 minutes; 0 when unknown or unavailable. */
export function viewSeconds(dur: number | null): number {
  return dur !== null && dur > 0 ? Math.min(dur, CAP_SECONDS) : 0;
}

export function isShort(flags: number, dur: number | null): boolean {
  return (flags & FLAG_SHORTS_URL) !== 0 || (dur !== null && dur > 0 && dur <= SHORT_MAX_SECONDS);
}

/** ISO 8601 duration of videos.list ("PT1H2M3S", "P1DT2H", "P0D") → seconds; null when it cannot be read. */
export function parseDuration(s: string): number | null {
  const m = /^P(?:(\d+)W)?(?:(\d+)D)?(?:T(?:(\d+)H)?(?:(\d+)M)?(?:(\d+(?:\.\d+)?)S)?)?$/.exec(s);
  if (!m) return null;
  const [w, d, h, min, sec] = m.slice(1).map((x) => (x ? Number(x) : 0));
  return Math.round(((w * 7 + d) * 24 + h) * 3600 + min * 60 + sec);
}

export function monthOf(t: number): string {
  return new Date(t * 1000).toISOString().slice(0, 7);
}

function shardOf(id: string): string {
  // '-' and '_' are valid file names in R2 keys; keep case apart ("a" and "A" are different shards)
  const c = id[0];
  return /[A-Z]/.test(c) ? `U${c}` : c;
}

/** Validates the POSTed rows: [[id, tSec, flags?]] or [{v, t, s?}]. Bad rows are skipped and counted. */
export function cleanEntries(raw: unknown, now = Date.now()): { entries: [string, number, number][]; skipped: number } {
  const out: [string, number, number][] = [];
  let skipped = 0;
  if (!Array.isArray(raw)) return { entries: out, skipped };
  const maxT = now / 1000 + 86_400;
  for (const r of raw) {
    let id: unknown, t: unknown, f: unknown;
    if (Array.isArray(r)) [id, t, f] = r;
    else if (r && typeof r === "object") ({ v: id, t, s: f } = r as { v?: unknown; t?: unknown; s?: unknown });
    const flags = f === 1 || f === true ? FLAG_SHORTS_URL : 0;
    if (typeof id !== "string" || !VIDEO_ID.test(id) || typeof t !== "number" || !Number.isFinite(t) || t < MIN_T || t > maxT) {
      skipped++;
      continue;
    }
    out.push([id, Math.floor(t), flags]);
  }
  return { entries: out, skipped };
}

/** Adds rows to a month, keeping one per (id, second); returns the rows that were new. */
export function mergeMonth(month: Month, rows: [string, number, number][]): [string, number, number][] {
  const have = new Map<string, Entry>();
  for (const e of month.e) have.set(`${e[0]}|${e[1]}`, e);
  const added: [string, number, number][] = [];
  for (const r of rows) {
    const key = `${r[0]}|${r[1]}`;
    const old = have.get(key);
    if (old) {
      old[2] |= r[2]; // a later export may know it was a /shorts/ link
      continue;
    }
    const e: Entry = [r[0], r[1], r[2], null];
    have.set(key, e);
    month.e.push(e);
    added.push(r);
  }
  if (added.length) month.e.sort((a, b) => a[1] - b[1] || (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : 0));
  return added;
}

/** "Europe/Rome" → a function from Unix seconds to the local "YYYY-MM-DD". The offset is worked out once per UTC
 *  day (twice, to catch a DST change inside it) and per hour only on the few days that change. */
export function localDay(tz: string): (t: number) => string {
  const fmt = new Intl.DateTimeFormat("en-CA", {
    timeZone: tz, hourCycle: "h23", year: "numeric", month: "2-digit", day: "2-digit", hour: "2-digit", minute: "2-digit", second: "2-digit",
  });
  const offsetAt = (ms: number): number => {
    const p: Record<string, number> = {};
    for (const part of fmt.formatToParts(new Date(ms))) if (part.type !== "literal") p[part.type] = Number(part.value);
    return Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute, p.second) - Math.floor(ms / 1000) * 1000;
  };
  const byDay = new Map<number, number>();
  const byHour = new Map<number, number>();
  return (t: number) => {
    const day = Math.floor(t / 86_400);
    let o = byDay.get(day);
    if (o === undefined) {
      const a = offsetAt(day * 86_400_000), b = offsetAt((day + 1) * 86_400_000 - 1000);
      o = a === b ? a : NaN;
      byDay.set(day, o);
    }
    if (Number.isNaN(o)) {
      const hour = Math.floor(t / 3600);
      o = byHour.get(hour);
      if (o === undefined) {
        o = offsetAt(hour * 3_600_000);
        byHour.set(hour, o);
      }
    }
    return new Date(t * 1000 + o).toISOString().slice(0, 10);
  };
}

export function validTimeZone(tz: string): boolean {
  if (!tz || tz.length > 64) return false;
  try {
    new Intl.DateTimeFormat("en-US", { timeZone: tz });
    return true;
  } catch {
    return false;
  }
}

/** Daily totals of the months, in the local days of `tz`. */
export function dailyTotals(months: Month[], tz: string): { days: Record<string, DailyDay>; videos: number; views: number } {
  const day = localDay(tz);
  const days: Record<string, DailyDay> = {};
  const ids = new Set<string>();
  let views = 0;
  for (const m of months) {
    for (const [id, t, flags, dur] of m.e) {
      ids.add(id);
      views++;
      const s = viewSeconds(dur);
      const key = day(t);
      const d = (days[key] ??= { seconds: 0, shorts: 0, normal: 0, views: 0 });
      d.views++;
      if (s === 0) continue;
      d.seconds += s;
      if (isShort(flags, dur)) d.shorts += s;
      else d.normal += s;
    }
  }
  return { days, videos: ids.size, views };
}

// MARK: Import status

/** The last import that brought new views. One script run may POST several chunks: they are one import when they
 *  carry the same `run` id (or, without one, when they come within `RUN_WINDOW_S` of each other). */
export type ImportRecord = {
  lastImportAt: string | null;
  newViews: number;
  run: string | null;
  imports: number;
};
export type ImportStatus = {
  lastImportAt: string | null;
  newViews: number;
  imports: number;
  views: number;
  pending: number;
  historyUpdatedAt: string | null;
};
export const RUN_WINDOW_S = 30 * 60;
const RUN_ID = /^[A-Za-z0-9._:-]{1,64}$/;

export const emptyImport = (): ImportRecord => ({ lastImportAt: null, newViews: 0, run: null, imports: 0 });

export function cleanRun(raw: unknown): string | null {
  return typeof raw === "string" && RUN_ID.test(raw) ? raw : null;
}

/** The record after a POST that added `added` views (unchanged when nothing was new). */
export function nextImport(prev: ImportRecord, added: number, run: string | null, now: Date): ImportRecord {
  if (added <= 0) return prev;
  const last = prev.lastImportAt ? Date.parse(prev.lastImportAt) : NaN;
  const sameRun = run !== null
    ? run === prev.run
    : prev.run === null && Number.isFinite(last) && now.getTime() - last <= RUN_WINDOW_S * 1000;
  return sameRun
    ? { ...prev, lastImportAt: now.toISOString(), newViews: prev.newViews + added }
    : { lastImportAt: now.toISOString(), newViews: added, run, imports: prev.imports + 1 };
}

export async function recordImport(bucket: R2Bucket, added: number, run: string | null, now = new Date()): Promise<ImportRecord> {
  const prev = await readJSON<ImportRecord>(bucket, "import.json", emptyImport());
  const next = nextImport({ ...emptyImport(), ...prev }, added, run, now);
  if (added > 0) await writeJSON(bucket, "import.json", next);
  return next;
}

/** What the app's Today card needs: counts and times only, never a video. */
export async function importStatus(bucket: R2Bucket): Promise<ImportStatus> {
  const rec = { ...emptyImport(), ...(await readJSON<ImportRecord>(bucket, "import.json", emptyImport())) };
  const meta = await readJSON<Meta>(bucket, "meta.json", emptyMeta());
  return {
    lastImportAt: rec.lastImportAt, newViews: rec.newViews, imports: rec.imports,
    views: meta.views, pending: meta.pending, historyUpdatedAt: meta.updatedAt,
  };
}

// MARK: Storage

async function readJSON<T>(bucket: R2Bucket, key: string, fallback: T): Promise<T> {
  const o = await bucket.get(YT_PREFIX + key);
  if (!o) return fallback;
  try {
    return (await o.json()) as T;
  } catch {
    return fallback;
  }
}

async function writeJSON(bucket: R2Bucket, key: string, value: unknown): Promise<void> {
  await bucket.put(YT_PREFIX + key, JSON.stringify(value), { httpMetadata: { contentType: "application/json" } });
}

const emptyMeta = (): Meta => ({ rev: 0, updatedAt: null, months: [], views: 0, pending: 0 });

/** The duration cache, shard by shard, read only when needed. */
class DurationCache {
  private shards = new Map<string, Durations>();
  private dirty = new Set<string>();
  constructor(private bucket: R2Bucket) {}

  private async shard(id: string): Promise<Durations> {
    const s = shardOf(id);
    let d = this.shards.get(s);
    if (!d) {
      d = await readJSON<Durations>(this.bucket, `durations/${s}.json`, {});
      this.shards.set(s, d);
    }
    return d;
  }

  async get(id: string): Promise<number | undefined> {
    return (await this.shard(id))[id];
  }

  async set(id: string, seconds: number): Promise<void> {
    (await this.shard(id))[id] = seconds;
    this.dirty.add(shardOf(id));
  }

  async flush(): Promise<void> {
    for (const s of this.dirty) await writeJSON(this.bucket, `durations/${s}.json`, this.shards.get(s));
    this.dirty.clear();
  }
}

function countPending(p: Pending): number {
  const ids = new Set<string>();
  for (const list of Object.values(p)) for (const id of list) ids.add(id);
  return ids.size;
}

/** Merges POSTed views into the months; durations already cached are filled in at once, the rest wait. */
export async function importViews(bucket: R2Bucket, rows: [string, number, number][], now = new Date()):
Promise<{ added: number; views: number; pending: number }> {
  const meta = await readJSON<Meta>(bucket, "meta.json", emptyMeta());
  const pending = await readJSON<Pending>(bucket, "pending.json", {});
  const cache = new DurationCache(bucket);
  const byMonth = new Map<string, [string, number, number][]>();
  for (const r of rows) {
    const m = monthOf(r[1]);
    let list = byMonth.get(m);
    if (!list) byMonth.set(m, (list = []));
    list.push(r);
  }
  let added = 0;
  const months = new Set(meta.months);
  for (const [key, list] of [...byMonth].sort(([a], [b]) => (a < b ? -1 : 1))) {
    const month = await readJSON<Month>(bucket, `months/${key}.json`, { e: [] });
    const fresh = mergeMonth(month, list);
    if (!fresh.length) continue;
    added += fresh.length;
    const waiting = new Set(pending[key] ?? []);
    for (const e of month.e) {
      if (e[3] !== null) continue;
      const d = await cache.get(e[0]);
      if (d !== undefined) e[3] = d;
      else waiting.add(e[0]);
    }
    if (waiting.size) pending[key] = [...waiting];
    else delete pending[key];
    await writeJSON(bucket, `months/${key}.json`, month);
    months.add(key);
  }
  if (added) {
    meta.rev++;
    meta.updatedAt = now.toISOString();
    meta.months = [...months].sort();
    meta.views += added;
    meta.pending = countPending(pending);
    await writeJSON(bucket, "pending.json", pending);
    await writeJSON(bucket, "meta.json", meta);
  }
  return { added, views: meta.views, pending: meta.pending };
}

/** videos.list for up to 50 ids → id → seconds (-1 for ids the API does not return or cannot time). */
async function lookUp(ids: string[], key: string, fetcher: typeof fetch): Promise<Map<string, number>> {
  const url = `https://www.googleapis.com/youtube/v3/videos?part=contentDetails&maxResults=50&id=${ids.join(",")}&key=${encodeURIComponent(key)}`;
  const r = await fetcher(url, { headers: { Accept: "application/json" } });
  if (!r.ok) {
    await r.body?.cancel().catch(() => {});
    throw new Error(`YouTube API ${r.status}`);
  }
  const body = JSON.parse(await readCappedText(r, 2_000_000)) as { items?: { id?: string; contentDetails?: { duration?: string } }[] };
  const out = new Map<string, number>(ids.map((id) => [id, -1]));
  for (const it of body.items ?? []) {
    if (!it.id || !out.has(it.id)) continue;
    const s = parseDuration(it.contentDetails?.duration ?? "");
    out.set(it.id, s !== null && s > 0 ? s : -1);
  }
  return out;
}

/**
 * Looks up the durations still missing, month by month (at most `MAX_API_CALLS` videos.list calls), and writes them
 * into the cache and the months. Call again until `pending` is 0.
 */
export async function fillDurations(bucket: R2Bucket, apiKey: string | undefined, fetcher: typeof fetch = fetch,
  maxCalls = MAX_API_CALLS, now = new Date()): Promise<{ looked: number; pending: number; error?: string }> {
  const meta = await readJSON<Meta>(bucket, "meta.json", emptyMeta());
  const pending = await readJSON<Pending>(bucket, "pending.json", {});
  if (!Object.keys(pending).length) return { looked: 0, pending: 0 };
  if (!apiKey) return { looked: 0, pending: meta.pending, error: "YOUTUBE_API_KEY is not set on the Worker" };
  const cache = new DurationCache(bucket);
  let calls = 0, looked = 0;
  let error: string | undefined;
  let changed = false;
  for (const key of Object.keys(pending).sort()) {
    const unknown: string[] = [];
    for (const id of new Set(pending[key])) if ((await cache.get(id)) === undefined) unknown.push(id);
    for (let i = 0; i < unknown.length && calls < maxCalls && !error; i += IDS_PER_CALL) {
      const batch = unknown.slice(i, i + IDS_PER_CALL);
      calls++;
      try {
        for (const [id, s] of await lookUp(batch, apiKey, fetcher)) await cache.set(id, s);
        looked += batch.length;
      } catch (e) {
        error = e instanceof Error ? e.message : String(e);
      }
    }
    const month = await readJSON<Month>(bucket, `months/${key}.json`, { e: [] });
    const left = new Set<string>();
    let monthChanged = false;
    for (const e of month.e) {
      if (e[3] !== null) continue;
      const d = await cache.get(e[0]);
      if (d === undefined) left.add(e[0]);
      else {
        e[3] = d;
        monthChanged = true;
      }
    }
    if (monthChanged) await writeJSON(bucket, `months/${key}.json`, month);
    if (left.size) pending[key] = [...left];
    else delete pending[key];
    changed = changed || monthChanged || !left.size;
    if (calls >= maxCalls || error) break;
  }
  await cache.flush();
  if (changed) {
    meta.rev++;
    meta.updatedAt = now.toISOString();
    meta.pending = countPending(pending);
    await writeJSON(bucket, "pending.json", pending);
    await writeJSON(bucket, "meta.json", meta);
  }
  return { looked, pending: countPending(pending), ...(error ? { error } : {}) };
}

/** Daily totals in `tz`, cached in R2 until the history or the durations change. */
export async function daily(bucket: R2Bucket, tz: string): Promise<Daily> {
  const meta = await readJSON<Meta>(bucket, "meta.json", emptyMeta());
  const cached = await readJSON<{ rev: number; body: Daily } | null>(bucket, "daily.json", null);
  if (cached && cached.rev === meta.rev && cached.body?.tz === tz) return cached.body;
  const months: Month[] = [];
  for (const key of meta.months) months.push(await readJSON<Month>(bucket, `months/${key}.json`, { e: [] }));
  const t = dailyTotals(months, tz);
  const body: Daily = {
    version: 1, tz, updatedAt: meta.updatedAt, videos: t.videos, views: t.views, pending: meta.pending,
    capMinutes: CAP_SECONDS / 60, rule: RULE, days: t.days,
  };
  await writeJSON(bucket, "daily.json", { rev: meta.rev, body });
  return body;
}

// MARK: Routes (behind the app token, like every route but /auth and /mcp)

export const youtube = new Hono<{ Bindings: Bindings }>();

youtube.post("/history", async (c) => {
  if (Number(c.req.header("Content-Length") ?? 0) > MAX_BODY) return c.json({ error: "Body too large" }, 413);
  let body: { entries?: unknown; run?: unknown };
  try {
    body = JSON.parse(await readCappedText(new Response(c.req.raw.body), MAX_BODY)) as { entries?: unknown; run?: unknown };
  } catch (e) {
    const big = e instanceof Error && e.message === "Body too large";
    return c.json({ error: big ? "Body too large" : "Expected JSON {entries}" }, big ? 413 : 400);
  }
  if (!Array.isArray(body?.entries)) return c.json({ error: "Expected JSON {entries: [[videoId, unixSeconds, shorts]]}" }, 400);
  if (body.entries.length > MAX_ENTRIES) return c.json({ error: `At most ${MAX_ENTRIES} entries per request` }, 413);
  const { entries, skipped } = cleanEntries(body.entries);
  const r = await importViews(c.env.BACKUP, entries);
  await recordImport(c.env.BACKUP, r.added, cleanRun(body.run));
  return c.json({ ...r, received: body.entries.length, skipped });
});

youtube.get("/import-status", async (c) => c.json(await importStatus(c.env.BACKUP)));

youtube.post("/fill", async (c) => c.json(await fillDurations(c.env.BACKUP, c.env.YOUTUBE_API_KEY)));

youtube.get("/daily", async (c) => {
  const tz = c.req.query("tz") || "UTC";
  if (!validTimeZone(tz)) return c.json({ error: "Unknown time zone" }, 400);
  return c.json(await daily(c.env.BACKUP, tz));
});
