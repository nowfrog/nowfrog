import { Hono, type Context } from "hono";
import { readCappedText } from "./http";

/**
 * Inventory › eBay: current asking prices for one product, from the eBay Browse API (`item_summary/search`).
 * These are listings for sale, not sold prices (Marketplace Insights, the sold data, is restricted by eBay).
 *
 * - `GET /inventory/ebay-search`: up to 50 listings for the picker, where Andrea ticks the ones that ARE the product.
 * - `GET /inventory/ebay-estimate`: median/p25/p75/count of the listings that pass a match (IQR outliers dropped).
 * - `PUT /inventory/ebay-watch`: the full list of tracked matches (no names, places, photos or prices but the range).
 * - `GET /inventory/ebay-watch/results`: the weekly cron's latest reading per tracked item.
 *
 * Secrets: EBAY_CLIENT_ID / EBAY_CLIENT_SECRET (production keyset, OAuth client credentials). Missing: 503
 * `{error:"not_configured"}`. eBay failing: 502 `{error:"ebay_error", detail}` with eBay's status and message, which
 * the picker shows ("eBay didn't answer: …"). Searches are cached for 24 h in the Cache API.
 */

export type EbayEnv = { BACKUP: R2Bucket; EBAY_CLIENT_ID?: string; EBAY_CLIENT_SECRET?: string };

export const TOKEN_URL = "https://api.ebay.com/identity/v1/oauth2/token";
export const SEARCH_URL = "https://api.ebay.com/buy/browse/v1/item_summary/search";
export const SCOPE = "https://api.ebay.com/oauth/api_scope";
export const WATCH_KEY = "inventory/ebay-watch.json";
export const RESULTS_KEY = "inventory/ebay-results.json";
export const MAX_WATCH = 300;
export const MAX_QUERY = 120;
export const PICKER_LIMIT = 50;
export const ESTIMATE_LIMIT = 100;
export const CACHE_SECONDS = 24 * 3600;
/** A watched match is not searched again within this window (eBay's call limits). */
export const SKIP_WINDOW_MS = 6 * 24 * 3600 * 1000;
export const CONCURRENCY = 2;
export const MARKETPLACES = new Set(["EBAY_IT", "EBAY_DE", "EBAY_FR", "EBAY_ES", "EBAY_GB", "EBAY_US"]);

export type Condition = "any" | "new" | "used";

export interface Listing {
  id: string;
  title: string;
  price: number;
  currency: string;
  condition?: string;
  epid?: string;
  categoryId?: string;
  image?: string;
  url?: string;
}

/** How to find exactly one product again: what the phone learnt from the ticked listings. */
export interface Match {
  q?: string;
  epid?: string;
  gtin?: string;
  categoryId?: string;
  exclude: string[];
  condition: Condition;
  min?: number;
  max?: number;
  marketplace: string;
}

export interface Watch extends Match {
  id: string;
}

export interface Stats {
  median: number | null;
  p25: number | null;
  p75: number | null;
  count: number;
  currency: string | null;
}

export interface WatchResult extends Stats {
  id: string;
  checkedAt: string;
  /** The match it was computed for: a changed match is searched again at the next run. */
  sig: string;
}

export class NotConfigured extends Error {}

/** eBay refused or failed a call: the step, the HTTP status and eBay's own message (never the keys). */
export class EbayError extends Error {
  constructor(readonly step: "token" | "search", readonly status: number, readonly ebayMessage: string) {
    super(`eBay ${step} ${status}${ebayMessage ? `: ${ebayMessage}` : ""}`);
  }
}

/** eBay's message from an error body (Browse `errors[0]`, OAuth `error_description`), one line, without the keys. */
export async function ebayMessage(r: Response, env?: EbayEnv): Promise<string> {
  let m = "";
  try {
    const j = JSON.parse(await readCappedText(r, 100_000)) as {
      errors?: { longMessage?: string; message?: string }[]; error_description?: string; error?: string;
    };
    const e = j.errors?.[0];
    m = String(e?.longMessage ?? e?.message ?? j.error_description ?? j.error ?? "");
  } catch {
    return "";
  }
  for (const secret of [env?.EBAY_CLIENT_ID, env?.EBAY_CLIENT_SECRET]) if (secret) m = m.split(secret).join("…");
  return m.replace(/\s+/g, " ").trim().slice(0, 240);
}

/** What the picker shows after "eBay didn't answer: ". */
export function describeEbayFailure(e: unknown): string {
  if (e instanceof EbayError) {
    const said = e.ebayMessage ? `: ${e.ebayMessage}` : "";
    if (e.step === "token") {
      return e.status === 401 || e.status === 400
        ? `eBay refused the nowfrog keys (token HTTP ${e.status}${said}). Check EBAY_CLIENT_ID / EBAY_CLIENT_SECRET (production keyset).`
        : `eBay's login failed (token HTTP ${e.status}${said}).`;
    }
    if (e.status === 429) return `eBay's call limit for today was reached (search HTTP 429${said}). Try again tomorrow.`;
    if (e.status === 401 || e.status === 403) return `eBay refused the search (HTTP ${e.status}${said}).`;
    return `eBay's search failed (HTTP ${e.status}${said}).`;
  }
  const why = e instanceof Error ? e.message : String(e);
  return `eBay could not be reached (${why.slice(0, 200)}).`;
}

export function configured(env: EbayEnv): boolean {
  return !!env.EBAY_CLIENT_ID && !!env.EBAY_CLIENT_SECRET;
}

// MARK: Text and statistics (the same rules as the app's PossessionEbayMatcher)

/** Lower-case, accent-free words. */
export function tokens(s: string): string[] {
  return s.normalize("NFD").replace(/[\u0300-\u036f]/g, "").toLowerCase().split(/[^\p{L}\p{N}]+/u).filter(Boolean);
}

/** Linear interpolation between closest ranks; `sorted` ascending. */
export function quantile(sorted: number[], q: number): number {
  if (!sorted.length) return 0;
  const pos = (sorted.length - 1) * q;
  const lo = Math.floor(pos), hi = Math.ceil(pos);
  return sorted[lo] + (sorted[hi] - sorted[lo]) * (pos - lo);
}

const cents = (v: number) => Math.round(v * 100) / 100;

/** Drops prices outside Q1 − 1.5·IQR … Q3 + 1.5·IQR (needs 4 prices to judge). */
export function dropOutliers(prices: number[]): number[] {
  if (prices.length < 4) return prices;
  const s = [...prices].sort((a, b) => a - b);
  const q1 = quantile(s, 0.25), q3 = quantile(s, 0.75), iqr = q3 - q1;
  return prices.filter((p) => p >= q1 - 1.5 * iqr && p <= q3 + 1.5 * iqr);
}

export function stats(prices: number[], currency: string | null): Stats {
  if (!prices.length) return { median: null, p25: null, p75: null, count: 0, currency };
  const s = [...prices].sort((a, b) => a - b);
  return { median: cents(quantile(s, 0.5)), p25: cents(quantile(s, 0.25)), p75: cents(quantile(s, 0.75)), count: s.length, currency };
}

/** Whether a listing passes a saved match: no excluded word (or phrase), the category (unless matched by product), the range. */
export function passes(l: Listing, m: Match): boolean {
  const words = tokens(l.title);
  const set = new Set(words);
  const joined = ` ${words.join(" ")} `;
  for (const e of m.exclude) {
    const t = tokens(e);
    if (t.length === 1 && set.has(t[0])) return false;
    if (t.length > 1 && joined.includes(` ${t.join(" ")} `)) return false;
  }
  if (m.categoryId && !m.epid && l.categoryId && l.categoryId !== m.categoryId) return false;
  if (m.min !== undefined && l.price < m.min) return false;
  if (m.max !== undefined && l.price > m.max) return false;
  return true;
}

/** The estimate of the listings that pass the match, in the most common currency, outliers dropped. */
export function estimate(listings: Listing[], m: Match): Stats {
  const kept = listings.filter((l) => passes(l, m));
  const counts = new Map<string, number>();
  for (const l of kept) counts.set(l.currency, (counts.get(l.currency) ?? 0) + 1);
  const currency = [...counts.entries()].sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))[0]?.[0] ?? null;
  return stats(dropOutliers(kept.filter((l) => l.currency === currency).map((l) => l.price)), currency);
}

// MARK: Parsing requests

function clean(s: unknown, max: number): string | undefined {
  if (typeof s !== "string") return undefined;
  const t = s.split(/\s+/).filter(Boolean).join(" ").slice(0, max);
  return t || undefined;
}

function digits(s: unknown, max: number): string | undefined {
  const t = clean(s, max);
  return t && /^\d+$/.test(t) ? t : undefined;
}

function money(v: unknown): number | undefined {
  const n = typeof v === "string" ? Number(v) : v;
  return typeof n === "number" && Number.isFinite(n) && n >= 0 ? n : undefined;
}

/** A match from query parameters or a JSON object; null when it has nothing to search for. */
export function parseMatch(src: Record<string, unknown>): Match | null {
  const condition: Condition = src.condition === "new" || src.condition === "used" ? src.condition : "any";
  const marketplace = typeof src.marketplace === "string" && MARKETPLACES.has(src.marketplace) ? src.marketplace : "EBAY_IT";
  const rawExclude = Array.isArray(src.exclude) ? src.exclude : typeof src.exclude === "string" ? src.exclude.split(",") : [];
  const exclude = rawExclude.map((e) => clean(e, 40)).filter((e): e is string => !!e).slice(0, 20);
  const m: Match = {
    q: clean(src.q, MAX_QUERY), epid: digits(src.epid, 20), gtin: digits(src.gtin, 14), categoryId: digits(src.categoryId, 12),
    exclude, condition, min: money(src.min), max: money(src.max), marketplace,
  };
  return m.q || m.epid || m.gtin ? m : null;
}

/** What identifies a search (excludes and the range are applied afterwards, so they don't change it). */
export function searchSignature(m: Match): string {
  return JSON.stringify([m.q ?? "", m.epid ?? "", m.gtin ?? "", m.categoryId ?? "", m.condition, m.marketplace]);
}

export function matchSignature(m: Match): string {
  return JSON.stringify([searchSignature(m), [...m.exclude].sort(), m.min ?? null, m.max ?? null]);
}

// MARK: eBay

let cachedToken: { token: string; expires: number } | null = null;

/** For tests. */
export function resetEbayToken(): void {
  cachedToken = null;
}

export async function ebayToken(env: EbayEnv, fetchImpl: typeof fetch = fetch, now = Date.now()): Promise<string> {
  if (!configured(env)) throw new NotConfigured();
  if (cachedToken && cachedToken.expires > now + 60_000) return cachedToken.token;
  const r = await fetchImpl(TOKEN_URL, {
    method: "POST",
    headers: {
      Authorization: `Basic ${btoa(`${env.EBAY_CLIENT_ID}:${env.EBAY_CLIENT_SECRET}`)}`,
      "Content-Type": "application/x-www-form-urlencoded",
    },
    body: new URLSearchParams({ grant_type: "client_credentials", scope: SCOPE }).toString(),
  });
  if (!r.ok) throw new EbayError("token", r.status, await ebayMessage(r, env));
  let j: { access_token?: string; expires_in?: number };
  try {
    j = JSON.parse(await readCappedText(r, 100_000)) as { access_token?: string; expires_in?: number };
  } catch {
    throw new EbayError("token", r.status, "the answer was not JSON");
  }
  if (!j.access_token) throw new EbayError("token", r.status, "no access token in the answer");
  cachedToken = { token: j.access_token, expires: now + (j.expires_in ?? 7200) * 1000 };
  return j.access_token;
}

export function searchURL(m: Match, limit: number): string {
  const u = new URL(SEARCH_URL);
  if (m.q) u.searchParams.set("q", m.q);
  if (m.epid) u.searchParams.set("epid", m.epid);
  if (m.gtin) u.searchParams.set("gtin", m.gtin);
  if (m.categoryId && !m.epid) u.searchParams.set("category_ids", m.categoryId);
  const filters = ["buyingOptions:{FIXED_PRICE}"];
  if (m.condition === "new") filters.push("conditions:{NEW}");
  if (m.condition === "used") filters.push("conditions:{USED}");
  u.searchParams.set("filter", filters.join(","));
  u.searchParams.set("limit", String(limit));
  return u.toString();
}

interface ItemSummary {
  itemId?: string;
  title?: string;
  price?: { value?: string; currency?: string };
  condition?: string;
  epid?: string;
  categories?: { categoryId?: string }[];
  leafCategoryIds?: string[];
  image?: { imageUrl?: string };
  thumbnailImages?: { imageUrl?: string }[];
  itemWebUrl?: string;
}

export function parseListings(json: unknown): Listing[] {
  const items = ((json as { itemSummaries?: ItemSummary[] })?.itemSummaries ?? []);
  const out: Listing[] = [];
  for (const i of items) {
    const price = Number(i.price?.value);
    if (!i.itemId || !i.title || !Number.isFinite(price) || price <= 0) continue;
    const image = i.thumbnailImages?.[0]?.imageUrl ?? i.image?.imageUrl;
    out.push({
      id: i.itemId, title: i.title.slice(0, 200), price, currency: (i.price?.currency ?? "EUR").toUpperCase(),
      condition: i.condition, epid: i.epid, categoryId: i.leafCategoryIds?.[0] ?? i.categories?.[0]?.categoryId,
      image: image?.startsWith("https://") ? image : undefined,
      url: i.itemWebUrl?.startsWith("https://") ? i.itemWebUrl : undefined,
    });
  }
  return out;
}

/** Listings for a match from eBay (or from the 24 h cache). */
export async function searchListings(env: EbayEnv, m: Match, limit: number,
                                     opts: { fetchImpl?: typeof fetch; cache?: Cache | null } = {}): Promise<Listing[]> {
  const fetchImpl = opts.fetchImpl ?? fetch;
  const cache = opts.cache === undefined ? ((globalThis as unknown as { caches?: { default?: Cache } }).caches?.default ?? null) : opts.cache;
  const url = searchURL(m, limit);
  const key = new Request(`https://ebay-cache.nowfrog.invalid/${encodeURIComponent(m.marketplace)}?u=${encodeURIComponent(url)}`);
  if (cache) {
    const hit = await cache.match(key);
    if (hit) return (await hit.json()) as Listing[];
  }
  const token = await ebayToken(env, fetchImpl);
  const r = await fetchImpl(url, {
    headers: { Authorization: `Bearer ${token}`, "X-EBAY-C-MARKETPLACE-ID": m.marketplace, Accept: "application/json" },
  });
  if (r.status === 401) resetEbayToken();
  if (!r.ok) throw new EbayError("search", r.status, await ebayMessage(r, env));
  const listings = parseListings(JSON.parse(await readCappedText(r, 3_000_000)));
  if (cache) {
    await cache.put(key, new Response(JSON.stringify(listings), {
      headers: { "Content-Type": "application/json", "Cache-Control": `max-age=${CACHE_SECONDS}` },
    }));
  }
  return listings;
}

// MARK: Watch list and the weekly run

async function readJSON<T>(bucket: R2Bucket, key: string, fallback: T): Promise<T> {
  const o = await bucket.get(key);
  if (!o) return fallback;
  try {
    return (await o.json()) as T;
  } catch {
    return fallback;
  }
}

async function writeJSON(bucket: R2Bucket, key: string, value: unknown): Promise<void> {
  await bucket.put(key, JSON.stringify(value), { httpMetadata: { contentType: "application/json" } });
}

export const readWatch = (b: R2Bucket) => readJSON<Watch[]>(b, WATCH_KEY, []);
export const readResults = (b: R2Bucket) => readJSON<WatchResult[]>(b, RESULTS_KEY, []);

const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export function parseWatchList(body: unknown): Watch[] | null {
  if (!Array.isArray(body) || body.length > MAX_WATCH) return null;
  const out: Watch[] = [];
  const seen = new Set<string>();
  for (const e of body) {
    if (!e || typeof e !== "object") return null;
    const id = (e as { id?: unknown }).id;
    if (typeof id !== "string" || !UUID_RE.test(id)) return null;
    const m = parseMatch(e as Record<string, unknown>);
    if (!m || seen.has(id.toUpperCase())) continue;
    seen.add(id.toUpperCase());
    out.push({ id: id.toUpperCase(), ...m });
  }
  return out;
}

/** ISO 8601 without milliseconds (what the app's decoder reads). */
export const isoSeconds = (ms: number) => new Date(ms).toISOString().replace(/\.\d{3}Z$/, "Z");

/**
 * The weekly cron: each watched match not checked in the last 6 days (or changed since) is searched again, two at a
 * time; a failure keeps the previous reading. Results for matches no longer watched are dropped.
 */
export async function runEbayWatch(env: EbayEnv, opts: { fetchImpl?: typeof fetch; cache?: Cache | null; now?: number } = {}):
    Promise<{ checked: number; skipped: number; failed: number; configured: boolean }> {
  if (!configured(env)) return { checked: 0, skipped: 0, failed: 0, configured: false };
  const now = opts.now ?? Date.now();
  const watch = await readWatch(env.BACKUP);
  const old = new Map((await readResults(env.BACKUP)).map((r) => [r.id, r]));
  const next = new Map<string, WatchResult>();
  const due: Watch[] = [];
  let skipped = 0;
  for (const w of watch) {
    const prev = old.get(w.id);
    if (prev && prev.sig === matchSignature(w) && now - Date.parse(prev.checkedAt) < SKIP_WINDOW_MS) {
      next.set(w.id, prev);
      skipped++;
    } else {
      due.push(w);
    }
  }
  let checked = 0, failed = 0;
  const queue = [...due];
  async function worker(): Promise<void> {
    for (let w = queue.shift(); w; w = queue.shift()) {
      try {
        const listings = await searchListings(env, w, ESTIMATE_LIMIT, opts);
        next.set(w.id, { id: w.id, ...estimate(listings, w), checkedAt: isoSeconds(now), sig: matchSignature(w) });
        checked++;
      } catch (e) {
        failed++;
        console.error("inventory eBay watch:", describeEbayFailure(e));
        const prev = old.get(w.id);
        if (prev) next.set(w.id, prev);
      }
    }
  }
  await Promise.all(Array.from({ length: CONCURRENCY }, worker));
  await writeJSON(env.BACKUP, RESULTS_KEY, watch.map((w) => next.get(w.id)).filter(Boolean));
  return { checked, skipped, failed, configured: true };
}

// MARK: Routes

export const inventory = new Hono<{ Bindings: EbayEnv }>();

const notConfigured = { error: "not_configured" } as const;

/** 503 not_configured, or 502 `ebay_error` with the reason (eBay's status and message) for the picker and the logs. */
function ebayFailure(c: Context<{ Bindings: EbayEnv }>, e: unknown): Response {
  if (e instanceof NotConfigured) return c.json(notConfigured, 503);
  const detail = describeEbayFailure(e);
  console.error("inventory eBay:", detail);
  return c.json({ error: "ebay_error", detail }, 502);
}

function queryRecord(url: string): Record<string, unknown> {
  const p = new URL(url).searchParams;
  return Object.fromEntries([...p.keys()].map((k) => [k, p.get(k)]));
}

inventory.get("/ebay-search", async (c) => {
  if (!configured(c.env)) return c.json(notConfigured, 503);
  const m = parseMatch(queryRecord(c.req.url));
  if (!m) return c.json({ error: "Expected q, epid or gtin" }, 400);
  try {
    // Excludes and the range are not applied: the picker shows everything and Andrea decides.
    const listings = await searchListings(c.env, m, PICKER_LIMIT);
    return c.json({ listings, marketplace: m.marketplace });
  } catch (e) {
    return ebayFailure(c, e);
  }
});

inventory.get("/ebay-estimate", async (c) => {
  if (!configured(c.env)) return c.json(notConfigured, 503);
  const m = parseMatch(queryRecord(c.req.url));
  if (!m) return c.json({ error: "Expected q, epid or gtin" }, 400);
  try {
    const s = estimate(await searchListings(c.env, m, ESTIMATE_LIMIT), m);
    return c.json({ ...s, marketplace: m.marketplace, kind: "asking prices of current listings" });
  } catch (e) {
    return ebayFailure(c, e);
  }
});

inventory.put("/ebay-watch", async (c) => {
  let body: unknown;
  try {
    body = await c.req.json();
  } catch {
    return c.json({ error: "Expected JSON [{id, q, …}]" }, 400);
  }
  const list = parseWatchList(body);
  if (!list) return c.json({ error: `Expected at most ${MAX_WATCH} entries of {id, q|epid|gtin, exclude, condition}` }, 400);
  await writeJSON(c.env.BACKUP, WATCH_KEY, list);
  const ids = new Set(list.map((w) => w.id));
  const results = await readResults(c.env.BACKUP);
  const kept = results.filter((r) => ids.has(r.id));
  if (kept.length !== results.length) await writeJSON(c.env.BACKUP, RESULTS_KEY, kept);
  return c.json({ ok: true, count: list.length, configured: configured(c.env) });
});

inventory.get("/ebay-watch/results", async (c) => {
  const results = (await readResults(c.env.BACKUP)).map(({ sig: _sig, ...r }) => r);
  return c.json({ results, configured: configured(c.env) });
});
