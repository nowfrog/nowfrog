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
  /** "phone": measured by the app and posted (Scopus from the university network, Scholar, LinkedIn); absent: measured by the Worker. */
  source?: "phone";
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

/** One publication as a source lists it. Missing fields are left out, never zero. */
export interface Paper {
  title: string;
  authors?: string;
  /** Journal or conference. */
  venue?: string;
  year?: number;
  citations?: number;
  /** Bare DOI (10.x/…). */
  doi?: string;
  /** The paper's page at the source (or its landing page). */
  url?: string;
}

/** The latest papers list of one academic profile; history keeps only the counts (in the snapshots). */
export interface PaperList {
  platform: PlatformId;
  /** The handle it was read for: a list whose profile changed is dropped. */
  handle: string;
  takenAt: string;
  /** How many papers the source counts (may be more than listed). */
  total: number;
  /** False when the source has more papers than were read (Scholar beyond the first 100…). */
  complete: boolean;
  papers: Paper[];
}

/** `presence/papers.json`: one list per academic platform. */
export interface PapersRecord {
  updatedAt: string | null;
  lists: PaperList[];
}

/** What a platform read gives: its numbers and, for academic profiles, the papers. */
interface PlatformResult {
  metrics: Metrics;
  papers?: { total: number; complete: boolean; papers: Paper[] };
}

export type Fetcher = (input: RequestInfo | URL, init?: RequestInit) => Promise<Response>;

export const CONFIG_KEY = "presence/config.json";
const SNAPSHOT_PREFIX = "presence/snapshots/";
const PAPERS_KEY = "presence/papers.json";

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

/** The handle as stored: the bare id for profiles often pasted as links (Scholar `user=`, Scopus `authorId=`), others as typed. */
export function normalizeHandle(platform: string, handle: string): string {
  const h = handle.trim();
  if (platform === "scholar") return profileId(h, "user");
  if (platform === "scopus") return profileId(h, "authorId");
  // A shared link ("https://www.linkedin.com/in/<name>?utm_…", "https://www.tiktok.com/@<name>?lang=…"): the name alone.
  if (platform === "linkedin") return /linkedin\.com\/in\/([^/?#\s]+)/i.exec(h)?.[1] ?? h;
  if (platform === "tiktok") return /tiktok\.com\/@([^/?#\s]+)/i.exec(h)?.[1] ?? h;
  return h;
}

export function parseScholarHTML(html: string): Metrics {
  if (/gs_captcha|unusual traffic|not a robot/i.test(html)) throw new Error("Blocked by Google (captcha)");
  const cells = [...html.matchAll(/class="gsc_rsb_std"[^>]*>\s*([\d.,]+)\s*</g)].map((x) => parseCount(x[1]));
  // Rows with a paper link; Google's "no articles" placeholder row has none.
  const rows = scholarRows(html);
  const publications = rows.filter((r) => /class="gsc_a_at"/.test(r)).length;
  // A profile with no citations yet has no "Cited by" table at all: report zeros and the listed papers.
  if (cells.length === 0 && /id="gsc_prf_in"/.test(html)) {
    return { citations: 0, hIndex: 0, i10Index: 0, publications: publications || rows.filter((r) => !/gsc_a_e/.test(r)).length };
  }
  if (cells.length < 6 || cells.some((c) => c === undefined)) throw new Error("Citation table not found (the page layout may have changed)");
  const [citations, citations5y, hIndex, hIndex5y, i10Index, i10Index5y] = cells as number[];
  const out: Metrics = { citations, citations5y, hIndex, hIndex5y, i10Index, i10Index5y };
  if (rows.length > 0) out.publications = publications;
  return out;
}

/** `&amp;` `&#39;` `&ndash;` … → text, tags removed, spaces collapsed. */
export function htmlText(raw: string): string {
  const named: Record<string, string> = { amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: " ", ndash: "–", mdash: "—", hellip: "…" };
  return raw
    .replace(/<[^>]*>/g, "")
    .replace(/&(#x[\da-f]+|#\d+|[a-z]+);/gi, (m, e: string) => {
      if (e[0] === "#") {
        const code = e[1] === "x" || e[1] === "X" ? parseInt(e.slice(2), 16) : parseInt(e.slice(1), 10);
        return Number.isFinite(code) && code > 0 && code < 0x110000 ? String.fromCodePoint(code) : m;
      }
      return named[e.toLowerCase()] ?? m;
    })
    .replace(/\s+/g, " ")
    .trim();
}

function scholarRows(html: string): string[] {
  return [...html.matchAll(/<tr class="gsc_a_tr"[^>]*>([\s\S]*?)<\/tr>/g)].map((m) => m[1]);
}

/** The publications table of a Scholar profile page (`&cstart=0&pagesize=100`: the first 100). */
export function parseScholarPapers(html: string): { total: number; complete: boolean; papers: Paper[] } {
  const papers: Paper[] = [];
  for (const row of scholarRows(html)) {
    const link = /<a href="([^"]*)" class="gsc_a_at"[^>]*>([\s\S]*?)<\/a>/.exec(row);
    if (!link) continue;
    const paper: Paper = { title: htmlText(link[2]) };
    const grays = [...row.matchAll(/<div class="gs_gray">([\s\S]*?)<\/div>/g)].map((m) => m[1]);
    const authors = htmlText(grays[0] ?? "");
    if (authors) paper.authors = authors;
    // The venue line ends with a hidden ", 2021" (shown only on phones): drop it.
    const venue = htmlText((grays[1] ?? "").replace(/<span class="gs_oph">[\s\S]*?<\/span>/g, ""));
    if (venue) paper.venue = venue;
    const year = /<span class="gsc_a_h[^"]*">\s*(\d{4})\s*</.exec(row)?.[1];
    if (year) paper.year = Number(year);
    const cites = /class="gsc_a_ac[^"]*"[^>]*>\s*([\d.,]+)\s*</.exec(row)?.[1];
    const c = cites === undefined ? undefined : parseCount(cites);
    if (c !== undefined) paper.citations = c;
    const href = htmlText(link[1]);
    if (href) paper.url = href.startsWith("/") ? `https://scholar.google.com${href}` : href;
    papers.push(paper);
  }
  // "Show more" is disabled on the last page.
  const more = /<button[^>]*id="gsc_bpf_more"[^>]*>/.exec(html)?.[0];
  const complete = !more || /\sdisabled[\s=>]/.test(more);
  return { total: papers.length, complete, papers };
}

function str(v: unknown): string | undefined {
  return typeof v === "string" && v.trim() ? v.trim() : undefined;
}

/** The Scopus Search API's results for `AU-ID(…)`. */
export function parseScopusSearch(json: unknown): { total: number; complete: boolean; papers: Paper[] } {
  const r = obj(obj(json)?.["search-results"]);
  if (!r) throw new Error("No search results");
  const papers: Paper[] = [];
  for (const raw of Array.isArray(r.entry) ? r.entry : []) {
    const e = obj(raw);
    const title = str(e?.["dc:title"]);
    if (!e || !title) continue;
    const p: Paper = { title };
    const creator = str(e["dc:creator"]);
    if (creator) p.authors = creator;
    const venue = str(e["prism:publicationName"]);
    if (venue) p.venue = venue;
    const year = /^(\d{4})/.exec(str(e["prism:coverDate"]) ?? "")?.[1];
    if (year) p.year = Number(year);
    put(p as unknown as Metrics, "citations", e["citedby-count"]);
    const doi = str(e["prism:doi"]);
    if (doi) p.doi = doi;
    const link = (Array.isArray(e.link) ? e.link : []).map(obj).find((l) => l?.["@ref"] === "scopus");
    const url = str(link?.["@href"]);
    if (url) p.url = url;
    papers.push(p);
  }
  const total = num(r["opensearch:totalResults"]) ?? papers.length;
  return { total, complete: papers.length >= total, papers };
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

async function readPlatform(p: PlatformId, handle: string, keys: PresenceKeys, fetcher: Fetcher): Promise<PlatformResult> {
  return p === "scopus" ? readScopus(handle, keys, fetcher)
    : p === "scholar" ? readScholar(handle, fetcher)
    : { metrics: await readPlatformMetrics(p, handle, keys, fetcher) };
}

async function readScopus(handle: string, keys: PresenceKeys, fetcher: Fetcher): Promise<PlatformResult> {
  if (!keys.SCOPUS_API_KEY) throw new Error("SCOPUS_API_KEY is not set on the Worker");
  const headers: Record<string, string> = { Accept: "application/json", "X-ELS-APIKey": keys.SCOPUS_API_KEY };
  if (keys.SCOPUS_INSTTOKEN) headers["X-ELS-Insttoken"] = keys.SCOPUS_INSTTOKEN;
  const id = profileId(handle, "authorId");
  let r: Response;
  try {
    r = await get(fetcher, `https://api.elsevier.com/content/author/author_id/${enc(id)}?view=METRICS`, headers);
  } catch (e) {
    if (/HTTP 40[13]/.test(reason(e))) {
      throw new Error(`${reason(e)}: the Scopus key is refused from the server's address (it works only from the university network); the app updates Scopus when the phone is on it`);
    }
    throw e;
  }
  const metrics = parseScopusJSON(JSON.parse(await readCappedText(r, MAX_PAGE)));
  try {
    const s = await get(fetcher, `https://api.elsevier.com/content/search/scopus?query=AU-ID(${enc(id)})&sort=-coverDate&count=200` +
      "&field=dc:title,dc:creator,prism:publicationName,prism:coverDate,citedby-count,prism:doi,link", headers);
    return { metrics, papers: parseScopusSearch(JSON.parse(await readCappedText(s, MAX_PAGE))) };
  } catch {
    return { metrics };
  }
}

async function readScholar(handle: string, fetcher: Fetcher): Promise<PlatformResult> {
  let r: Response;
  try {
    r = await get(fetcher, `https://scholar.google.com/citations?user=${enc(profileId(handle, "user"))}&hl=en&cstart=0&pagesize=100`,
      BROWSER_HEADERS);
  } catch (e) {
    // Checked 2026-12-10: Google answers Cloudflare's addresses 403 even for a valid profile; a phone gets the page.
    if (/HTTP (403|429)/.test(reason(e))) {
      throw new Error(`${reason(e)}: Google Scholar blocks the server's address; the app updates Scholar from your iPhone`);
    }
    throw e;
  }
  const html = await readCappedText(r, MAX_PAGE);
  const metrics = parseScholarHTML(html);
  const papers = parseScholarPapers(html);
  return { metrics, papers };
}

async function readPlatformMetrics(p: PlatformId, handle: string, keys: PresenceKeys, fetcher: Fetcher): Promise<Metrics> {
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
      // The profile page stopped carrying the user's stats (checked 2026-12-24: only app context and translations);
      // the profile embed still has followers, following and likes (not the video count).
      const user = enc(bare(normalizeHandle("tiktok", handle)));
      let embedError: string;
      try {
        const r = await get(fetcher, `https://www.tiktok.com/embed/@${user}`, BROWSER_HEADERS);
        return parseTikTokHTML(await readCappedText(r, MAX_PAGE));
      } catch (e) {
        embedError = reason(e);
      }
      try {
        const r = await get(fetcher, `https://www.tiktok.com/@${user}`, BROWSER_HEADERS);
        return parseTikTokHTML(await readCappedText(r, MAX_PAGE));
      } catch (e) {
        throw new Error(`Embed: ${embedError} · Profile page: ${reason(e)}`);
      }
    }
    case "linkedin": {
      const r = await fetcher(`https://www.linkedin.com/in/${enc(bare(normalizeHandle("linkedin", handle)))}/`,
        { headers: BROWSER_HEADERS, redirect: "follow", signal: AbortSignal.timeout(TIMEOUT_MS) });
      // 999 is LinkedIn's answer to any request without a signed-in browser.
      if (r.status === 999 || r.status === 403 || r.status === 429) throw new Error("LinkedIn blocks automatic reads of profiles (it needs a signed-in browser)");
      if (!r.ok) throw new Error(`HTTP ${r.status}`);
      return parseLinkedInHTML(await readCappedText(r, MAX_PAGE));
    }
    case "scopus":
    case "scholar":
      throw new Error(`${p} is read by its own reader`);
  }
}

/** Reads every platform; a failing one is recorded as unavailable, never fails the snapshot. */
export async function takeSnapshot(config: PresenceConfig, keys: PresenceKeys, fetcher: Fetcher, now = new Date()): Promise<Snapshot> {
  return (await takeSnapshotWithPapers(config, keys, fetcher, now)).snapshot;
}

/** The snapshot plus the papers lists the academic profiles gave this time. */
export async function takeSnapshotWithPapers(config: PresenceConfig, keys: PresenceKeys, fetcher: Fetcher, now = new Date()):
  Promise<{ snapshot: Snapshot; papers: PaperList[] }> {
  const takenAt = now.toISOString();
  const papers: PaperList[] = [];
  const readings = await Promise.all(PLATFORMS.map(async (platform): Promise<Reading> => {
    const handle = config[platform]?.trim();
    if (!handle) return { platform, status: "skipped", metrics: {} };
    try {
      const result = await readPlatform(platform, handle, keys, fetcher);
      if (result.papers) papers.push({ platform, handle, takenAt, ...result.papers });
      return { platform, status: "ok", metrics: result.metrics };
    } catch (e) {
      return { platform, status: "unavailable", metrics: {}, error: reason(e) };
    }
  }));
  papers.sort((a, b) => PLATFORMS.indexOf(a.platform) - PLATFORMS.indexOf(b.platform));
  return { snapshot: { date: takenAt.slice(0, 10), takenAt, readings }, papers };
}

/**
 * The stored lists after a run: a fresh list replaces the platform's old one; an old list stays while its source
 * fails, as long as the profile it was read for is still the configured one.
 */
export function mergePapers(old: PapersRecord | null, fresh: PaperList[], config: PresenceConfig, now = new Date()): PapersRecord {
  const byPlatform = new Map<PlatformId, PaperList>();
  for (const l of old?.lists ?? []) {
    // Lists stored before handles were normalised carry the pasted link.
    const handle = normalizeHandle(l.platform, l.handle);
    if (handle && normalizeHandle(l.platform, config[l.platform] ?? "") === handle) byPlatform.set(l.platform, { ...l, handle });
  }
  for (const l of fresh) byPlatform.set(l.platform, l);
  const lists = [...byPlatform.values()].sort((a, b) => PLATFORMS.indexOf(a.platform) - PLATFORMS.indexOf(b.platform));
  return { updatedAt: now.toISOString(), lists };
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
    const handle = normalizeHandle(k, v);
    if ((PLATFORMS as readonly string[]).includes(k) && handle) out[k as PlatformId] = handle;
  }
  return out;
}

export async function readPapers(bucket: R2Bucket): Promise<PapersRecord | null> {
  const o = await bucket.get(PAPERS_KEY);
  if (!o) return null;
  try {
    const r = obj(await o.json());
    if (!r || !Array.isArray(r.lists)) return null;
    const record = r as unknown as PapersRecord;
    // Lists stored before handles were normalised carry the pasted link.
    return { ...record, lists: record.lists.map((l) => ({ ...l, handle: normalizeHandle(l.platform, String(l.handle ?? "")) })) };
  } catch {
    return null;
  }
}

// MARK: Readings posted by the app

/** Platforms the app may measure itself, with the metrics it may report. */
const PHONE_METRICS: Partial<Record<PlatformId, readonly string[]>> = {
  scopus: ["documents", "citations", "citedBy", "hIndex", "coauthors"],
  // LinkedIn answers the Worker 999 (no signed-in browser); the phone reads it with the owner's own sign-in.
  linkedin: ["followers", "connections"],
};
export const MAX_PHONE_BODY = 2_000_000;
const MAX_PAPERS = 2_000;

export interface PhoneReading {
  handle: string;
  metrics: Metrics;
  papers?: { total: number; complete: boolean; papers: Paper[] };
}

function cleanText(v: unknown, max: number, field: string): string | undefined {
  if (v === undefined || v === null) return undefined;
  if (typeof v !== "string" || v.length > max) throw new Error(`${field} must be a string of at most ${max} characters`);
  const t = v.trim();
  return t || undefined;
}

function cleanInt(v: unknown, min: number, max: number, field: string): number | undefined {
  if (v === undefined || v === null) return undefined;
  if (typeof v !== "number" || !Number.isInteger(v) || v < min || v > max) throw new Error(`${field} must be a whole number from ${min} to ${max}`);
  return v;
}

export function cleanPaper(raw: unknown): Paper {
  const o = obj(raw);
  if (!o) throw new Error("Each paper must be an object");
  const title = cleanText(o.title, 1_000, "title");
  if (!title) throw new Error("Each paper needs a title");
  const p: Paper = { title };
  const authors = cleanText(o.authors, 4_000, "authors");
  if (authors) p.authors = authors;
  const venue = cleanText(o.venue, 500, "venue");
  if (venue) p.venue = venue;
  const year = cleanInt(o.year, 1500, 2200, "year");
  if (year !== undefined) p.year = year;
  const citations = cleanInt(o.citations, 0, 10_000_000, "citations");
  if (citations !== undefined) p.citations = citations;
  const doi = cleanText(o.doi, 300, "doi");
  if (doi) p.doi = doi;
  const url = cleanText(o.url, 2_000, "url");
  if (url) {
    if (!/^https?:\/\//i.test(url)) throw new Error("url must be http(s)");
    p.url = url;
  }
  return p;
}

/** Validates what the app posts; throws with the reason. */
export function cleanPhoneReading(platform: string, raw: unknown): PhoneReading {
  const allowed = PHONE_METRICS[platform as PlatformId];
  if (!allowed) throw new Error(`${platform} is not measured by the app`);
  const o = obj(raw);
  if (!o) throw new Error("Expected a JSON object");
  const handle = cleanText(o.handle, 200, "handle");
  if (!handle) throw new Error("handle is required");
  const m = obj(o.metrics);
  if (!m) throw new Error("metrics must be an object");
  const metrics: Metrics = {};
  for (const [k, v] of Object.entries(m)) {
    if (!allowed.includes(k)) continue;
    if (typeof v !== "number" || !Number.isFinite(v) || v < 0 || v > 1e9) throw new Error(`metrics.${k} must be a number from 0 to 1e9`);
    metrics[k] = v;
  }
  if (Object.keys(metrics).length === 0) throw new Error(`metrics needs at least one of ${allowed.join(", ")}`);
  const out: PhoneReading = { handle, metrics };
  if (o.papers !== undefined && o.papers !== null) {
    const pl = obj(o.papers);
    if (!pl || !Array.isArray(pl.papers)) throw new Error("papers must be {total, complete, papers: [...]}");
    if (pl.papers.length > MAX_PAPERS) throw new Error(`At most ${MAX_PAPERS} papers`);
    const papers = pl.papers.map(cleanPaper);
    const total = cleanInt(pl.total, 0, 1_000_000, "papers.total") ?? papers.length;
    out.papers = { total, complete: pl.complete === undefined ? papers.length >= total : pl.complete === true, papers };
  }
  return out;
}

/**
 * Stores a reading the app measured itself as today's value for the platform (replacing the Worker's reading of
 * today, which for Scopus is a 401), and its papers list. A later Worker run the same day keeps it (`mergeReadings`).
 */
export async function storePhoneReading(env: { BACKUP: R2Bucket }, platform: PlatformId, reading: PhoneReading, now = new Date()): Promise<Snapshot> {
  const takenAt = now.toISOString();
  const date = takenAt.slice(0, 10);
  const key = `${SNAPSHOT_PREFIX}${date}.json`;
  let snap: Snapshot = { date, takenAt, readings: [] };
  const existing = await env.BACKUP.get(key);
  if (existing) {
    try {
      const s = (await existing.json()) as Snapshot;
      if (Array.isArray(s.readings)) snap = s;
    } catch {
      // a damaged day is replaced
    }
  }
  const fresh: Reading = { platform, status: "ok", metrics: reading.metrics, source: "phone" };
  const others = snap.readings.filter((r) => r.platform !== platform);
  const readings = [...others, fresh].sort((a, b) => PLATFORMS.indexOf(a.platform) - PLATFORMS.indexOf(b.platform));
  // A later takenAt makes the app take this copy of the day.
  snap = { date, takenAt: takenAt > snap.takenAt ? takenAt : snap.takenAt, readings };
  await env.BACKUP.put(key, JSON.stringify(snap), { httpMetadata: { contentType: "application/json" } });
  if (reading.papers) {
    const list: PaperList = { platform, handle: reading.handle, takenAt, ...reading.papers };
    const config = { ...(await readConfig(env.BACKUP)), [platform]: reading.handle };
    const record = mergePapers(await readPapers(env.BACKUP), [list], config, now);
    await env.BACKUP.put(PAPERS_KEY, JSON.stringify(record), { httpMetadata: { contentType: "application/json" } });
  }
  return snap;
}

// MARK: Scholar pages fetched by the app

/** Google blocks the Worker (403 from Cloudflare's addresses); the app fetches the profile page and posts the HTML. */
export const MAX_SCHOLAR_BODY = 1_500_000;

export class ScholarPageError extends Error {
  constructor(readonly code: "captcha" | "profile" | "layout", message: string) {
    super(message);
  }
}

/** The reading of a Scholar profile page posted by the app, with the parsers the Worker itself uses. */
export function scholarPhoneReading(id: string, html: string): PhoneReading {
  if (/gs_captcha|unusual traffic|not a robot/i.test(html)) {
    throw new ScholarPageError("captcha", "Google asked for a captcha; open Scholar once in Safari");
  }
  // Every own profile page links its papers and photo with `user=<id>`; a page that names only other ids is someone else's.
  const ids = new Set([...html.matchAll(/[?&;]user=([\w-]+)/g)].map((m) => m[1]));
  if (ids.size > 0 && !ids.has(id)) throw new ScholarPageError("profile", `The page is not the Scholar profile ${id}`);
  let metrics: Metrics;
  try {
    metrics = parseScholarHTML(html);
  } catch (e) {
    throw new ScholarPageError(/captcha/i.test(reason(e)) ? "captcha" : "layout", reason(e));
  }
  return { handle: id, metrics, papers: parseScholarPapers(html) };
}

/** Takes today's snapshot and stores it, merged with an earlier one from the same day; the papers go to their own record. */
export async function runPresence(env: PresenceKeys & { BACKUP: R2Bucket }, fetcher: Fetcher = fetch, now = new Date()): Promise<Snapshot> {
  const config = await readConfig(env.BACKUP);
  const taken = await takeSnapshotWithPapers(config, env, fetcher, now);
  let snap = taken.snapshot;
  const papers = mergePapers(await readPapers(env.BACKUP), taken.papers, config, now);
  await env.BACKUP.put(PAPERS_KEY, JSON.stringify(papers), { httpMetadata: { contentType: "application/json" } });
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

/**
 * The Worker's Elsevier key for the app (app login only: the Claude connector never reaches this router). The key
 * works only from the university network, which the phone is on and Cloudflare never is; the app keeps it in the
 * Keychain and reads Scopus itself. Never cached, never logged.
 */
presence.get("/scopus-key", (c) => {
  c.header("Cache-Control", "no-store");
  const key = c.env.SCOPUS_API_KEY?.trim();
  if (!key) return c.json({ error: "SCOPUS_API_KEY is not set on the Worker" }, 404);
  return c.json({ key });
});

presence.get("/papers", async (c) => c.json((await readPapers(c.env.BACKUP)) ?? { updatedAt: null, lists: [] }));

presence.post("/readings/scholar", async (c) => {
  const config = await readConfig(c.env.BACKUP);
  const id = normalizeHandle("scholar", c.req.query("user") ?? config.scholar ?? "");
  if (!/^[\w-]{1,64}$/.test(id)) return c.json({ error: "No Scholar profile set" }, 400);
  let html: string;
  try {
    html = await readCappedText(new Response(c.req.raw.body, { headers: c.req.raw.headers }), MAX_SCHOLAR_BODY);
  } catch {
    return c.json({ error: "Body too large" }, 413);
  }
  let reading: PhoneReading;
  try {
    reading = scholarPhoneReading(id, html);
  } catch (e) {
    if (e instanceof ScholarPageError) return c.json({ error: e.message, code: e.code }, 422);
    throw e;
  }
  return c.json(await storePhoneReading(c.env, "scholar", reading));
});

presence.post("/readings/:platform", async (c) => {
  const platform = c.req.param("platform");
  if (!PHONE_METRICS[platform as PlatformId]) return c.json({ error: `${platform} is not measured by the app` }, 404);
  let raw: unknown;
  try {
    raw = JSON.parse(await readCappedText(new Response(c.req.raw.body, { headers: c.req.raw.headers }), MAX_PHONE_BODY));
  } catch (e) {
    return c.json({ error: /too large/i.test(reason(e)) ? "Body too large" : "Expected JSON" }, /too large/i.test(reason(e)) ? 413 : 400);
  }
  let reading: PhoneReading;
  try {
    reading = cleanPhoneReading(platform, raw);
  } catch (e) {
    return c.json({ error: reason(e) }, 400);
  }
  return c.json(await storePhoneReading(c.env, platform as PlatformId, reading));
});

